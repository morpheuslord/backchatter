package app.backchatter

import app.backchatter.NdefCode.hex
import org.json.JSONArray
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter

/** What the open answers of cards and tags mean, without Android. Everything in them is hostile. */
object Cards {
    private fun ByteArray.at(i: Int) = this[i].toInt() and 255
    private val ODD = Regex("[\\p{Cntrl}\\u202A-\\u202E\\u2066-\\u2069]+")
    fun tidy(s: String, most: Int = 200) = s.replace(ODD, " ").trim().take(most)

    /** IDs of this form are made up anew for every reading. */
    fun random(uid: ByteArray) = uid.size == 4 && uid.at(0) == 8

    /** The chip family a card of ISO 14443 A names in its first answer. */
    fun family(sak: Int): String? = when (sak) {
        0x00 -> "NTAG or MIFARE Ultralight"; 0x09 -> "MIFARE Classic Mini"; 0x08, 0x88 -> "MIFARE Classic 1K"; 0x18 -> "MIFARE Classic 4K"; 0x19 -> "MIFARE Classic 2K"
        0x10, 0x11 -> "MIFARE Plus"; 0x28, 0x38 -> "Smart card that also acts as MIFARE Classic"; else -> if (sak and 0x20 != 0) "Smart card" else null
    }

    // ---- smart cards ----

    /** Companies and services by the public start of their application's name. */
    private val APPS = listOf(
        "d2760000850101" to "Readable tag (NDEF)", "a0000006472f0001" to "Security key (FIDO)", "a000000308" to "Work or government ID (PIV)", "d27600012401" to "OpenPGP", "a000000440" to "HID Seos", "a000000382" to "HID iCLASS SE",
        "315449432e494341" to "Travel card (Calypso)", "a000000291" to "Travel card (Calypso)", "a000000527" to "YubiKey", "a000000396" to "MIFARE or NXP", "a000000151" to "Card manager", "a000000018434d" to "Card manager", "a000000063" to "Certificates (PKCS 15)", "a000000247" to "Passport",
    )
    fun app(id: String) = APPS.firstOrNull { id.startsWith(it.first) }?.second
    /** What is asked for by name, each a published application that answers without a key. */
    val ASK = listOf("d2760000850101", "a0000006472f0001", "a000000308000010000100", "d27600012401", "a0000004400001010001", "315449432e494341", "a000000063504b43532d3135")

    /** The card's own list of applications (EF.DIR), as name and label. Stops at the first thing that makes no sense. */
    fun dir(b: ByteArray): List<Pair<String, String?>> {
        val out = ArrayList<Pair<String, String?>>()
        each(b, 0, b.size) { tag, from, to ->
            if (tag == 0x61) {
                var id: String? = null; var label: String? = null
                each(b, from, to) { t, f, e -> if (t == 0x4F && e - f in 5..16) id = b.copyOfRange(f, e).hex(); if (t == 0x50) label = tidy(String(b, f, e - f, Charsets.ISO_8859_1), 40) }
                id?.let { out += it to label?.ifEmpty { null } }
            }
        }
        return out.take(16)
    }

    private fun each(b: ByteArray, from: Int, to: Int, go: (Int, Int, Int) -> Unit) {
        var p = from
        while (p + 2 <= to) {
            val tag = b.at(p); val long = b.at(p + 1) == 0x81
            if (long && p + 3 > to) return
            val n = if (long) b.at(p + 2) else b.at(p + 1); val s = p + if (long) 3 else 2
            if (tag == 0 || !long && n > 127 || s + n > to) return
            go(tag, s, s + n); p = s + n
        }
    }

    private val SAYS = mapOf(1 to "Country", 2 to "Issuer", 3 to "Services", 4 to "First application", 5 to "From the issuer", 6 to "From the maker", 7 to "Abilities", 8 to "State")

    /** The historical bytes: the few a card sends by itself when it wakes up. As name and value. */
    fun history(b: ByteArray): List<Pair<String, String>> {
        if (b.isEmpty() || b.size > 64) return emptyList()
        val s = b.hex()
        if (s == "80") return listOf("Says it is" to "MIFARE DESFire")
        if (s.startsWith("c1052f2f")) return listOf("Says it is" to "MIFARE Plus")
        // Kind 0 ends with three bytes of state, kind 0x80 with none.
        if (b.at(0) == 0 || b.at(0) == 0x80) {
            val out = ArrayList<Pair<String, String>>(); var p = 1; val end = if (b.at(0) == 0) b.size - 3 else b.size
            while (p < end) { val t = b.at(p) shr 4; val n = b.at(p) and 15; if (p + 1 + n > end || t !in SAYS) break; if (n > 0) out += SAYS.getValue(t) to b.copyOfRange(p + 1, p + 1 + n).hex(); p += 1 + n }
            if (out.isNotEmpty() && p >= end) return out
        }
        return Regex("[ -~]{4,}").find(String(b, Charsets.ISO_8859_1))?.let { listOf("Calls itself" to it.value.trim()) }.orEmpty()
    }

