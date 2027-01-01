package app.backchatter.engine

import java.net.InetAddress

/** Reads the server name an app asks for. Works on untrusted bytes: anything odd gives null, never an exception. */
object Names {
    sealed interface Hello {
        data class Found(val host: String?) : Hello
        /** It looks like the start of a handshake, but more bytes are needed. */
        data object More : Hello
        data object NotTls : Hello
    }

    /** Server name from the first bytes of a TLS connection. */
    fun tls(b: ByteArray, n: Int): Hello {
        if (n < 1) return Hello.More
        if (b[0].toInt() != 0x16) return Hello.NotTls
        if (n < 5) return Hello.More
        if (b[1].toInt() != 3) return Hello.NotTls
        val end = 5 + u16(b, 3)
        if (n < end) return Hello.More
        return Hello.Found(runCatching { sni(b, 5, end) }.getOrNull())
    }

    private fun sni(b: ByteArray, from: Int, end: Int): String? {
        if (b[from].toInt() != 1) return null
        var i = from + 4 + 2 + 32
        i += 1 + u8(b, i)
        i += 2 + u16(b, i)
        i += 1 + u8(b, i)
        val stop = minOf(end, i + 2 + u16(b, i))
        i += 2
        while (i + 4 <= stop) {
            val type = u16(b, i)
            val len = u16(b, i + 2)
            i += 4
            if (type == 0 && i + 5 <= stop && u8(b, i + 2) == 0) return host(b, i + 5, minOf(stop, i + 5 + u16(b, i + 3)))
            i += len
        }
        return null
    }

    /** Host header of a plain HTTP request. */
    fun http(b: ByteArray, n: Int): String? {
        val head = String(b, 0, minOf(n, 4096), Charsets.ISO_8859_1)
        if (!METHOD.containsMatchIn(head)) return null
        return HOST.find(head)?.groupValues?.get(1)?.trim()?.substringBefore(':')?.lowercase()?.takeIf(::valid)
    }

    /** Addresses a DNS answer gives, with the name that was asked for. */
    fun dns(b: ByteArray, off: Int, n: Int): List<Pair<InetAddress, String>> = runCatching {
        val p = b.copyOfRange(off, off + n)
        if (u8(p, 2) and 0x80 == 0 || u16(p, 4) != 1) return emptyList()
        val asked = StringBuilder()
        var i = 12
        while (true) {
            val len = u8(p, i++)
            if (len == 0) break
            if (len > 63) return emptyList()
            if (asked.isNotEmpty()) asked.append('.')
            asked.append(String(p, i, len, Charsets.ISO_8859_1))
            i += len
        }
        i += 4
        val name = asked.toString().lowercase().takeIf(::valid) ?: return emptyList()
        val out = ArrayList<Pair<InetAddress, String>>()
        repeat(u16(p, 6)) {
            i = skipName(p, i)
            val type = u16(p, i)
            val len = u16(p, i + 8)
            i += 10
            if (type == 1 && len == 4 || type == 28 && len == 16) out += InetAddress.getByAddress(p.copyOfRange(i, i + len)) to name
            i += len
        }
        out
    }.getOrDefault(emptyList())

    private fun skipName(p: ByteArray, from: Int): Int {
        var i = from
        while (true) {
            val len = u8(p, i)
            if (len == 0) return i + 1
            if (len and 0xc0 == 0xc0) return i + 2
            i += 1 + len
        }
    }

    private fun host(b: ByteArray, from: Int, to: Int) = String(b, from, to - from, Charsets.ISO_8859_1).lowercase().takeIf(::valid)
    private fun valid(s: String) = s.length in 1..253 && s.all { it in 'a'..'z' || it in '0'..'9' || it == '.' || it == '-' || it == '_' }
    private fun u8(b: ByteArray, o: Int) = b[o].toInt() and 0xff
    private fun u16(b: ByteArray, o: Int) = (u8(b, o) shl 8) or u8(b, o + 1)
    private val METHOD = Regex("^(GET|POST|PUT|HEAD|DELETE|OPTIONS|PATCH|CONNECT) ")
    private val HOST = Regex("\r\nhost:([^\r\n]+)", RegexOption.IGNORE_CASE)
}
