package app.backchatter

import app.backchatter.NdefCode.hex
import app.backchatter.NdefCode.unhex
import java.io.ByteArrayOutputStream
import java.net.IDN
import java.net.URI
import java.net.URL
import java.net.URLDecoder
import java.net.URLEncoder

/** What a tag says (NDEF), built and taken apart without Android. Everything read from a tag is hostile. */
object NdefCode {
    class Damaged : Exception("The message on it is damaged")
    class Rec(val tnf: Int, val type: String, val pay: ByteArray)

    fun ByteArray.hex() = joinToString("") { "%02x".format(it) }
    fun String.unhex() = ByteArray(length / 2) { substring(it * 2, it * 2 + 2).toInt(16).toByte() }

    /** More than this is never kept: the server takes no more, and no common tag holds it. */
    const val MOST = 8192
    val EMPTY = byteArrayOf(0xD0.toByte(), 0, 0)
    private val PRE = arrayOf(
        "", "http://www.", "https://www.", "http://", "https://", "tel:", "mailto:", "ftp://anonymous:anonymous@", "ftp://ftp.", "ftps://", "sftp://", "smb://", "nfs://", "ftp://", "dav://", "news:", "telnet://", "imap:",
        "rtsp://", "urn:", "pop:", "sip:", "sips:", "tftp:", "btspp://", "btl2cap://", "btgoep://", "tcpobex://", "irdaobex://", "file://", "urn:epc:id:", "urn:epc:tag:", "urn:epc:pat:", "urn:epc:raw:", "urn:epc:", "urn:nfc:",
    )
    private const val WIFI = "application/vnd.wfa.wsc"

    private fun ByteArray.at(i: Int) = this[i].toInt() and 255
    private fun ByteArray.two(i: Int) = at(i) shl 8 or at(i + 1)
    private fun two(n: Int) = byteArrayOf((n shr 8).toByte(), n.toByte())

    // ---- bytes to records ----

    /** Visits each piece: its first header byte, where its type starts, where its contents start and where they end. */
    private fun walk(b: ByteArray, each: (head: Int, type: Int, pay: Int, end: Int) -> Unit) {
        var p = 0; var n = 0
        while (p < b.size) {
            if (++n > 64 || p + 3 > b.size) throw Damaged()
            val h = b.at(p); val short = h and 0x10 != 0; val id = h and 8 != 0
            val start = p + (if (short) 3 else 6) + (if (id) 1 else 0)
            if (start > b.size) throw Damaged()
            val len = if (short) b.at(p + 2).toLong() else b.two(p + 2).toLong() shl 16 or b.two(p + 4).toLong()
            val pay = start + b.at(p + 1) + (if (id) b.at(start - 1) else 0)
            if (pay + len > b.size) throw Damaged()
            each(p, start, pay, (pay + len).toInt())
            p = (pay + len).toInt()
            if (h and 0x40 != 0) return
        }
    }

    fun parse(b: ByteArray): List<Rec> {
        val out = ArrayList<Rec>(); var open: Rec? = null
        walk(b) { head, type, pay, end ->
            val h = b.at(head); val body = b.copyOfRange(pay, end); val was = open
            val r = if (was != null) { if (h and 7 != 6) throw Damaged(); Rec(was.tnf, was.type, was.pay + body) } else Rec(h and 7, String(b, type, b.at(head + 1), Charsets.UTF_8), body)
            if (h and 0x20 != 0) open = r else { open = null; out += r }
        }
        if (open != null) throw Damaged()
        return out
    }

    fun empty(b: ByteArray) = b.isEmpty() || runCatching { parse(b).all { it.tnf == 0 } }.getOrDefault(false)

    /** One digit for each byte: 1 says what kind it is, 2 is the contents. */
    fun marks(b: ByteArray): String {
        val m = CharArray(b.size) { '2' }
        runCatching { walk(b) { head, _, pay, _ -> m.fill('1', head, pay) } }
        return String(m)
    }

    /** The message with the length and the end mark it gets on a tag, and the same digits. 0 is length and end. */
    fun laid(b: ByteArray): Pair<ByteArray, String> {
        val head = if (b.size < 255) byteArrayOf(3, b.size.toByte()) else byteArrayOf(3, -1) + two(b.size)
        return (head + b + 0xFE.toByte()) to "0".repeat(head.size) + marks(b) + "0"
    }

