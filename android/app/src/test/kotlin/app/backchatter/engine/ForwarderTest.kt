package app.backchatter.engine

import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread
import kotlin.random.Random

/** Plays the phone's side by hand, packet by packet, against real servers on this machine. */
class ForwarderTest {
    private val phone = InetAddress.getByName("10.7.0.2")
    private val here = InetAddress.getByName("127.0.0.1")
    private val toPhone = LinkedBlockingQueue<Packet>()
    private val opened = CopyOnWriteArrayList<Flow>()
    private val named = CopyOnWriteArrayList<Flow>()
    private val closed = LinkedBlockingQueue<Flow>()
    private var lose: (Packet) -> Boolean = { false }
    private lateinit var forwarder: Forwarder
    private lateinit var loop: Thread

    @Before fun up() {
        forwarder = Forwarder(
            write = { b ->
                val p = Packet.parse(b, b.size)!!
                assertEquals("checksum", 0, Packet.l4sum(b, if (p.version == 4) 20 else 40, p.protocol))
                if (!lose(p)) toPhone += p
            },
            protect = {},
            ownerOf = { _, local, _ -> 10_000 + local.port % 10 },
            sink = object : FlowSink {
                override fun opened(flow: Flow) { opened += flow }
                override fun named(flow: Flow) { named += flow }
                override fun closed(flow: Flow) { closed += flow }
            },
        )
        loop = thread { forwarder.run() }
    }

    @After fun down() { forwarder.stop(); loop.join(3000) }

    private fun next(): Packet = toPhone.poll(8, TimeUnit.SECONDS) ?: error("nothing arrived")
    private fun give(b: ByteArray) { assertTrue(forwarder.offer(b, b.size)) }

    private inner class App(val port: Int, val server: Int, val window: Int = 65535, scaled: Boolean = true) {
        var seq = 1000
        var ack = 0
        var peer = 0
        val got = ByteArrayOutputStream()
        var fin = false
        private val shift = if (scaled) 2 else 0
        private val options = if (scaled) byteArrayOf(2, 4, 5, 0xb4.toByte(), 1, 3, 3, 2) else byteArrayOf(2, 4, 5, 0xb4.toByte())

        fun put(flags: Int, body: ByteArray = ByteArray(0), at: Int = seq, opt: ByteArray = ByteArray(0)) =
            give(Packet.tcp(phone, port, here, server, at, ack, flags, window, body, options = opt))

        fun connect() {
            put(SYN, opt = options)
            val p = next()
            assertEquals(SYN or ACK, p.flags)
            assertEquals(seq + 1, p.ack)
            seq++
            ack = p.seq + 1
            put(ACK)
        }

        fun take(p: Packet) {
            assertEquals("no reset", 0, p.flags and RST)
            peer = p.ack
            if (p.payloadLength == 0 && !p.has(FIN)) return
            if (p.seq == ack) {
                got.write(p.data, p.payload, p.payloadLength)
                ack += p.payloadLength
                if (p.has(FIN)) { ack++; fin = true }
            }
            put(ACK)
        }

        /** Sends everything, going back to the last confirmed byte when nothing moves. */
        fun send(b: ByteArray) {
            val base = seq
            var at = 0
            while (peer - base < b.size) {
                while (at < b.size && at - (peer - base).coerceAtLeast(0) < 64_000) {
                    val n = minOf(1400, b.size - at)
                    put(ACK or PSH, b.copyOfRange(at, at + n), base + at)
                    at += n
                }
                val p = toPhone.poll(300, TimeUnit.MILLISECONDS)
                if (p != null) take(p) else at = (peer - base).coerceAtLeast(0)
            }
            seq = base + b.size
        }

        fun finish() { put(FIN or ACK); seq++ }
        fun readAll() { while (!fin) take(next()) }
    }

    private fun server(work: (Socket) -> Unit): Int {
        val s = ServerSocket(0, 50, here)
        thread { s.use { it.accept().use(work) } }
        return s.localPort
    }

