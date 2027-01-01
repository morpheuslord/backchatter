package app.backchatter

import android.util.Log
import app.backchatter.engine.Forwarder
import app.backchatter.engine.TCP
import app.backchatter.engine.UDP
import java.net.InetAddress
import java.net.InetSocketAddress
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlin.concurrent.thread

/**
 * Captures whole IP packets as they cross the VPN, whether or not they are encrypted, and hands them to [Packets] for
 * the server and to [Recent] for the raw view. Each packet is tied to its flow through the forwarder, so it carries
 * the flow's number, uuid, app and host. It parses on the VPN's own threads, which is cheap, and does the database
 * writes on a thread of its own, so a slow disk never stalls the tunnel. When that thread falls behind, the packet is
 * dropped and the drop is counted in an [AtomicInteger] on the VPN threads, never a database write there: packets are
 * dropped exactly when the database is the bottleneck. The worker folds that count into the persistent lost store on
 * its own thread, once per drain pass, so the gap still reaches the server and is never lost in silence.
 *
 * Backchatter's own talk to its server is never captured: the VPN already leaves this app out, and [mine] guards it
 * again by uid and by the server's address.
 *
 * [base] is the VPN start time in microseconds. The flow's store id is `base + flow id`, and a packet carries the
 * SAME server-side uuid the connection is sent under — `Envelope.uuid(flow start, salt, "flow:<store id>")`, exactly as
 * [Queue] builds it from the store row — so the server can line packets up with the connection they belong to.
 */
class Grabber(
    private val run: String,
    private val base: Long,
    private val packets: Packets,
    private val ownUid: Int,
    private val serverHost: String?,
    // Read each time, not once: a phone linked after the VPN came up still produces ids that match its flows.
    private val salt: () -> String,
    private val flowOf: (Int, InetSocketAddress, InetSocketAddress) -> Forwarder.Tapped?,
    private val ownerOf: (Int) -> String,
) {
    /** A parsed packet's flow fields, before its app name is looked up. */
    class Made(val n: Int, val id: String, val uid: Int, val host: String?, val len: Int, val to: InetAddress, val sent: Boolean)
    private class Shot(val m: Made, val us: Long, val bytes: ByteArray)

    /** Capture only while the owner's switch and the server both allow it. Set once a second by the service. */
    @Volatile var on = false
    @Volatile private var server: Set<InetAddress> = emptySet()
    @Volatile private var running = true
    private val queue = ArrayBlockingQueue<Shot>(4096)
    private val names = ConcurrentHashMap<Int, String>()
    private val clock = AtomicLong(0)
    // Drops counted on the VPN threads, folded into pseq.lost by the worker. No DB or lock on the hot path.
    private val drops = AtomicInteger(0)
    private var worker: Thread? = null

    fun start() {
        worker = thread(name = "grab", isDaemon = true) { drain() }
        // Resolving the server's address goes off the tunnel's path; the uid guard covers the gap until it returns.
        thread(name = "grab-dns", isDaemon = true) { server = runCatching { serverHost?.let { InetAddress.getAllByName(it).toSet() } }.getOrNull().orEmpty() }
    }

    /** No new packets. Those already caught are still written, which ends by itself: they were promised to the server. */
    fun stop() { on = false; running = false }

    /** One whole IP packet at the tunnel; [sent] is true when it leaves the phone. Runs on the VPN's threads. */
    fun packet(b: ByteArray, length: Int, sent: Boolean) {
        if (!on) return
        val m = try { read(b, length, sent) } catch (_: Exception) { null } ?: return
        val keep = length.coerceIn(0, b.size)
        if (!queue.offer(Shot(m, tick(), b.copyOf(keep)))) drops.incrementAndGet()
    }

    /** Reads a whole TCP or UDP packet into its flow's fields, or null when it is neither or has no flow. Pure. */
    fun read(b: ByteArray, length: Int, sent: Boolean): Made? {
        if (length < 20) return null
        val v4 = b[0].toInt() and 0xf0 == 0x40
        val v6 = b[0].toInt() and 0xf0 == 0x60
        if (!v4 && !v6 || v6 && length < 40) return null
        val proto = b[if (v6) 6 else 9].toInt() and 0xff
        if (proto != TCP && proto != UDP) return null
        val at = if (v6) 40 else (b[0].toInt() and 0xf) * 4
        if (at < 20 || length < at + 4) return null
        val src = InetAddress.getByAddress(b.copyOfRange(if (v6) 8 else 12, if (v6) 24 else 16))
        val dst = InetAddress.getByAddress(b.copyOfRange(if (v6) 24 else 16, if (v6) 40 else 20))
        val sp = port(b, at); val dp = port(b, at + 2)
        val here = if (sent) InetSocketAddress(src, sp) else InetSocketAddress(dst, dp)
        val there = if (sent) InetSocketAddress(dst, dp) else InetSocketAddress(src, sp)
        val f = flowOf(proto, here, there) ?: return null
        if (mine(f.uid, ownUid, there.address, server)) return null
        // The id the connection is sent under, so packets and their flow record share one id on the server.
        return Made(f.id.toInt(), Envelope.uuid(f.start, salt(), "flow:${base + f.id}"), f.uid, f.host, length, there.address, sent)
    }

    /** The run to store packets under now: the fresh one if this run was restarted from a server restore (see Packets). */
    internal fun run(): String = packets.live(run)

    private fun drain() {
        while (running || queue.isNotEmpty()) {
            foldDrops()
            val s = try { queue.poll(250, TimeUnit.MILLISECONDS) } catch (_: InterruptedException) { null } ?: continue
            try {
                val app = names.getOrPut(s.m.uid) { runCatching { ownerOf(s.m.uid) }.getOrDefault("") }
                packets.submit(Grab(run(), s.m.n, s.m.id, app, s.m.host, s.us, s.m.len, s.bytes), kept = s.bytes.size)
                Recent.add(s.m.id, s.us, s.m.len, s.bytes, s.m.sent)
            } catch (e: Exception) { Log.e("Backchatter", "packet not kept", e) }
        }
        foldDrops()
    }

    /** Folds the drops the VPN threads counted into the persistent lost store. On the worker thread, so it may touch the
     *  database; on failure the count is put back to try again, so a gap is never lost in silence. */
    private fun foldDrops() {
        val n = drops.getAndSet(0)
        if (n > 0) try { packets.dropped(run(), n) } catch (e: Exception) { drops.addAndGet(n); Log.e("Backchatter", "drop count not kept", e) }
    }

    /** A microsecond clock that never repeats, so two packets of one flow always have a time to tell them apart. */
    private fun tick(): Long {
        val now = System.currentTimeMillis() * 1000
        while (true) { val p = clock.get(); val v = maxOf(now, p + 1); if (clock.compareAndSet(p, v)) return v }
    }

    companion object {
        private fun port(b: ByteArray, o: Int) = ((b[o].toInt() and 0xff) shl 8) or (b[o + 1].toInt() and 0xff)

        /** Never capture Backchatter's own talk to its server: by its uid, or by the server's address. Pure, for testing. */
        fun mine(uid: Int, ownUid: Int, dst: InetAddress, server: Set<InetAddress>) = uid == ownUid || dst in server
    }
}