    /** Where the message sits in a tag's memory: the first byte of its block, its first byte and its length. */
    fun find(m: ByteArray): Triple<Int, Int, Int>? {
        var p = 0
        while (p < m.size) {
            val kind = m.at(p)
            if (kind == 0) { p++; continue }
            if (kind == 0xFE || p + 1 >= m.size) return null
            val long = m.at(p + 1) == 255
            if (long && p + 3 >= m.size) return null
            val body = p + if (long) 4 else 2; val len = if (long) m.two(p + 2) else m.at(p + 1)
            if (body + len > m.size) return null
            if (kind == 3) return Triple(p, body, len)
            p = body + len
        }
        return null
    }

    // ---- making ----

    fun pack(l: List<Rec>): ByteArray = ByteArrayOutputStream().apply {
        l.forEachIndexed { i, r ->
            val t = r.type.toByteArray(); val n = r.pay.size; val short = n < 256
            write((if (i == 0) 0x80 else 0) or (if (i == l.lastIndex) 0x40 else 0) or (if (short) 0x10 else 0) or r.tnf); write(t.size)
            if (short) write(n) else { write(two(n ushr 16)); write(two(n)) }
            write(t); write(r.pay)
        }
    }.toByteArray()

    private fun uri(s: String): Rec { val i = PRE.indices.filter { s.startsWith(PRE[it]) }.maxBy { PRE[it].length }; return Rec(1, "U", byteArrayOf(i.toByte()) + s.substring(PRE[i].length).toByteArray()) }
    private fun tlv(id: Int, v: ByteArray) = two(id) + two(v.size) + v

    /** The bytes for what the owner filled in. Says what is missing. */
    fun make(kind: String, v: Map<String, String>): ByteArray {
        fun f(k: String, need: String? = null) = v[k].orEmpty().trim().also { if (it.isEmpty() && need != null) throw Cant(need) }
        fun flat(s: String) = s.replace(Regex("[\\r\\n]+"), " ").replace(Regex("([\\\\;,])"), "\\\\$1")
        val r = when (kind) {
            "link" -> f("u", "Fill in an address").let { s ->
                if (s.any { it.isWhitespace() }) throw Cant("An address can’t have spaces")
                val u = if (Regex("^[a-zA-Z][a-zA-Z0-9+.-]*:.*").matches(s) && !Regex("^[^/:]+\\.[^/:]+:\\d+(/.*)?$").matches(s)) s else "https://$s"
                if (Regex("https?://", RegexOption.IGNORE_CASE).matches(u)) throw Cant("Fill in an address")
                uri(u)
            }
            "text" -> Rec(1, "T", byteArrayOf(2) + "en".toByteArray() + f("t", "Fill in the text").toByteArray())
            "wifi" -> {
                // Spaces count in both of these.
                val s = v["s"].orEmpty().toByteArray(); val p = v["p"].orEmpty().toByteArray(); val open = p.isEmpty()
                if (s.isEmpty()) throw Cant("Fill in the network’s name")
                if (s.size > 32) throw Cant("A network’s name has at most 32 letters")
                if (!open && p.size !in 8..64) throw Cant("A Wi-Fi password has 8 to 63 letters")
                Rec(2, WIFI, tlv(0x100E, tlv(0x1026, byteArrayOf(1)) + tlv(0x1045, s) + tlv(0x1003, two(if (open) 1 else 0x20)) + tlv(0x100F, two(if (open) 1 else 8)) + tlv(0x1027, p) + tlv(0x1020, ByteArray(6) { -1 })))
            }
            "card" -> Rec(2, "text/vcard", listOfNotNull("BEGIN:VCARD", "VERSION:3.0", "FN:" + flat(f("n", "Fill in a name")), f("p").ifEmpty { null }?.let { "TEL:" + flat(it) }, f("m").ifEmpty { null }?.let { "EMAIL:" + flat(it) }, "END:VCARD").joinToString("\r\n").toByteArray())
            "tel" -> f("p", "Fill in a number").filter { it.isDigit() || it == '+' }.ifEmpty { throw Cant("Fill in a number") }.let { uri("tel:$it") }
            "mail" -> f("m", "Fill in an e-mail address").let { m ->
                if (!Regex("[^\\s@?&]+@[^\\s@?&]+").matches(m)) throw Cant("That isn’t an e-mail address")
                uri("mailto:$m" + f("s").let { if (it.isEmpty()) "" else "?subject=" + URLEncoder.encode(it, "UTF-8").replace("+", "%20") })
            }
            "app" -> f("a", "Fill in the app’s package name").let { if (!Regex("[A-Za-z]\\w*(\\.[A-Za-z]\\w*)+").matches(it)) throw Cant("A package name looks like com.example.app"); Rec(4, "android.com:pkg", it.toByteArray()) }
            else -> throw Cant("This can’t be made here")
        }
        return pack(listOf(r)).also { if (it.size > MOST) throw Cant("That’s too long for any tag") }
    }