    /** DESFire and its relatives: the three parts of the version answer, without the status. The card's number in the last part isn't kept. */
    fun desfire(hard: ByteArray, made: ByteArray?): Map<String, Any?>? {
        if (hard.size < 7 || hard.at(0) != 4) return null
        val major = hard.at(3)
        val name = when (hard.at(1)) {
            1 -> "MIFARE DESFire" + when (major) { 0 -> ""; 1 -> " EV1"; 0x12, 0x22 -> " EV2"; 0x33 -> " EV3"; else -> "" }
            2 -> "MIFARE Plus" + when (major) { 0x11 -> " EV1"; 0x22 -> " EV2"; else -> "" }
            4 -> if (major == 0x30 || major == 0x10) "NTAG 4xx DNA" else "NTAG 4xx"; 8 -> "MIFARE DESFire Light"
            else -> return null
        }
        val room = (hard.at(5) shr 1).takeIf { it in 5..17 }?.let { 1 shl it }
        fun bcd(v: Int) = (v shr 4) * 10 + (v and 15)
        val w = made?.takeIf { it.size >= 14 }?.let { bcd(it.at(12)) to bcd(it.at(13)) }?.takeIf { it.first in 1..53 && it.second in 0..99 }
        return mapOf("chip" to name, "version" to "$major.${hard.at(4)}", "room" to room, "made" to w?.let { "Week ${it.first} of ${2000 + it.second}" })
    }

    /** DESFire's own list of applications, each three bytes, last byte first. */
    fun desfireApps(b: ByteArray) = b.toList().chunked(3).filter { it.size == 3 }.map { it.reversed().toByteArray().hex() }.filter { it != "000000" }.distinct().take(28)

    // ---- ISO 15693 and FeliCa ----

    class Vicinity(val blocks: Int, val size: Int, val use: Int?, val ref: Int?)

    /** The answer to "get system information". The sizes are null when the tag keeps them to itself. */
    fun vicinity(r: ByteArray): Vicinity? {
        if (r.size < 10 || r.at(0) and 1 != 0) return null
        val f = r.at(1); var p = 10
        fun next(on: Int): Int? = if (f and on == 0 || p >= r.size) null else r.at(p++)
        next(1); val use = next(2); val n = next(4); val z = if (n == null) null else next(4)
        return Vicinity(if (z == null) 0 else n!! + 1, if (z == null) 0 else (z and 31) + 1, use, next(8))
    }

    /** Who made an ISO 15693 tag, from the ID written the usual way round (E0 first). */
    fun maker(uid: ByteArray): String? = if (uid.size != 8 || uid.at(0) != 0xE0) null else when (uid.at(1)) { 2 -> "STMicroelectronics"; 4 -> "NXP ICODE"; 5 -> "Infineon"; 7 -> "Texas Instruments Tag-it"; 8 -> "Fujitsu"; 0x16 -> "EM Microelectronic"; else -> null }

    fun felica(code: String): String? = when (code) { "0003" -> "Travel card (Suica, PASMO and others)"; "12fc" -> "Readable tag (NDEF)"; "88b4" -> "FeliCa Lite"; "fe00" -> "Payment and loyalty"; "8008" -> "Octopus"; "927a", "8592" -> "Loyalty card"; "90b7" -> "Travel card (CEPAS)"; else -> null }

    /** An NFC barcode holds a web address, shortened. */
    fun barcode(b: ByteArray): String? {
        if (b.size < 4) return null
        val how = listOf(null, "http://www.", "https://www.", "http://", "https://").getOrNull(b.at(1)) ?: return null
        val end = (2 until b.size - 2).firstOrNull { b.at(it) == 0xFE } ?: (b.size - 2)
        return String(b, 2, end - 2, Charsets.ISO_8859_1).takeIf { s -> s.isNotEmpty() && s.all { it in '!'..'~' } }?.let { how + it }
    }

    // ---- numbers typed by a USB reader ----

