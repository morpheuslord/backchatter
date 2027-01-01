package app.backchatter

import android.content.ContentValues
import android.content.Context
import android.os.Environment
import android.provider.MediaStore
import app.backchatter.engine.Pcap
import java.io.File
import java.io.IOException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.util.concurrent.ConcurrentHashMap

/**
 * Keeps the packets of one capture in a file that Wireshark opens. [only] holds the apps it was limited to, and
 * [ownerOf] says which app a connection belongs to.
 */
class Tape(c: Context, private val capture: Long, private val only: Set<Int>?, private val ownerOf: (Int, InetSocketAddress, InetSocketAddress) -> Int) {
    private val out = Pcap().apply { open(File(folder(c), "$capture-${System.currentTimeMillis()}")) }
    private val mine = ConcurrentHashMap<String, Boolean>()

    /** [sent] is true for a packet that leaves the phone. */
    fun packet(b: ByteArray, length: Int, sent: Boolean) {
        if (only != null && !wanted(b, length, sent)) return
        try { out.packet(b, length, System.currentTimeMillis() * 1000) } catch (_: IOException) {}
    }

    private fun wanted(b: ByteArray, length: Int, sent: Boolean): Boolean {
        if (length < 40 && (length < 28 || b[0].toInt() shr 4 != 4)) return false
        val six = b[0].toInt() and 0xf0 == 0x60
        val protocol = b[if (six) 6 else 9].toInt() and 255
        if (protocol != 6 && protocol != 17) return false
        val at = if (six) 40 else (b[0].toInt() and 15) * 4
        if (length < at + 4) return false
        fun end(a: Int, n: Int, p: Int) = InetSocketAddress(InetAddress.getByAddress(b.copyOfRange(a, a + n)), ((b[p].toInt() and 255) shl 8) or (b[p + 1].toInt() and 255))
        val from = if (six) end(8, 16, at) else end(12, 4, at); val to = if (six) end(24, 16, at + 2) else end(16, 4, at + 2)
        val (here, there) = if (sent) from to to else to to from
        if (mine.size > 5000) mine.clear()
        return mine.getOrPut("$protocol $here $there") { runCatching { ownerOf(protocol, here, there) }.getOrDefault(-1) in only!! }
    }

    fun close() { runCatching { out.close() } }

    companion object {
        private fun folder(c: Context) = File(c.filesDir, "packets").apply { mkdirs() }
        /** One capture has several parts when Android stopped the app in between. */
        private fun parts(c: Context, id: Long) = folder(c).listFiles().orEmpty().filter { it.name.startsWith("$id-") }.sortedBy { it.name }
        fun size(c: Context, id: Long) = parts(c, id).sumOf { it.length() }
        fun kept(c: Context, id: Long) = parts(c, id).isNotEmpty()
        fun join(c: Context, id: Long, to: File) = to.outputStream().buffered().use { Pcap.join(parts(c, id), it) }
        fun drop(c: Context, id: Long) { parts(c, id).forEach { it.delete() } }

        /** Puts the parts together in Downloads. A packet that was cut off when Android stopped the app is left out. */
        fun save(c: Context, id: Long, name: String): String {
            val from = parts(c, id).ifEmpty { throw Cant("This capture has no packets") }
            val title = name.replace(Regex("[^\\p{L}\\p{N} ._-]"), "").trim().take(60).ifEmpty { "Capture" } + ".pcap"
            val v = ContentValues().apply { put(MediaStore.Downloads.DISPLAY_NAME, title); put(MediaStore.Downloads.MIME_TYPE, "application/vnd.tcpdump.pcap"); put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS) }
            val to = c.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, v) ?: throw Cant("Android didn’t allow the file")
            try { c.contentResolver.openOutputStream(to)!!.buffered().use { o -> Pcap.join(from, o) } } catch (_: IOException) { c.contentResolver.delete(to, null, null); throw Cant("The file didn’t fit in Downloads") }
            return title
        }
    }
}
