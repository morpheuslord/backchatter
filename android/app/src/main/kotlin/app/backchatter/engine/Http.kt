package app.backchatter.engine

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.util.zip.GZIPInputStream
import java.util.zip.Inflater
import java.util.zip.InflaterInputStream

/** The first line and headers of an HTTP/1.1 message, kept as they were sent. */
class Head(val first: String, val headers: List<Pair<String, String>>) {
    operator fun get(name: String) = headers.firstOrNull { it.first.equals(name, true) }?.second
    fun without(vararg names: String) = Head(first, headers.filterNot { h -> names.any { it.equals(h.first, true) } })
    fun with(name: String, value: String) = Head(first, headers.filterNot { it.first.equals(name, true) } + (name to value))
    val method get() = first.substringBefore(' ')
    val path get() = first.substringAfter(' ', "/").substringBeforeLast(" HTTP/", first.substringAfter(' ', "/"))
    val status get() = first.split(' ').getOrNull(1)?.toIntOrNull() ?: 0
    val chunked get() = headers.any { it.first.equals("Transfer-Encoding", true) && it.second.contains("chunked", true) }
    val length get() = this["Content-Length"]?.trim()?.toLongOrNull()
    override fun toString() = buildString { append(first).append("\r\n"); for ((k, v) in headers) append(k).append(": ").append(v).append("\r\n") }

    companion object {
        fun parse(text: String): Head {
            val l = text.replace("\r\n", "\n").split('\n')
            return Head(l[0].trim(), l.drop(1).filter { it.contains(':') }.map { it.substringBefore(':').trim() to it.substringAfter(':').trim() })
        }
    }
}

object Http {
    private const val HEAD = 128 * 1024

    private fun line(i: InputStream, budget: IntArray): String? {
        val b = ByteArrayOutputStream(80)
        while (true) {
            val c = i.read()
            if (c < 0) return if (b.size() == 0) null else throw EOFException()
            if (c == '\n'.code) return b.toString("ISO-8859-1").removeSuffix("\r")
            b.write(c)
            if (--budget[0] < 0) throw IOException("Header too long")
        }
    }

    /** Null when the other side closed the connection between messages. */
    fun head(i: InputStream): Head? {
        val budget = intArrayOf(HEAD)
        var first = line(i, budget) ?: return null
        if (first.isEmpty()) first = line(i, budget) ?: return null
        val h = ArrayList<Pair<String, String>>()
        while (true) {
            val l = line(i, budget) ?: throw EOFException()
            if (l.isEmpty()) return Head(first, h)
            val c = l.indexOf(':')
            if (c > 0) h += l.take(c).trim() to l.drop(c + 1).trim()
        }
    }

    enum class Body { NONE, LENGTH, CHUNKED, UNTIL_CLOSE }

    fun requestBody(h: Head) = if (h.chunked) Body.CHUNKED else if ((h.length ?: 0) > 0) Body.LENGTH else Body.NONE
    fun responseBody(h: Head, method: String) = when {
        method == "HEAD" || h.status in 100..199 || h.status == 204 || h.status == 304 -> Body.NONE
        h.chunked -> Body.CHUNKED
        h.length != null -> if (h.length == 0L) Body.NONE else Body.LENGTH
        else -> Body.UNTIL_CLOSE
    }

    /** Copies a body as it was framed. [keep] receives the contents without framing. Returns the size of the contents. */
    fun copy(kind: Body, h: Head, i: InputStream, o: OutputStream?, keep: (ByteArray, Int) -> Unit): Long {
        val b = ByteArray(16384)
        var total = 0L
        fun move(n: Long) {
            var left = n
            while (left > 0) {
                val r = i.read(b, 0, minOf(left, b.size.toLong()).toInt())
                if (r < 0) throw EOFException()
                o?.write(b, 0, r); keep(b, r); left -= r; total += r
            }
        }
        when (kind) {
            Body.NONE -> Unit
            Body.LENGTH -> move(h.length ?: 0)
            Body.UNTIL_CLOSE -> while (true) { val r = i.read(b); if (r < 0) break; o?.write(b, 0, r); o?.flush(); keep(b, r); total += r }
            Body.CHUNKED -> while (true) {
                val l = line(i, intArrayOf(4096)) ?: throw EOFException()
                val n = l.substringBefore(';').trim().toLong(16)
                o?.write("$l\r\n".toByteArray(Charsets.ISO_8859_1))
                if (n < 0) throw IOException("Bad chunk")
                if (n == 0L) {
                    while (true) { val t = line(i, intArrayOf(HEAD)) ?: break; o?.write("$t\r\n".toByteArray(Charsets.ISO_8859_1)); if (t.isEmpty()) break }
                    o?.flush()
                    return total
                }
                move(n)
                line(i, intArrayOf(8))
                o?.write(CRLF); o?.flush()
            }
        }
        o?.flush()
        return total
    }

    private val CRLF = "\r\n".toByteArray()

    /** The contents as the server meant them, without compression. Stops at [most] bytes, and at whatever arrived if it was cut off. */
    fun plain(b: ByteArray, encoding: String?, most: Int = 2_000_000): ByteArray {
        val i = when (encoding?.trim()?.lowercase()) {
            "gzip", "x-gzip" -> runCatching { GZIPInputStream(ByteArrayInputStream(b)) }.getOrNull() ?: return b
            "deflate" -> InflaterInputStream(ByteArrayInputStream(b), Inflater(b.isEmpty() || (b[0].toInt() and 0x0f) != 8))
            else -> return b
        }
        val out = ByteArrayOutputStream()
        val buf = ByteArray(8192)
        try { while (out.size() < most) { val r = i.read(buf); if (r < 0) break; out.write(buf, 0, r) } } catch (_: IOException) { if (out.size() == 0) return b }
        return out.toByteArray()
    }

    fun texty(type: String?, b: ByteArray): Boolean {
        val t = type?.lowercase().orEmpty()
        if (t.startsWith("image/") && !t.contains("svg") || t.startsWith("video/") || t.startsWith("audio/") || t.startsWith("font/")) return false
        val n = minOf(b.size, 2000)
        return (0 until n).count { b[it] in 0..8 || b[it] in 14..26 } * 20 <= n
    }
}
