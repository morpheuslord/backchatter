package app.backchatter

import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.io.RandomAccessFile
import java.security.MessageDigest

/** The recording was deleted, or changed, before the server had all of it. */
class Gone : IOException("The recording is gone")

/** Sends a finished recording in sealed parts. The server says which parts it lacks, so nothing has to be remembered here. */
object Files {
    const val PART = 8 shl 20
    /** The server takes no more parts than this. */
    const val MOST = 512

    /**
     * Returns the file's name on the server once all of it is there. Null when [go] said to stop, and then the next try
     * goes on with the parts that are missing. [there] says whether the owner still has the recording. [sent] hears the
     * size of each part that arrived.
     */
    fun send(peer: Peer, f: File, go: () -> Boolean, there: () -> Boolean, sent: (Int) -> Unit = {}): String? {
        val size = f.length()
        if (size == 0L || !there()) throw Gone()
        val parts = (size + PART - 1) / PART
        if (parts > MOST) throw Turned(413, "Too large")
        val sha = try { name(f) } catch (_: FileNotFoundException) { throw Gone() }
        for (again in 0..1) try {
            var left = peer.file(sha, parts.toInt())
            var puts = 0
            while (left.isNotEmpty()) {
                if (++puts > parts) throw IOException("The server didn’t keep a part")
                // The last part first. It's the smallest, and the server only says no after it has read one.
                val n = left.max()
                if (!go()) return null
                if (!there() || f.length() != size) throw Gone()
                val b = read(f, n, size)
                left = peer.part(sha, n, size, parts.toInt(), b)
                sent(b.size)
            }
            return sha
        } catch (e: Turned) {
            // It didn't match its name, and the server threw it away.
            if (e.status != 422 || again == 1) throw e
            if (!there()) throw Gone()
        }
        return null
    }

    /**
     * Whether the server takes files on this route. It costs a few bytes instead of a part: the server says no to the
     * route before it looks at the sizes, which don't fit here, so nothing is ever kept.
     */
    fun taken(peer: Peer): Boolean = try { peer.part("0".repeat(64), 0, 1, 2, ByteArray(1)); true } catch (e: Turned) { if (e.status != 403 && e.status != 400) throw e; e.status == 400 }

    fun name(f: File): String = f.inputStream().use { i ->
        val d = MessageDigest.getInstance("SHA-256"); val b = ByteArray(65536)
        while (true) { val n = i.read(b); if (n < 0) break; d.update(b, 0, n) }
        Envelope.hex(d.digest())
    }

    private fun read(f: File, n: Int, size: Long): ByteArray = try {
        RandomAccessFile(f, "r").use { r -> val at = n.toLong() * PART; r.seek(at); ByteArray(minOf(PART.toLong(), size - at).toInt()).also(r::readFully) }
    } catch (_: FileNotFoundException) { throw Gone() } catch (_: java.io.EOFException) { throw Gone() }
}