    /**
     * Most cheap readers act as a keyboard and type a card's number. [s] is what was typed up to Enter.
     * 8H10D is the last four bytes as ten digits. W26 is three digits of facility code and five of card number.
     */
    fun typed(s: String): Map<String, Any?>? {
        val x = s.trim().uppercase()
        if (x.length !in 4..64 || x.any { it !in ' '..'~' }) return null
        val w = Regex("(\\d{1,3})[, :-](\\d{1,5})|(\\d{3})(\\d{5})").matchEntire(x)?.groupValues?.drop(1)?.filter { it.isNotEmpty() }?.map { it.toInt() }?.takeIf { it[0] < 256 && it[1] < 65536 }
        if (w != null) return number("Facility and card number (W26)", ((w[0] shl 16) or w[1]).toLong(), 3, "It left out the first bytes, so this is only part of the card’s number.")
        val ten = Regex("\\d{10}").matches(x)
        if (ten && x.toLong() <= 0xFFFFFFFFL) return number("125 kHz card (EM4100)", x.toLong(), 4, "Typed as 8H10D. A 13.56 MHz reader types a card’s ID this way too.")
        if (!Regex("[0-9A-F]+").matches(x) || x.length % 2 != 0) return mapOf("kind" to "Typed number", "about" to "Not a form Backchatter knows.", "uid" to x, "save" to true)
        return when (x.length) {
            10 -> number("125 kHz card (EM4100)", x.drop(2).toLong(16), 4, "Typed with all five bytes. The first is the maker’s or customer’s code.") + mapOf("uid" to pairs(x), "maker" to x.take(2).toInt(16).toString())
            8 -> number("Card number, 4 bytes", x.toLong(16), 4, if (x.startsWith("08")) "A 13.56 MHz card whose ID begins with 08 makes up a new one every time." else "A 125 kHz or 13.56 MHz card, depending on your reader.")
            14 -> mapOf("kind" to "13.56 MHz card", "about" to "An ID of 7 bytes, as NTAG and MIFARE cards have.", "uid" to pairs(x), "save" to true)
            16 -> mapOf("kind" to if (x.startsWith("E0")) "ISO 15693 tag" else "Card number, 8 bytes", "about" to null, "uid" to pairs(x), "save" to true)
            24 -> mapOf("kind" to "UHF tag (EPC)", "about" to "A 96 bit product or asset number, as on shop labels.", "uid" to pairs(x), "save" to true)
            else -> mapOf("kind" to "Typed number", "about" to "${x.length / 2} bytes.", "uid" to pairs(x), "save" to true)
        }
    }
    private fun pairs(x: String) = x.lowercase().chunked(2).joinToString(":")
    private fun number(kind: String, n: Long, bytes: Int, about: String): Map<String, Any?> = mapOf(
        "kind" to kind, "about" to about, "uid" to pairs("%0${bytes * 2}X".format(n)), "save" to true,
        "ten" to if (bytes == 4) "%010d".format(n) else null, "facility" to "${(n shr 16) and 255}", "card" to "${n and 65535}",
    )

    // ---- the recorder ----

    /** What may be said about a bank card or passport, and nothing else. */
    fun closed(kind: String, about: String): Map<String, Any?> = mapOf("kind" to kind, "about" to about, "type" to kind, "save" to false, "private" to true, "used" to 0, "ndef" to "", "map" to "", "mark" to "", "records" to emptyList<Any>(), "signs" to emptyList<Any>())

    /** Two readings with the same key are one row. Cards without a lasting ID count together when they look the same. */
    fun key(d: Map<String, Any?>): String =
        if (d["uid"] != null && d["random"] != true) "id:${d["uid"]}" else "like:" + listOf(d["kind"], d["chip"], d["about"], d["hist"], d["apps"]).joinToString("|")

    /** Keeps the newer reading, unless the tag moved away and it holds less of the same. */
    fun merge(was: Map<String, Any?>, now: Map<String, Any?>): Map<String, Any?> {
        fun n(d: Map<String, Any?>) = "${d["mark"] ?: ""}".count { it != 'x' }
        val same = was["ndef"] == now["ndef"] || "${now["ndef"] ?: ""}".isEmpty()
        return if (same && n(now) < n(was)) was else if (was["ndef"] != now["ndef"]) now + mapOf("changed" to true) else if (was["changed"] == true) now + mapOf("changed" to true) else now
    }

    private val OPEN = listOf("kind", "about", "type", "chip", "uid", "random", "size", "locked", "used", "techs", "atqa", "sak", "hist", "says", "apps", "facts", "ten", "facility", "card", "maker", "ndef", "map", "mark", "asked", "far")

    /** One recorded thing as it leaves the phone. A bank card or passport takes only its kind along, whatever the record holds. */
    fun out(d: Map<String, Any?>): Map<String, Any?> = if (d["private"] == true) mapOf("kind" to d["kind"], "about" to d["about"]) else OPEN.mapNotNull { k -> d[k]?.takeIf { it != "" }?.let { k to it } }.toMap()

