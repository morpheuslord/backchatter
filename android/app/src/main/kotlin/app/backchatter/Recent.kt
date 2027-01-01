package app.backchatter

import java.net.InetAddress

/**
 * A small window of the packets just captured, kept in memory for the raw view to show, whether or not the server
 * already has them. Bounded by bytes and by age, oldest out first; the offline [Packets] store holds the rest that
 * still waits to send. Pure, so its trimming can be checked on its own.
 */
class RecentBuffer(@Volatile var maxBytes: Int = 4 shl 20, @Volatile var maxAgeUs: Long = 120_000_000L) {
    class Shot(val flow: String, val us: Long, val len: Int, val bytes: ByteArray, val sent: Boolean)

    private val q = ArrayDeque<Shot>()
    private var size = 0

    @Synchronized fun clear() { q.clear(); size = 0 }

    @Synchronized fun add(s: Shot) {
        q.addLast(s); size += s.bytes.size
        while (q.isNotEmpty() && (size > maxBytes || s.us - q.first().us > maxAgeUs)) size -= q.removeFirst().bytes.size
    }

    /** One flow's packets, oldest first, older than [before]. */
    @Synchronized fun of(flow: String, before: Long = Long.MAX_VALUE): List<Shot> = q.filter { it.flow == flow && it.us < before }
    @Synchronized fun oldest(flow: String): Long? = q.firstOrNull { it.flow == flow }?.us
    @Synchronized fun count() = q.size
    @Synchronized fun bytes() = size
}

/** The one recent buffer, shared by the capturer in the VPN service and the screens, which live in the same process. */
object Recent {
    private val buffer = RecentBuffer()

    @Volatile var run: String = ""
        private set

    /** A fresh VPN spell. Its packets replace whatever the last one left behind. */
    fun start(run: String) { this.run = run; buffer.clear() }
    fun add(flow: String, us: Long, len: Int, bytes: ByteArray, sent: Boolean) = buffer.add(RecentBuffer.Shot(flow, us, len, bytes, sent))
    fun of(flow: String, before: Long = Long.MAX_VALUE) = buffer.of(flow, before)
    fun oldest(flow: String) = buffer.oldest(flow)
    val windowBytes get() = buffer.maxBytes
    val windowUs get() = buffer.maxAgeUs

    /** The two addresses of the phone's end of the tunnel, so a stored packet's direction reads back from its bytes. */
    private val here = listOf("10.215.0.2", "fd62:6b63::2").map { InetAddress.getByName(it).address }

    /** Whether a whole IP packet left the phone, told from its source address. */
    fun sent(bytes: ByteArray): Boolean = runCatching {
        if (bytes.isEmpty()) return false
        val v6 = bytes[0].toInt() and 0xf0 == 0x60
        val src = bytes.copyOfRange(if (v6) 8 else 12, if (v6) 24 else 16)
        here.any { it.contentEquals(src) }
    }.getOrDefault(false)
}