    // ---- records to words ----

    /** Letters that turn text around or can't be seen. */
    private val HIDDEN = Regex("[\\p{Cntrl}&&[^\\n\\r\\t]]|[\\u202A-\\u202E\\u2066-\\u2069]")
    private val UNSEEN = Regex("[\\p{Cntrl}\\s\\u00AD\\u200B-\\u200F\\u202A-\\u202E\\u2060-\\u2069\\uFEFF]")
    private fun tidy(s: String) = s.replace(HIDDEN, "\uFFFD")
    private fun rec(kind: String, say: String, vararg v: Pair<String, String>) = mapOf("kind" to kind, "say" to tidy(say).replace(Regex("\\s+"), " ").trim().take(200), "v" to v.associate { it.first to tidy(it.second) })

    private fun address(r: Rec): String? = when {
        r.tnf == 1 && r.type == "U" && r.pay.isNotEmpty() -> PRE.getOrElse(r.pay.at(0)) { "" } + String(r.pay, 1, r.pay.size - 1, Charsets.UTF_8)
        r.tnf == 3 -> r.type
        else -> null
    }
    private fun words(r: Rec): String? {
        if (r.tnf != 1 || r.type != "T" || r.pay.isEmpty()) return null
        val skip = 1 + (r.pay.at(0) and 63)
        return if (skip > r.pay.size) null else String(r.pay, skip, r.pay.size - skip, if (r.pay.at(0) and 128 != 0) Charsets.UTF_16 else Charsets.UTF_8)
    }
    private fun inside(r: Rec) = if (r.tnf == 1 && r.type == "Sp") runCatching { parse(r.pay) }.getOrDefault(emptyList()) else emptyList()

    private fun wifi(b: ByteArray): Map<String, String> {
        val v = HashMap<String, String>()
        fun go(from: Int, to: Int, deep: Int) {
            var p = from
            while (p + 4 <= to) {
                val id = b.two(p); val n = b.two(p + 2); val s = p + 4
                if (s + n > to) return
                when (id) { 0x100E -> if (deep == 0) go(s, s + n, 1); 0x1045 -> v["s"] = String(b, s, n, Charsets.UTF_8); 0x1027 -> v["p"] = String(b, s, n, Charsets.UTF_8) }
                p = s + n
            }
        }
        go(0, b.size, 0)
        return v
    }

    private fun card(s: String): Map<String, String> {
        val l = s.replace(Regex("\\r?\\n[ \\t]"), "").lines()
        fun g(k: String) = l.firstNotNullOfOrNull { Regex("(?:\\w+\\.)?$k(?:;[^:]*)?:(.*)", RegexOption.IGNORE_CASE).matchEntire(it)?.groupValues?.get(1)?.trim() }?.replace(Regex("\\\\([\\\\;,])"), "$1").orEmpty()
        return mapOf("n" to g("FN").ifEmpty { g("N").split(';').filter { it.isNotBlank() }.joinToString(" ") }, "p" to g("TEL"), "m" to g("EMAIL"))
    }