    @Test fun `carries both directions and counts bytes`() {
        val port = server { s -> val b = s.getInputStream().readNBytes(5); s.getOutputStream().write(b.reversedArray()) }
        val app = App(40003, port)
        app.connect()
        app.send("hello".toByteArray())
        app.readAll()
        app.finish()
        assertEquals("olleh", app.got.toString())
        val f = closed.poll(5, TimeUnit.SECONDS)!!
        assertEquals(5, f.up); assertEquals(5, f.down)
        assertEquals(10_003, f.uid); assertEquals(port, f.port)
        assertEquals(false, f.failed)
    }

    @Test fun `large download survives lost packets and a small window`() {
        val data = Random(1).nextBytes(600_000)
        val port = server { it.getOutputStream().write(data) }
        val r = Random(2)
        lose = { p -> p.payloadLength > 0 && r.nextInt(150) == 0 }
        val app = App(40004, port, window = 30_000, scaled = false)
        app.connect()
        app.readAll()
        assertArrayEquals(data, app.got.toByteArray())
    }

    @Test fun `large upload to a slow server loses nothing`() {
        val data = Random(3).nextBytes(1_500_000)
        val sum = LinkedBlockingQueue<ByteArray>()
        val port = server { s -> Thread.sleep(400); sum += s.getInputStream().readAllBytes() }
        val app = App(40005, port)
        app.connect()
        app.send(data)
        app.finish()
        assertArrayEquals(data, sum.poll(10, TimeUnit.SECONDS))
        app.readAll()
        assertEquals(data.size.toLong(), closed.poll(5, TimeUnit.SECONDS)!!.up)
    }

    @Test fun `server can answer after the app stopped sending`() {
        val port = server { s -> val n = s.getInputStream().readAllBytes().size; s.getOutputStream().write("got $n".toByteArray()) }
        val app = App(40006, port)
        app.connect()
        app.send(ByteArray(10))
        app.finish()
        app.readAll()
        assertEquals("got 10", app.got.toString())
    }

    @Test fun `refused connection resets the app and is marked`() {
        val port = ServerSocket(0, 1, here).use { it.localPort }
        App(40007, port).put(SYN)
        assertTrue(next().has(RST))
        assertTrue(closed.poll(5, TimeUnit.SECONDS)!!.failed)
    }

    @Test fun `packet for an unknown connection is reset`() {
        App(40008, 9).put(ACK, ByteArray(3))
        assertTrue(next().has(RST))
        assertEquals(0, opened.size)
    }

    @Test fun `app reset closes the connection`() {
        val port = server { it.getInputStream().read() }
        val app = App(40009, port)
        app.connect()
        app.put(RST)
        assertEquals(0L, closed.poll(5, TimeUnit.SECONDS)!!.down)
    }

    @Test fun `datagrams go both ways`() {
        DatagramSocket(0, here).use { s ->
            give(Packet.udp(phone, 50001, here, s.localPort, "ping".toByteArray()))
            val d = DatagramPacket(ByteArray(100), 100)
            s.soTimeout = 5000
            s.receive(d)
            assertEquals("ping", String(d.data, 0, d.length))
            s.send(DatagramPacket("pong!".toByteArray(), 5, d.socketAddress))
            val p = next()
            assertEquals("pong!", String(p.data, p.payload, p.payloadLength))
            assertEquals(50001, p.dstPort)
            assertEquals(4, opened.single().up)
        }
    }

    @Test fun `name comes from the TLS handshake even in two parts`() {
        val port = server { it.getInputStream().readNBytes(50) }
        val app = App(40010, port)
        app.connect()
        val hello = NamesTest.hello("api.shop.example")
        app.send(hello.copyOfRange(0, 20))
        assertEquals(0, named.size)
        app.send(hello.copyOfRange(20, hello.size))
        assertEquals("api.shop.example", named.single().host)
    }
}
