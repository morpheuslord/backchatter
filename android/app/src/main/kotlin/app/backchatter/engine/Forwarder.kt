package app.backchatter.engine

import java.io.IOException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.nio.ByteBuffer
import java.nio.channels.DatagramChannel
import java.nio.channels.SelectableChannel
import java.nio.channels.SelectionKey
import java.nio.channels.Selector
import java.nio.channels.SocketChannel
import java.util.concurrent.ArrayBlockingQueue
import kotlin.random.Random

/** One connection an app made. [host] is the name from the TLS handshake, the Host header or an earlier DNS answer. */
class Flow(
    val id: Long, val protocol: Int, val uid: Int,
    val localPort: Int, val remote: InetAddress, val port: Int, val start: Long,
) {
    @Volatile var host: String? = null
    @Volatile var up = 0L
    @Volatile var down = 0L
    @Volatile var end = 0L
    /** The server refused or never answered. */
    @Volatile var failed = false
    /** Stopped by a rule. */
    @Volatile var blocked = false
    /** While a decrypt session targets this app: what happened to this connection. One of Rules.Conns, or null. */
    @Volatile var state: String? = null
}

interface FlowSink {
    fun opened(flow: Flow)
    /** The server name became known. */
    fun named(flow: Flow)
    fun closed(flow: Flow)
}

/** What the owner decided about connections. */
interface Policy {
    /** Where the connection really goes: [Go.Out], [Go.Block], or [Go.Via] another local socket. */
    fun open(flow: Flow): Go = Go.Out
    /** The name became known after the connection started. False cuts it. */
    fun named(flow: Flow): Boolean = true

    sealed interface Go {
        data object Out : Go
        data object Block : Go
        /** [from] is told the local port before the connection is made. */
        class Via(val to: InetSocketAddress, val from: (Int) -> Unit) : Go
    }

    object None : Policy
}

/**
 * The tunnel's name servers are fixed when it opens, but the phone moves on: a router's own name server at 192.168.1.1
 * can't be reached over mobile data, and then no other app finds any name. So what apps ask of a name server the tunnel
 * was opened with goes to one the phone's network has now. The answer still comes from the address the app asked.
 */
class Resolvers(private val given: List<InetAddress>) {
    @Volatile private var now: List<InetAddress> = emptyList()

    /** The network the phone uses now has these. None known leaves things as they are. */
    fun use(servers: List<InetAddress>) { now = servers.sortedBy { it.isLinkLocalAddress } }

    fun reach(to: InetSocketAddress): InetSocketAddress {
        val a = now
        if (a.isEmpty() || to.port != 53 && to.port != 853 || to.address in a) return to
        val i = given.indexOf(to.address)
        return if (i < 0) to else InetSocketAddress(a[i % a.size], to.port)
    }
}

/**
 * Carries the phone's traffic between the VPN tunnel and ordinary sockets, and notes who talks to whom.
 * It never changes or reads past the first packet of a connection.
 *
 * All state lives on the thread that calls [run]. [offer] may be called from the thread that reads the tunnel.
 */
