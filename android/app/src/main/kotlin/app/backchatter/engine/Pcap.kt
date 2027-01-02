package app.backchatter.engine

import java.io.Closeable
import java.io.File
import java.io.IOException
import java.io.OutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Writes packets to a file that Wireshark opens. [link] says what each packet starts with: 1 an Ethernet header, 101 a bare IP packet,
 * 105 a Wi-Fi frame, 230 a Zigbee or Thread frame without its checksum. The file never grows past [most] bytes.
 */
class Pcap(private val link: Int = IP, private val most: Long = 64L shl 20) : Closeable {
    private var out: OutputStream? = null
    var size = 0L; private set
    var count = 0L; private set
    /** True once a packet didn't fit any more. Nothing after it is kept, so the file has no hidden holes. */
    @Volatile var full = false; private set

    @Synchronized fun open(file: File) {
        close()
        size = 0; count = 0; full = false
        out = file.outputStream().buffered(32768)
        write(le(24).putInt(MAGIC).putShort(2).putShort(4).putInt(0).putInt(0).putInt(SNAP).putInt(link).array())
    }

    /**
     * Keeps the first [length] of [bytes], seen at [time] in microseconds since 1970. [whole] is how long the packet
     * was on the wire, if it was cut short. Returns false when nothing was written.
     */
    @Synchronized fun packet(bytes: ByteArray, length: Int, time: Long, whole: Int = length): Boolean {
        if (out == null || full) return false
        val n = length.coerceIn(0, minOf(bytes.size, SNAP))
        if (size + 16 + n > most) { full = true; return false }
        write(le(16).putInt((time / 1_000_000).toInt()).putInt((time % 1_000_000).toInt()).putInt(n).putInt(maxOf(whole, n)).array())
        write(bytes, n)
        count++
        return true
    }

    @Synchronized override fun close() { val o = out; out = null; o?.close() }

    private fun write(b: ByteArray, n: Int = b.size) { try { out!!.write(b, 0, n); size += n } catch (e: IOException) { full = true; runCatching { close() }; throw e } }
    private fun le(n: Int) = ByteBuffer.allocate(n).order(ByteOrder.LITTLE_ENDIAN)
    private fun ByteBuffer.putShort(v: Int) = putShort(v.toShort())

    companion object {
        /** Up to [n] bytes, fewer only at the end. (readNBytes came with Android 13.) */
        private fun java.io.InputStream.some(n: Int): ByteArray { val b = ByteArray(n); var at = 0; while (at < n) { val got = read(b, at, n - at); if (got < 0) break; at += got }; return b.copyOf(at) }
        /** Writes the whole packets of [parts] as one file. All of them come from this class with the same link type. */
        fun join(parts: List<File>, out: OutputStream) = parts.forEachIndexed { i, f ->
            f.inputStream().buffered().use { s ->
                val head = s.some(24)
                if (head.size < 24) return@forEachIndexed
                if (i == 0) out.write(head)
                while (true) {
                    val h = s.some(16)
                    if (h.size < 16) break
                    val n = ByteBuffer.wrap(h).order(ByteOrder.LITTLE_ENDIAN).getInt(8)
                    if (n !in 0..SNAP) break
                    val b = s.some(n)
                    if (b.size < n) break
                    out.write(h); out.write(b)
                }
            }
        }

        const val ETHERNET = 1
        const val IP = 101
        const val WIFI = 105
        const val ZIGBEE = 230
        const val SNAP = 65535
        /** Little-endian, with microseconds. */
        private const val MAGIC = 0xa1b2c3d4.toInt()
    }
}