    private fun describe(r: Rec): Map<String, Any?> {
        address(r)?.let { u ->
            val low = u.lowercase()
            return if (low.startsWith("tel:")) u.drop(4).let { rec("tel", it, "p" to it) }
            else if (low.startsWith("mailto:")) {
                val m = u.drop(7).substringBefore('?'); val s = u.substringAfter('?', "").split('&').firstOrNull { it.startsWith("subject=", true) }?.substringAfter('=')?.let { runCatching { URLDecoder.decode(it.replace("+", "%2B"), "UTF-8") }.getOrNull() }.orEmpty()
                rec("mail", m, "m" to m, "s" to s)
            } else rec("link", u.replace(UNSEEN, "\uFFFD"), "u" to u.replace(UNSEEN, "\uFFFD"))
        }
        words(r)?.let { return rec("text", it, "t" to it) }
        inside(r).let { l -> l.firstOrNull { address(it) != null }?.let { u -> val t = l.firstNotNullOfOrNull(::words); return describe(u) + if (t == null) emptyMap() else mapOf("title" to tidy(t).take(200)) } }
        val type = r.type.lowercase()
        return when {
            r.tnf == 0 -> rec("empty", "Empty")
            r.tnf == 4 && type == "android.com:pkg" -> String(r.pay, Charsets.UTF_8).let { rec("app", it, "a" to it) }
            r.tnf == 2 && type == WIFI -> wifi(r.pay).let { rec("wifi", it["s"] ?: "No name", "s" to it["s"].orEmpty(), "p" to it["p"].orEmpty()) }
            r.tnf == 2 && type in setOf("text/vcard", "text/x-vcard") -> card(String(r.pay, Charsets.UTF_8)).let { rec("card", it["n"]!!.ifEmpty { "No name" }, *it.toList().toTypedArray()) }
            r.tnf == 2 && type == "text/plain" -> String(r.pay, Charsets.UTF_8).let { rec("text", it, "t" to it) }
            r.tnf == 2 && type.startsWith("application/vnd.bluetooth") -> rec("raw", "Bluetooth pairing, ${r.pay.size} bytes")
            else -> rec("raw", "${r.type.ifEmpty { "Unknown kind" }.take(80)}, ${r.pay.size} bytes")
        }
    }

    /** Each record as kind, one line, and its fields. Never throws. */
    fun read(b: ByteArray): List<Map<String, Any?>> = if (b.isEmpty()) emptyList() else try { parse(b).filter { it.tnf != 0 }.map(::describe) } catch (e: Damaged) { listOf(rec("raw", "Damaged message")) }

    /** The library's word for it, which the server uses too, and one line. */
    fun sum(b: ByteArray): Pair<String, String> = read(b).let { l -> if (l.isEmpty()) "raw" to "Empty" else (l[0]["kind"] as String) to "${l[0]["say"]}" + if (l.size > 1) ", and ${l.size - 1} more" else "" }

    /** Editing keeps only the fields. True when that loses nothing. */
    fun whole(b: ByteArray): Boolean = read(b).singleOrNull()?.let { r -> @Suppress("UNCHECKED_CAST") runCatching { make(r["kind"] as String, r["v"] as Map<String, String>).contentEquals(b) }.getOrDefault(false) } ?: false

    // ---- tricks ----

    private val PAYS = setOf("upi", "paytmmp", "phonepe", "tez", "gpay", "bitcoin", "ethereum", "lightning")
    private val STARTS = setOf("intent", "android-app", "javascript", "data", "file", "content")

    private fun web(s: String): URI { val u = URL(s); return URI(u.protocol, u.userInfo, IDN.toASCII(u.host), u.port, u.path.ifEmpty { "/" }, null, null) }