class Forwarder(
    private val write: (ByteArray) -> Unit,
    private val protect: (SelectableChannel) -> Unit,
    private val ownerOf: (protocol: Int, local: InetSocketAddress, remote: InetSocketAddress) -> Int,
    private val sink: FlowSink,
    private val policy: Policy = Policy.None,
    private val clock: () -> Long = System::currentTimeMillis,
    private val mtu: Int = 1500,
    /** Told of each packet an app sends, on the thread of [run], once its connection exists and before any answer to it. */
    private val sent: (ByteArray) -> Unit = {},
    /** Where a packet for this address really goes. Only name servers move, see [Resolvers]. */
    private val reach: (InetSocketAddress) -> InetSocketAddress = { it },
) {
    private data class Key(val protocol: Int, val local: InetSocketAddress, val remote: InetSocketAddress)

    /** What a packet capturer needs to tie a whole packet to its flow, read from whatever thread it runs on. */
    class Tapped(val id: Long, val uid: Int, val host: String?, val start: Long)

    private val selector = Selector.open()
    private val inbox = ArrayBlockingQueue<Packet>(4096)
    private val registry = java.util.concurrent.ConcurrentHashMap<Key, Flow>()
    private val tcp = HashMap<Key, Tcp>()
    private val udp = LinkedHashMap<Key, Udp>(64, .75f, true)
    private val names = object : LinkedHashMap<InetAddress, String>(256, .75f, true) {
        override fun removeEldestEntry(e: Map.Entry<InetAddress, String>) = size > 4000
    }
    private val buffer = ByteBuffer.allocate(65536)
    private var nextId = 0L
    @Volatile private var running = true

    /** The flow a captured packet belongs to, by its protocol and the phone and server ends, or null if none is open. */
    fun tapped(protocol: Int, local: InetSocketAddress, remote: InetSocketAddress): Tapped? =
        registry[Key(protocol, local, remote)]?.let { Tapped(it.id, it.uid, it.host, it.start) }

    /** Hands over one packet. The array must not be reused by the caller. Returns false if it was dropped. */
    fun offer(data: ByteArray, length: Int): Boolean {
        val p = Packet.parse(data, length) ?: return false
        // A full queue drops the packet, as a busy network would. The sender's TCP sends it again.
        val taken = inbox.offer(p)
        selector.wakeup()
        return taken
    }

    fun stop() {
        running = false
        selector.wakeup()
    }

    fun run() {
        var swept = clock()
        try {
            while (running) {
                selector.select(200)
                // One odd packet or socket must never end the VPN for the whole phone.
                while (true) { val p = inbox.poll() ?: break; try { handle(p) } catch (_: RuntimeException) {} }
                val ready = selector.selectedKeys().toList()
                selector.selectedKeys().clear()
                for (k in ready) if (k.isValid) (k.attachment() as Session).let { s -> try { s.ready(k) } catch (_: RuntimeException) { s.close(true) } }
                val now = clock()
                if (now - swept >= 200) { swept = now; sweep(now) }
            }
        } finally {
            (tcp.values.toList() + udp.values.toList()).forEach { it.close() }
            selector.close()
        }
    }

    private fun handle(p: Packet) {
        val key = Key(p.protocol, InetSocketAddress(p.src, p.srcPort), InetSocketAddress(p.dst, p.dstPort))
        if (p.protocol == UDP) {
            val s = udp[key] ?: try { Udp(key) } catch (_: Exception) { return }
            sent(p.data)
            s.fromApp(p)
            return
        }
        val s = tcp[key]
        when {
            s != null -> { sent(p.data); s.fromApp(p) }
            p.has(SYN) && !p.has(ACK) -> try { room(); Tcp(key, p); sent(p.data) } catch (_: Exception) { refuse(key, p) }
            !p.has(RST) -> refuse(key, p)
        }
    }

    private fun refuse(key: Key, p: Packet) {
        val next = p.seq + p.payloadLength + (if (p.has(SYN)) 1 else 0) + (if (p.has(FIN)) 1 else 0)
        write(Packet.tcp(key.remote.address, key.remote.port, key.local.address, key.local.port, if (p.has(ACK)) p.ack else 0, next, RST or ACK, 0))
    }

    /** Each connection holds a socket, and Android gives an app a limited number. The quietest one makes room. */
    private fun room() { if (tcp.size >= 4000) tcp.values.minByOrNull { it.seen }?.close() }

    private fun sweep(now: Long) {
        tcp.values.toList().forEach { it.tick(now) }
        udp.values.toList().forEach { it.tick(now) }
        while (udp.size > 1000) udp.values.first().close()
    }

    private abstract inner class Session(val key: Key) {
        val flow = Flow(++nextId, key.protocol, runCatching { ownerOf(key.protocol, key.local, key.remote) }.getOrDefault(-1), key.local.port, key.remote.address, key.remote.port, clock())
        var seen = clock()
        private var gone = false

        abstract fun ready(k: SelectionKey)
        abstract fun tick(now: Long)
        abstract fun release()

        init { flow.host = names[key.remote.address]; registry[key] = flow }
        fun open() = sink.opened(flow)

        protected fun route(): Policy.Go = policy.open(flow).also { if (it is Policy.Go.Block) { flow.blocked = true; flow.end = flow.start } }

        fun close(failed: Boolean = false) {
            if (gone) return
            gone = true
            registry.remove(key, flow)
            release()
            flow.failed = failed
            flow.end = clock()
            sink.closed(flow)
        }
    }

    private inner class Udp(key: Key) : Session(key) {
        private val channel = DatagramChannel.open()
        private val dns = key.remote.port == 53

        init {
            try {
                if (dns || route() !is Policy.Go.Block) {
                    protect(channel)
                    channel.configureBlocking(false)
                    channel.connect(reach(key.remote))
                    channel.register(selector, SelectionKey.OP_READ, this)
                }
            } catch (e: Exception) { channel.close(); throw e }
            udp[key] = this
            open()
        }

        fun fromApp(p: Packet) {
            seen = clock()
            if (flow.blocked) return
            flow.up += p.payloadLength
            // Losing a datagram is normal for UDP, so a full or refused socket isn't an error.
            try { channel.write(ByteBuffer.wrap(p.data, p.payload, p.payloadLength)) } catch (_: IOException) {}
        }

        override fun ready(k: SelectionKey) {
            try {
                for (i in 0 until 64) {
                    buffer.clear()
                    if (channel.receive(buffer) == null) return
                    val n = buffer.position()
                    seen = clock()
                    flow.down += n
                    if (dns) Names.dns(buffer.array(), 0, n).forEach { (a, name) -> names[a] = name }
                    write(Packet.udp(key.remote.address, key.remote.port, key.local.address, key.local.port, buffer.array(), n))
                }
            } catch (_: IOException) { close(flow.down == 0L) }
        }

        override fun tick(now: Long) {
            if (now - seen > if (dns) 10_000 else 120_000) close(flow.down == 0L)
        }

        override fun release() { udp.remove(key); channel.close() }
    }

    private inner class Tcp(key: Key, syn: Packet) : Session(key) {
        private val channel = SocketChannel.open()
        private val selection: SelectionKey
        private val mss = minOf(syn.option(2) ?: 536, mtu - (if (syn.version == 4) 40 else 60))
        private val theirScale = syn.option(3)?.coerceAtMost(14)
        private val scale = if (theirScale != null) 4 else 0

        private val iss = Random.nextInt()
        private var sndUna = iss
        private var sndNxt = iss
        private var window = syn.window
        private var rcvNxt = syn.seq + 1
        private var connected = false
        private var established = false
        private var appDone = false
        private var serverDone = false
        private var finSent = false
        private var shut = false

        /** Bytes from the app that the socket hasn't taken yet. */
        private val out = ArrayDeque<ByteBuffer>()
        private var outSize = 0
        /** Segments the app hasn't confirmed, oldest first. */
        private val unacked = ArrayDeque<Segment>()
        private var sentAt = 0L
        private var tries = 0
        private var repeats = 0
        /** While resending after a loss: how far we had sent when it was noticed. */
        private var recover: Int? = null
        private var toldWindow = 0
        private var lastWindow = -1

        private var head: ByteArray? = ByteArray(0)

        private inner class Segment(val seq: Int, val body: ByteArray, val flags: Int) {
            val next get() = seq + body.size + if (flags and (SYN or FIN) != 0) 1 else 0
        }

        init {
            try {
                val go = route()
                if (go is Policy.Go.Block) { open(); close(); throw IOException("Blocked") }
                protect(channel)
                channel.configureBlocking(false)
                if (go is Policy.Go.Via) { channel.bind(InetSocketAddress(go.to.address, 0)); go.from(channel.socket().localPort) }
                channel.connect(if (go is Policy.Go.Via) go.to else reach(key.remote))
                selection = channel.register(selector, SelectionKey.OP_CONNECT, this)
            } catch (e: Exception) { channel.close(); throw e }
            tcp[key] = this
            open()
        }

        private fun room() = (BUFFER - outSize).coerceAtLeast(0)
        private fun advertised(): Int = (room() ushr scale).coerceAtMost(0xffff).also { toldWindow = it shl scale }

        private fun emit(seq: Int, flags: Int, body: ByteArray = EMPTY, options: ByteArray = EMPTY) {
            // The window in a SYN is never scaled.
            val w = if (flags and SYN != 0) minOf(room(), 0xffff) else advertised()
            write(Packet.tcp(key.remote.address, key.remote.port, key.local.address, key.local.port, seq, rcvNxt, flags, w, body, options = options))
        }

        private fun send(s: Segment) {
            if (unacked.isEmpty()) { sentAt = clock(); tries = 0 }
            unacked += s
            sndNxt = s.next
            transmit(s)
        }

        private fun transmit(s: Segment) {
            val o = if (s.flags and SYN == 0) EMPTY else {
                val m = byteArrayOf(2, 4, ((mtu - 40) ushr 8).toByte(), (mtu - 40).toByte())
                if (theirScale == null) m else m + byteArrayOf(1, 3, 3, scale.toByte())
            }
            emit(s.seq, s.flags, s.body, o)
        }

        fun fromApp(p: Packet) {
            seen = clock()
            if (p.has(RST)) return close()
            if (p.has(SYN)) { if (connected && !established) unacked.firstOrNull()?.let(::transmit); return }
            if (!connected) return
            if (p.has(ACK)) {
                if (p.ack - sndUna > 0 && p.ack - sndNxt <= 0) {
                    sndUna = p.ack
                    sentAt = seen
                    tries = 0
                    while (unacked.isNotEmpty() && unacked.first().next - sndUna <= 0) unacked.removeFirst()
                    established = true
                    repeats = 0
                    // Still short of where we were: the next piece was lost too, so don't wait for the timer.
                    if (recover?.let { sndUna - it < 0 } == true) unacked.firstOrNull()?.let(::transmit) else recover = null
                } else if (p.ack == sndUna && p.payloadLength == 0 && !p.has(FIN) && unacked.isNotEmpty() && p.window == lastWindow) {
                    if (++repeats == 3 && recover == null) { recover = sndNxt; sentAt = seen; transmit(unacked.first()) }
                }
                lastWindow = p.window
                window = p.window shl (theirScale ?: 0)
            }
            var from = p.payload
            var len = p.payloadLength
            val skip = rcvNxt - p.seq
            val fin = p.has(FIN)
            if (len > 0 || fin) {
                if (skip < 0) return emit(sndNxt, ACK) // something before this is missing
                if (skip > len || skip == len && len > 0 && !fin) return emit(sndNxt, ACK) // already have it
                from += skip
                len -= skip
                if (len > 0) {
                    if (len > room() || appDone) return emit(sndNxt, ACK)
                    flow.up += len
                    peek(p.data, from, len)
                    if (flow.blocked) return reset()
                    out += ByteBuffer.wrap(p.data, from, len)
                    outSize += len
                    rcvNxt += len
                }
                if (fin && !appDone) { appDone = true; rcvNxt++ }
                if (!flush()) return
                emit(sndNxt, ACK)
            }
            interest()
            finish()
        }

        /** Looks at the first bytes for a server name, then never again. */
        private fun peek(b: ByteArray, off: Int, len: Int) {
            val old = head ?: return
            val h = old + b.copyOfRange(off, off + len)
            head = null
            val found = when (val t = Names.tls(h, h.size)) {
                is Names.Hello.Found -> t.host
                Names.Hello.More -> { if (h.size < 18_000) { head = h; return } else null }
                Names.Hello.NotTls -> Names.http(h, h.size)
            }
            if (found != null && found != flow.host) { flow.host = found; sink.named(flow) }
            if (found != null && !policy.named(flow)) flow.blocked = true
        }

        private fun flush(): Boolean {
            try {
                while (out.isNotEmpty()) {
                    outSize -= channel.write(out.first())
                    if (out.first().hasRemaining()) break
                    out.removeFirst()
                }
                if (appDone && out.isEmpty() && !shut) { shut = true; channel.shutdownOutput() }
            } catch (_: IOException) { reset(); return false }
            return true
        }

        private fun space() = (window - (sndNxt - sndUna)).coerceAtMost(BUFFER - (sndNxt - sndUna))

        private fun interest() {
            if (!selection.isValid) return
            var ops = 0
            if (!connected) ops = SelectionKey.OP_CONNECT
            else {
                if (out.isNotEmpty()) ops = ops or SelectionKey.OP_WRITE
                if (!serverDone && established && space() > 0) ops = ops or SelectionKey.OP_READ
            }
            selection.interestOps(ops)
        }

        override fun ready(k: SelectionKey) {
            if (k.isConnectable) {
                try { channel.finishConnect() } catch (_: IOException) { return reset(true) }
                connected = true
                send(Segment(iss, EMPTY, SYN or ACK))
            }
            if (k.isValid && k.isWritable) {
                val before = toldWindow
                if (!flush()) return
                // Tell the app when there is clearly more room than it knows of.
                if (room() - before >= BUFFER / 4 || before < mss && room() >= mss) emit(sndNxt, ACK)
            }
            if (k.isValid && k.isReadable) read()
            interest()
            finish()
        }

        private fun read() {
            try {
                var budget = BUFFER
                while (budget > 0) {
                    val n = minOf(space(), budget, buffer.capacity())
                    if (n <= 0) return
                    buffer.clear().limit(n)
                    val got = channel.read(buffer)
                    if (got == 0) return
                    if (got < 0) { serverDone = true; return }
                    seen = clock()
                    flow.down += got
                    budget -= got
                    var o = 0
                    while (o < got) {
                        val len = minOf(mss, got - o)
                        send(Segment(sndNxt, buffer.array().copyOfRange(o, o + len), if (o + len == got) ACK or PSH else ACK))
                        o += len
                    }
                }
            } catch (_: IOException) { reset() }
        }

        private fun finish() {
            if (serverDone && !finSent) { finSent = true; send(Segment(sndNxt, EMPTY, FIN or ACK)) }
            if (serverDone && appDone && shut && unacked.isEmpty()) close()
        }

        private fun reset(failed: Boolean = false) {
            emit(sndNxt, RST or ACK)
            close(failed)
        }

        override fun tick(now: Long) {
            if (unacked.isNotEmpty() && connected && now - sentAt > (300L shl tries.coerceAtMost(6))) {
                if (++tries > 9) return reset()
                sentAt = now
                recover = sndNxt
                transmit(unacked.first())
            } else if (connected && window == 0 && unacked.isEmpty() && !serverDone && now - sentAt > 2_000) {
                // The app's window is shut. Ask again, in case its reopening got lost.
                sentAt = now
                emit(sndNxt - 1, ACK)
            }
            val idle = now - seen
            if (!connected && idle > 60_000) reset(true)
            else if (idle > if (appDone || serverDone) 120_000 else 7_200_000) reset()
        }

        override fun release() { tcp.remove(key); channel.close() }
    }

    private companion object {
        const val BUFFER = 256 * 1024
        val EMPTY = ByteArray(0)
    }
}