    /** [items] hold first, at, n and data. */
    fun json(name: String, start: Long, items: List<Map<String, Any?>>): String = JSONObject().put("from", "Backchatter").put("name", name).put("start", Instant.ofEpochMilli(start).toString())
        .put("items", JSONArray().apply { items.forEach { i -> put(JSONObject().put("first", time(i["first"])).put("last", time(i["at"])).put("times", i["n"]).also { o -> out(data(i)).forEach { (k, v) -> o.put(k, Tools.json(v)) } }) } }).toString(2)

    private fun time(v: Any?) = Instant.ofEpochMilli((v as Number).toLong()).toString()
    private fun data(i: Map<String, Any?>) = @Suppress("UNCHECKED_CAST") (i["data"] as Map<String, Any?>)

    /** One block of lines for each card, in the style of the Flipper’s files: a name, a colon, and bytes in pairs. */
    fun text(name: String, start: Long, items: List<Map<String, Any?>>, zone: ZoneId = ZoneId.systemDefault()): String = buildString {
        val f = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss").withZone(zone)
        fun t(v: Any?) = f.format(Instant.ofEpochMilli((v as Number).toLong()))
        fun line(k: String, v: Any?) { if (v != null && "$v".isNotEmpty()) append(k).append(": ").append(tidy("$v", 9000)).append('\n') }
        fun bytes(s: Any?) = "$s".replace(":", "").uppercase().chunked(2).joinToString(" ")
        line("# Backchatter recording", name); line("# Started", t(start))
        items.forEachIndexed { i, x ->
            val d = out(data(x))
            append("\n# ${i + 1}\n")
            line("Device type", d["chip"] ?: d["kind"]); line("Kind", d["kind"]); line("About", d["about"]); line("First", t(x["first"])); line("Last", t(x["at"])); line("Times", x["n"])
            d["uid"]?.let { line("UID", if (Regex("([0-9a-f]{2}:)*[0-9a-f]{2}").matches("$it")) bytes(it) else it) }
            if (d["random"] == true) line("# ID", "Made up anew every time")
            line("ATQA", d["atqa"]?.let(::bytes)); line("SAK", d["sak"]?.let(::bytes)); line("Historical bytes", d["hist"]?.let(::bytes)); line("Technologies", (d["techs"] as? List<*>)?.joinToString(", "))
            line("Number, ten digits", d["ten"]); line("Facility code", d["facility"]); line("Card number", d["card"]); line("Size", d["size"])
            (d["apps"] as? List<*>)?.forEach { a -> (a as? Map<*, *>)?.let { line("Application", listOfNotNull(it["id"], it["name"]).joinToString(" ")) } }
            line("Asked for", (d["asked"] as? List<*>)?.joinToString(", ")); line("Result", d["far"])
            line("NDEF", d["ndef"]?.let(::bytes))
            val map = "${d["map"] ?: ""}"; val mark = "${d["mark"] ?: ""}"
            if (map.length == mark.length * 2) for (p in mark.indices step 4) if (p / 4 < 4096) line("Page ${p / 4}", (p until minOf(p + 4, mark.length)).joinToString(" ") { if (mark[it] == 'x') "??" else map.substring(it * 2, it * 2 + 2).uppercase() })
        }
    }

    /** What a reader did while the phone stood in for a tag. */
    class Contact {
        val asked = LinkedHashSet<String>()
        private var far = 0
        val all get() = far == 3
        /** [whole] is true once the reader took the last byte. */
        fun heard(c: ByteArray, r: ByteArray, whole: Boolean) {
            if (c.size < 2) return
            val ok = r.size >= 2 && r.at(r.size - 2) == 0x90 && r.at(r.size - 1) == 0
            if (c.at(1) == 0xA4 && c.size > 5 && c.at(2) == 4) { val n = c.at(4).coerceAtMost(16); if (asked.size < 16 && c.size >= 5 + n) asked += c.copyOfRange(5, 5 + n).hex(); if (ok) far = maxOf(far, 1) }
            else if (c.at(1) == 0xB0 && ok) far = maxOf(far, if (whole) 3 else 2)
        }
        val words get() = listOf("It didn’t find what it asked for", "It found the tag and read nothing", "It read part of the tag", "It read the whole tag")[far]
        fun data() = mapOf("kind" to "A reader asked this phone", "asked" to asked.toList(), "names" to asked.map { app(it) ?: "Something unknown" }, "far" to words)
    }
}