    /** What is odd about a message, as state and words. */
    fun signs(b: ByteArray): List<Pair<String, String>> {
        val l = try { parse(b) } catch (e: Damaged) { return listOf("wait" to "The message on it is damaged") }
        return l.flatMap { r -> listOf(r) + inside(r) }.flatMap { r ->
            buildList {
                address(r)?.let { s ->
                    val how = s.substringBefore(':', "").lowercase()
                    if (UNSEEN.containsMatchIn(s)) add("stop" to "The link has letters you can’t see")
                    when (how) {
                        "http", "https" -> addAll(runCatching { Links.signs(web(s)).map { (k, v) -> k to if (v == "It isn’t encrypted") "The page it opens isn’t encrypted" else v } }.getOrDefault(listOf("stop" to "This isn’t a web address")))
                        in PAYS -> add("wait" to "It opens a payment app with the details filled in. Check who gets the money")
                        in STARTS -> add("stop" to "It tries to start something inside an app")
                        "tel" -> if (s.contains('*') || s.contains('#') || s.contains("%2", true)) add("stop" to "It dials a code that can change your operator’s settings")
                        "sms", "smsto" -> add("wait" to "It prepares a text message. Some numbers cost money")
                    }
                }
                inside(r).let { i ->
                    val to = i.firstNotNullOfOrNull(::address)?.let { runCatching { Links.site(web(it).host) }.getOrNull() }
                    val says = i.firstNotNullOfOrNull(::words)?.let { Regex("(?i)(?:https?://)?((?:[a-z0-9-]{1,63}\\.){1,8}[a-z]{2,63})").find(it.take(300))?.groupValues?.get(1)?.lowercase() }
                    if (to != null && says != null && Links.site(says) != to) add("stop" to "It says $says, but opens $to")
                }
                if (r.tnf == 2 && r.type.equals("application/vnd.android.package-archive", true)) add("stop" to "It carries an app to install")
                words(r)?.let { if (HIDDEN.containsMatchIn(it)) add("wait" to "The text has hidden letters") }
            }
        }.distinct()
    }
}

/** What a phone answers when it stands in for a tag (NFC Forum Type 4). Only reading works. */
class Type4(ndef: ByteArray) {
    private val file = byteArrayOf((ndef.size shr 8).toByte(), ndef.size.toByte()) + ndef
    private val cc = byteArrayOf(0, 15, 0x20, 0, MOST.toByte(), 0, 0x34, 4, 6, 0xE1.toByte(), 4, (file.size.coerceAtLeast(5) shr 8).toByte(), file.size.coerceAtLeast(5).toByte(), 0, 0xFF.toByte())
    private var app = false
    private var open: ByteArray? = null
    /** True once a reader took the last byte. */
    var taken = false; private set

    init { require(ndef.size <= 0x7FFD) }

    fun reset() { app = false; open = null; taken = false }

    fun answer(c: ByteArray): ByteArray {
        if (c.size < 4) return WRONG_LENGTH
        fun at(i: Int) = c[i].toInt() and 255
        if (at(0) != 0) return byteArrayOf(0x6E, 0)
        return when (at(1)) {
            0xA4 -> {
                val n = if (c.size > 4) at(4) else 0
                if (c.size < 5 + n) return WRONG_LENGTH
                val what = c.copyOfRange(5, 5 + n)
                if (at(2) == 4) { reset(); app = what.contentEquals(AID); return if (app) OK else MISSING }
                open = if (!app || n != 2) null else when (what.hex()) { "e103" -> cc; "e104" -> file; else -> null }
                if (open == null) MISSING else OK
            }
            0xB0 -> {
                val f = open ?: return byteArrayOf(0x69, 0x86.toByte())
                val from = at(2) shl 8 or at(3)
                if (at(2) and 0x80 != 0) return byteArrayOf(0x6A, 0x86.toByte())
                val n = when (c.size) { 5 -> if (at(4) == 0) 256 else at(4); 7 -> (at(5) shl 8 or at(6)).let { if (it == 0) 65536 else it }; else -> return WRONG_LENGTH }
                if (from >= f.size) return byteArrayOf(0x6B, 0)
                val end = (from + minOf(n, MOST)).coerceAtMost(f.size)
                if (f === file && end == f.size && end > 2) taken = true
                f.copyOfRange(from, end) + OK
            }
            else -> byteArrayOf(0x6D, 0)
        }
    }

    companion object {
        val AID = "d2760000850101".unhex()
        private const val MOST = 0xF6
        private val OK = byteArrayOf(0x90.toByte(), 0)
        private val MISSING = byteArrayOf(0x6A, 0x82.toByte())
        private val WRONG_LENGTH = byteArrayOf(0x67, 0)
    }
}
