package app.backchatter

import android.nfc.FormatException
import android.nfc.NdefMessage
import android.nfc.Tag
import android.nfc.TagLostException
import android.nfc.tech.IsoDep
import android.nfc.tech.MifareClassic
import android.nfc.tech.MifareUltralight
import android.nfc.tech.Ndef
import android.nfc.tech.NdefFormatable
import android.nfc.tech.NfcA
import android.nfc.tech.NfcB
import android.nfc.tech.NfcBarcode
import android.nfc.tech.NfcF
import android.nfc.tech.NfcV
import android.nfc.tech.TagTechnology
import android.os.SystemClock
import app.backchatter.NdefCode.hex
import app.backchatter.NdefCode.unhex
import java.io.IOException
import java.util.Base64

/** Talks to one tag held to the phone. An IOException means it moved away. */
object TagReader {
    /** What was read of a tag's memory. [mark] has one letter for each byte: 0 length and end, 1 what kind it is, 2 contents, 3 the tag's own, 4 unused, x not readable. */
    private class Memory(val chip: String, val map: ByteArray, val mark: CharArray, val ndef: ByteArray?, val room: Int?, val locked: Boolean?, val facts: List<Pair<String, String>> = emptyList())

    /**
     * Keeps every command sent to a tag and its reply, to store and show with the read: one step each, raw as standard
     * base64, with whether it worked and how long it took. Bounded in count and in the size of each reply. A payment
     * card's exchange is never kept here: [talk] buffers it and drops the buffer without ever handing it to a real trace.
     */
    class Trace(private val cap: Int = 256) {
        val steps = ArrayList<Map<String, Any?>>()
        private fun b64(b: ByteArray?) = b?.let { Base64.getEncoder().encodeToString(it.copyOf(minOf(it.size, 512))) }
        /** Sends [sent] through [send], times it, and keeps one step. Returns the reply. */
        fun step(name: String, sent: ByteArray, send: (ByteArray) -> ByteArray?, ok: (ByteArray?) -> Boolean): ByteArray? {
            val t0 = System.nanoTime(); val got = send(sent)
            note(name, sent, got, ok(got), (System.nanoTime() - t0) / 1_000_000)
            return got
        }
        fun note(name: String, sent: ByteArray?, got: ByteArray?, ok: Boolean, ms: Long) {
            if (steps.size >= cap) return
            steps += mapOf("name" to name, "sent" to b64(sent), "got" to b64(got), "ok" to ok, "ms" to ms)
        }
        fun take(other: Trace) { other.steps.take(cap - steps.size).let { steps += it } }
    }

    /** ISO 15693 tags send their ID last byte first. It's written the other way round, as on their labels. */
    private fun id(t: Tag): ByteArray = (t.id ?: ByteArray(0)).let { it.copyOf(minOf(it.size, 32)) }.let { if (NfcV.get(t) != null) it.reversedArray() else it }
    fun uid(t: Tag): String = id(t).joinToString(":") { "%02x".format(it) }

    private inline fun <T : TagTechnology, R> T.held(work: (T) -> R): R { connect(); try { return work(this) } finally { runCatching { close() } } }
    private fun bytes(vararg v: Int) = ByteArray(v.size) { v[it].toByte() }
    private fun ByteArray.at(i: Int) = this[i].toInt() and 255

    fun read(t: Tag): Map<String, Any?> {
        val trace = Trace()
        val n = Ndef.get(t); val a = NfcA.get(t)
        val card = IsoDep.get(t)?.let { card(it, trace) }
        // Nothing but its kind leaves this function for a payment card or passport, which also never gets told apart from another. Its exchange is never kept.
        if (card?.private == true) return Cards.closed(card.kind, card.about!!)
        val code = NfcBarcode.get(t)?.barcode
        val m = if (card != null) null else MifareClassic.get(t)?.let { classic(it, trace) } ?: a?.takeIf { it.sak.toInt() == 0 && !it.atqa.contentEquals(bytes(0, 0x0C)) }?.let { pages(t, it, trace) }
            ?: NfcV.get(t)?.let { vicinity(t, it, trace) } ?: NfcF.get(t)?.let { felica(t, it, n?.cachedNdefMessage?.toByteArray(), trace) }
        val message = m?.ndef ?: n?.cachedNdefMessage?.toByteArray() ?: code?.let(Cards::barcode)?.let { u -> runCatching { NdefCode.make("link", mapOf("u" to u)) }.getOrNull() } ?: ByteArray(0)
        val (map, mark) = if (m != null) m.map to String(m.mark) else message to NdefCode.marks(message)
        val signs = if (message.isEmpty()) emptyList() else NdefCode.signs(message)
        val shut = m != null && 'x' in m.mark && m.mark.all { it == 'x' || it == '3' }
        val about = card?.about ?: when {
            shut && MifareClassic.get(t) != null -> "It answers only a reader that has its key. Its contents can’t be read or copied."
            m == null && n == null && a?.sak?.toInt()?.and(0x18) in setOf(0x08, 0x18) -> "A MIFARE Classic card. The NFC chip in this phone can’t read that kind."
            n == null && NfcF.get(t) != null && m?.mark?.isEmpty() != false -> "A FeliCa card, used for travel and payment in Japan. Its balance and trips weren’t read."
            code != null -> "A printed NFC label. It can only be read."
            else -> null
        }
        val hist = IsoDep.get(t)?.let { it.historicalBytes ?: it.hiLayerResponse }?.takeIf { it.isNotEmpty() }
        val random = a != null && Cards.random(id(t))
        return mapOf(
            "kind" to (card?.kind ?: if (about != null && n == null && code == null) "Key or travel card" else "Tag"), "about" to about, "type" to (if (code != null) "NFC Barcode" else n?.let { type(it.type.orEmpty()) } ?: radio(t)), "chip" to (card?.chip ?: m?.chip),
            "uid" to uid(t), "random" to random, "save" to true, "size" to (n?.maxSize ?: m?.room ?: card?.room), "locked" to (if (m?.locked == true || code != null) true else n?.let { !it.isWritable } ?: m?.locked),
            "blank" to (NdefCode.empty(message) && (n != null || NdefFormatable.get(t) != null)), "used" to message.size,
            "techs" to t.techList.map { it.substringAfterLast('.') }, "atqa" to a?.atqa?.reversedArray()?.hex(), "sak" to a?.sak?.toInt()?.and(255)?.let { "%02x".format(it) }, "hist" to hist?.hex(),
            "says" to hist?.let(Cards::history).orEmpty().map { listOf(it.first, it.second) }, "apps" to card?.apps?.map { mapOf("id" to it.first, "name" to it.second) },
            "facts" to (listOfNotNull(a?.let { Cards.family(it.sak.toInt() and 255) }?.let { "Family" to it }) + card?.facts.orEmpty() + m?.facts.orEmpty()).map { listOf(it.first, it.second) },
            "ndef" to message.hex(), "records" to NdefCode.read(message), "map" to map.hex(), "mark" to mark, "signs" to signs.map { mapOf("state" to it.first, "text" to it.second) },
            "steps" to trace.steps,
        )
    }

    private fun type(s: String) = when (s) { Ndef.NFC_FORUM_TYPE_1 -> "NFC Forum Type 1"; Ndef.NFC_FORUM_TYPE_2 -> "NFC Forum Type 2"; Ndef.NFC_FORUM_TYPE_3 -> "NFC Forum Type 3"; Ndef.NFC_FORUM_TYPE_4 -> "NFC Forum Type 4"; Ndef.MIFARE_CLASSIC -> "MIFARE Classic"; else -> null }
    private fun radio(t: Tag) = when { MifareClassic.get(t) != null -> "MIFARE Classic"; IsoDep.get(t) != null -> "Smart card (ISO-DEP)"; NfcV.get(t) != null -> "ISO 15693"; NfcF.get(t) != null -> "FeliCa"; NfcB.get(t) != null -> "ISO 14443 B"; else -> "ISO 14443 A" }

    /** Finds the message among the bytes at [where], marks it, and returns it. */
    private fun place(map: ByteArray, mark: CharArray, where: IntArray): ByteArray? {
        for (i in where) if (mark[i] != 'x') mark[i] = if (map[i].toInt() == 0) '4' else '2'
        val data = ByteArray(where.size) { map[where[it]] }
        val (from, body, len) = NdefCode.find(data) ?: return null
        if ((from until body + len).any { mark[where[it]] == 'x' }) return null
        val b = data.copyOfRange(body, body + len)
        for (i in from until body) mark[where[i]] = '0'
        NdefCode.marks(b).forEachIndexed { i, c -> mark[where[body + i]] = c }
        where.getOrNull(body + len)?.let { if (map.at(it) == 0xFE) mark[it] = '0' }
        return b
    }

    // ---- NTAG and Ultralight ----

    private val NTAG = mapOf(0x12 to Pair(0x28, "ff0f3f00"), 0x3E to Pair(0x82, "ff000f00"), 0x6D to Pair(0xE2, "ff3f7f00"))

    /** A refusal puts these tags to sleep, so they are woken again. Throws when the tag is gone. */
    private fun NfcA.ask(vararg v: Int): ByteArray? = try { transceive(bytes(*v)).takeIf { it.size > 1 } } catch (e: IOException) { close(); connect(); null }

    private fun version(a: NfcA, t: Tag, trace: Trace? = null): Pair<String, Int>? {
        val raw = a.ask(0x60); trace?.note("Get version", bytes(0x60), raw, raw?.size == 8, 0)
        val v = raw?.takeIf { it.size == 8 } ?: return if (MifareUltralight.get(t)?.type == MifareUltralight.TYPE_ULTRALIGHT_C) "MIFARE Ultralight C" to 44 else null
        return when (v.at(2) shl 8 or v.at(6)) {
            0x030B -> "MIFARE Ultralight EV1" to 20; 0x030E -> "MIFARE Ultralight EV1" to 41
            0x040B -> "NTAG210" to 20; 0x040E -> "NTAG212" to 41; 0x040F -> "NTAG213" to 45; 0x0411 -> "NTAG215" to 135
            0x0413 -> if (v.at(4) == 1) "NTAG216" to 231 else "NTAG I2C" to 0
            0x0415 -> "NTAG I2C" to 0
            else -> null
        }
    }

    private fun pages(t: Tag, tech: NfcA, trace: Trace): Memory? = tech.held { a ->
        a.timeout = 600
        val v = version(a, t, trace)
        val head = a.ask(0x30, 0).also { trace.note("Read page 0", bytes(0x30, 0), it, it?.size == 16, 0) } ?: return@held null
        val cc = if (head.size == 16 && head.at(12) == 0xE1) head.at(14) * 8 else null
        val n = (v?.second?.takeIf { it > 0 } ?: cc?.let { (4 + it / 4).coerceAtMost(256) } ?: 16) * 4
        val map = ByteArray(n); val mark = CharArray(n) { 'x' }
        for (p in 0 until n step 16) {
            val r = (if (p == 0) head else a.ask(0x30, p / 4).also { trace.note("Read page ${p / 4}", bytes(0x30, p / 4), it, it?.size == 16, 0) })?.takeIf { it.size == 16 } ?: break
            for (i in p until minOf(p + 16, n)) { map[i] = r[i - p]; mark[i] = '3' }
        }
        val end = minOf(n, 16 + (cc ?: (n - 16)))
        val b = place(map, mark, IntArray((end - 16).coerceAtLeast(0)) { 16 + it })
        Memory(v?.first ?: if (MifareUltralight.get(t) != null) "MIFARE Ultralight" else "Type 2 tag", map, mark, b.takeIf { cc != null }, cc, head.at(10) == 0xFF && head.at(11) == 0xFF || cc != null && head.at(15) and 15 != 0)
    }

    /** Android locks the first pages. The larger tags have more lock bits further on, which need setting too. */
    private fun seal(t: Tag) {
        val tech = NfcA.get(t)?.takeIf { it.sak.toInt() == 0 } ?: return
        tech.held { a ->
            a.timeout = 600
            val name = version(a, t)?.first
            val size = a.ask(0x30, 0)?.takeIf { it.size == 16 && it.at(12) == 0xE1 }?.at(14) ?: return
            val (page, bits) = NTAG[size]?.takeIf { name in setOf("NTAG213", "NTAG215", "NTAG216") } ?: return
            val now = a.ask(0x30, page) ?: return
            val all = bits.unhex()
            if ((0..2).any { now[it].toInt() and all[it].toInt() != all[it].toInt() }) a.transceive(bytes(0xA2, page) + all)
        }
    }

    // ---- MIFARE Classic ----

    /** The three keys printed in the makers' own documents. Nothing else is tried. */
    private val KEYS = listOf(MifareClassic.KEY_NFC_FORUM, MifareClassic.KEY_DEFAULT, MifareClassic.KEY_MIFARE_APPLICATION_DIRECTORY)

    private fun classic(tech: MifareClassic, trace: Trace): Memory = tech.held { m ->
        val n = m.blockCount * 16; val map = ByteArray(n); val mark = CharArray(n) { 'x' }; val data = ArrayList<Int>()
        for (s in 0 until m.sectorCount) {
            val first = m.sectorToBlock(s); val last = first + m.getBlockCountInSector(s) - 1; val own = s == 0 || s == 16
            val open = try { KEYS.any { m.authenticateSectorWithKeyA(s, it) } || KEYS.any { m.authenticateSectorWithKeyB(s, it) } } catch (e: IOException) { if (s == 0) throw e else break }
            trace.note("Authenticate sector $s", bytes(0x60, s), null, open, 0)
            for (b in first..last) {
                if (!own && b != last) for (i in 0 until 16) data += b * 16 + i
                if (!open) continue
                val r = runCatching { m.readBlock(b) }.getOrNull()?.takeIf { it.size >= 16 }
                trace.note("Read block $b", bytes(0x30, b), r, r != null, 0)
                if (r == null) continue
                for (i in 0 until 16) { map[b * 16 + i] = r[i]; mark[b * 16 + i] = '3' }
            }
        }
        val b = place(map, mark, data.toIntArray())
        Memory("MIFARE Classic " + when (m.size) { MifareClassic.SIZE_MINI -> "Mini"; MifareClassic.SIZE_2K -> "2K"; MifareClassic.SIZE_4K -> "4K"; else -> "1K" }, map, mark, b, null, null)
    }

    // ---- ISO 15693 and FeliCa ----

    private const val MOST_MS = 4000

    private fun vicinity(t: Tag, tech: NfcV, trace: Trace): Memory? = tech.held { v ->
        val end = SystemClock.elapsedRealtime() + MOST_MS
        fun ask(c: Int, vararg more: Int): ByteArray? { val sent = bytes(0x22, c) + t.id + bytes(*more); val r = try { v.transceive(sent).takeIf { it.size > 1 && it.at(0) and 1 == 0 } } catch (e: IOException) { null }; trace.note("Command %02x".format(c), sent, r, r != null, 0); return r }
        val who = Cards.maker(id(t)); val info = ask(0x2B)?.let(Cards::vicinity)
        val size = info?.size?.takeIf { it > 0 } ?: ask(0x20, 0)?.let { it.size - 1 }?.takeIf { it in 1..32 } ?: return@held null
        val blocks = info?.blocks?.takeIf { it > 0 } ?: 256; val n = minOf(blocks, 256) * size
        val map = ByteArray(n); val mark = CharArray(n) { 'x' }; var many = true; var b = 0; var got = 0
        while (b < n / size && SystemClock.elapsedRealtime() < end) {
            val want = if (many) minOf(8, n / size - b) else 1
            val r = (if (many) ask(0x23, b, want - 1) else ask(0x20, b))?.takeIf { it.size == 1 + want * size }
            // Some tags take one block at a time, and a tag without a size ends where it stops answering.
            if (r == null && many) { many = false; continue }
            if (r == null && info?.blocks == null) break
            if (r != null) { for (i in 0 until want * size) { map[b * size + i] = r[1 + i]; mark[b * size + i] = '3' }; got = b + want }
            b += want
        }
        if (got == 0 && info == null) return@held null
        val len = if (info?.blocks == null) got * size else n
        val m = map.copyOf(len); val k = mark.copyOf(len)
        val head = if (len >= 8 && k[0] != 'x') when (m.at(0)) { 0xE1 -> 4; 0xE2 -> if (m.at(2) == 0) 8 else 4; else -> 0 } else 0
        val ndef = if (head == 0) null else place(m, k, IntArray(len - head) { head + it })
        Memory(who?.let { "$it, ISO 15693" } ?: "ISO 15693 tag", m, k, ndef, blocks.takeIf { info != null }?.let { it * size }, null, listOfNotNull(
            "Blocks" to if (info == null) "$got read, $size bytes each" else "$blocks of $size bytes" + if (got < blocks) ", $got read" else "", info?.use?.takeIf { it != 0 }?.let { "Used for (AFI)" to "%02x".format(it) }, info?.ref?.let { "Chip version" to "%02x".format(it) },
        ))
    }

    private fun felica(t: Tag, tech: NfcF, ndef: ByteArray?, trace: Trace): Memory = tech.held { f ->
        f.timeout = 600
        val end = SystemClock.elapsedRealtime() + MOST_MS
        fun ask(c: Int, more: ByteArray = ByteArray(0)): ByteArray? { val sent = bytes(10 + more.size, c) + t.id + more; val r = try { f.transceive(sent).takeIf { it.size > 10 && it.at(1) == c + 1 } } catch (e: IOException) { null }; trace.note("Command %02x".format(c), sent, r, r != null, 0); return r }
        val all = ask(0x0C)?.let { r -> (0 until r.at(10)).mapNotNull { i -> (11 + i * 2).takeIf { it + 2 <= r.size }?.let { r.copyOfRange(it, it + 2).hex() } } }.orEmpty().ifEmpty { listOf(f.systemCode.hex()) }.distinct().take(16)
        // Travel cards also answer with trips and balance. Only the plain memory of a tag is read.
        val lite = all.any { it == "88b4" || it == "12fc" }
        val map = ByteArray(if (lite) 14 * 16 else 0); val mark = CharArray(map.size) { 'x' }; var got = 0
        if (lite) for (b in 0 until 14) {
            if (SystemClock.elapsedRealtime() > end) break
            val r = ask(0x06, bytes(1, 0x0B, 0, 1, 0x80, b))?.takeIf { it.size >= 29 && it.at(10) == 0 && it.at(11) == 0 } ?: break
            for (i in 0 until 16) { map[b * 16 + i] = r[13 + i]; mark[b * 16 + i] = '3' }; got = b + 1
        }
        if (ndef != null && ndef.size <= got * 16 - 16) NdefCode.marks(ndef).forEachIndexed { i, c -> mark[16 + i] = c }
        Memory(if (lite) "FeliCa Lite" else "FeliCa", map.copyOf(got * 16), mark.copyOf(got * 16), ndef, null, null, listOf("Systems" to all.joinToString(", ") { c -> c + (Cards.felica(c)?.let { ": $it" } ?: "") }))
    }

    // ---- cards ----

    private val BRANDS = listOf("a000000003" to "Visa", "a000000004" to "Mastercard", "a000000524" to "RuPay", "a000000025" to "American Express", "a000000152" to "Discover", "a000000324" to "Discover", "a000000333" to "UnionPay", "a000000065" to "JCB", "a000000042" to "a French bank card", "a000000277" to "Interac")
    private val PAY = listOf("a0000000031010", "a0000000041010", "a0000005241010")
    internal class Card(val kind: String, val about: String?, val private: Boolean = false, val chip: String? = null, val room: Int? = null, val apps: List<Pair<String, String?>> = emptyList(), val facts: List<Pair<String, String>> = emptyList())

    /** Asks a card which kind it is and what it lists openly. No key is used and nothing is opened. */
    private fun card(tech: IsoDep, trace: Trace): Card = tech.held { d ->
        d.timeout = 1500
        var first = true
        talk({ req -> try { d.transceive(req).also { first = false } } catch (e: IOException) { if (first || e is TagLostException) throw e; null } }, Ndef.get(d.tag) != null, trace)
    }

    /**
     * The card exchange, apart from the phone, so it can be driven by a test. [send] carries one command to the card and
     * brings its reply, or null. Every command and reply is buffered and kept in [trace] only once the card is known not
     * to be a payment card or passport: for those the buffer is dropped, so their exchange never leaves this function.
     */
    internal fun talk(send: (ByteArray) -> ByteArray?, hasNdef: Boolean, trace: Trace): Card {
        val mine = Trace(300)
        fun yes(r: ByteArray?) = r != null && r.size >= 2 && r.at(r.size - 2) == 0x90 && r.at(r.size - 1) == 0
        fun okay(r: ByteArray?) = r != null && r.size >= 2 && (r.at(r.size - 2) == 0x90 && r.at(r.size - 1) == 0 || r.at(r.size - 2) == 0x91 && r.at(r.size - 1) in setOf(0, 0xAF))
        fun ask(name: String, hex: String): ByteArray? = mine.step(name, hex.unhex(), send, ::okay)
        fun pick(id: String) = yes(ask("Select application", "00a40400%02x%s00".format(id.length / 2, id)))
        fun bank(names: Set<String>) = Card("Bank card", (if (names.isEmpty()) "It can pay." else "It can pay with ${names.joinToString(" and ")}.") + " Backchatter asked only what kind of card it is. Its number wasn’t read.", true)
        fun brand(id: String) = BRANDS.firstOrNull { id.startsWith(it.first) }?.second
        // Keeps the buffered exchange, for a card that isn't private.
        fun kept(c: Card) = c.also { trace.take(mine) }

        val pay = ask("Select payment directory", "00a404000e325041592e5359532e444446303100")
        if (yes(pay)) {
            val s = pay!!; val names = LinkedHashSet<String>()
            for (i in 0 until s.size - 7) if (s.at(i) == 0x4F && s.at(i + 1) in 5..16) brand(s.copyOfRange(i + 2, i + 7).hex())?.let { names += it }
            return bank(names)
        }
        PAY.firstOrNull(::pick)?.let { return bank(setOf(brand(it)!!)) }
        // Newer passports show only this small file before they are opened.
        if (yes(ask("Select passport app", "00a4040c07a0000002471001")) || yes(ask("Select passport file", "00a4020c02011c"))) return Card("Passport or ID card", "Its chip opens only with the details printed inside, so nothing was read.", true)

        // DESFire answers in frames: 91 AF means more follows.
        fun frame(r: ByteArray?) = r?.takeIf { it.size >= 2 && it.at(it.size - 2) == 0x91 && it.at(it.size - 1) in setOf(0, 0xAF) }?.let { it.copyOf(it.size - 2) to (it.at(it.size - 1) == 0xAF) }
        val v1 = frame(ask("Get version", "9060000000"))
        if (v1 != null) {
            val v2 = if (v1.second) frame(ask("Get version, more", "90af000000")) else null; val v3 = if (v2?.second == true) frame(ask("Get version, more", "90af000000")) else null
            Cards.desfire(v1.first, v3?.first)?.let { v ->
                ask("Select card", "905a00000300000000"); val list = frame(ask("List applications", "906a000000")); val all = list?.first
                val apps = if (list?.second == true) all!! + (frame(ask("List applications, more", "90af000000"))?.first ?: ByteArray(0)) else all
                val name = v["chip"] as String; val plain = hasNdef; val door = name.startsWith("MIFARE DESFire")
                return kept(Card(if (plain && !door) "Tag" else "Key or travel card", if (plain && !door) null else "A $name card, used for doors and travel. What’s in it answers only a reader that has its key.", chip = name, room = v["room"] as Int?,
                    apps = apps?.let(Cards::desfireApps).orEmpty().map { it to null }, facts = listOfNotNull("Chip version" to v["version"] as String, (v["made"] as String?)?.let { "Made" to it }, if (apps == null) "Applications" to "It doesn’t list them without a key" else null)))
            }
        }
        val own = if (yes(ask("Select directory", "00a4020c022f00"))) (1..8).asSequence().map { ask("Read directory", "00b2%02x0400".format(it)) }.takeWhile(::yes).flatMap { r -> Cards.dir(r!!.copyOf(r.size - 2)) }.toList() else emptyList()
        // Its own list can name a payment application too.
        own.mapNotNull { brand(it.first) }.toSet().let { if (it.isNotEmpty()) return bank(it) }
        if (own.any { it.first.startsWith("a000000247") }) return Card("Passport or ID card", "Its chip opens only with the details printed inside, so nothing was read.", true)
        val apps = (own.map { it.first to (it.second ?: Cards.app(it.first)) } + Cards.ASK.filter(::pick).map { it to Cards.app(it) }).distinctBy { it.first }
        fun has(s: String) = apps.any { it.first.startsWith(s) }
        return kept(when {
            has("a000000647") -> Card("Security key", "It signs you in to accounts. Its secret can’t be read.", apps = apps)
            has("315449") -> Card("Travel card", "A Calypso travel card. Its trips and balance weren’t read.", apps = apps)
            has("a000000440") -> Card("Key card", "An HID Seos card, used for doors. What’s in it answers only a reader that has its key.", apps = apps)
            has("a000000308") -> Card("Work or government ID", "A PIV card. What it holds about a person wasn’t read.", apps = apps)
            hasNdef -> Card("Tag", null, apps = apps)
            else -> Card("Smart card", if (apps.isEmpty()) "It doesn’t say what it’s for, and its contents need a key." else "It lists what it can do. Its contents need a key.", apps = apps)
        })
    }

    // ---- writing ----

    /** What the owner asked to have written. It stays until it worked or the owner gave up. */
    class Work(val bytes: ByteArray, val lock: Boolean, val tag: String?, val name: String) {
        /** The owner agreed to replace what the tag holds. */
        @Volatile var over = false
        /** The tag a write has begun on, which may hold half a message. */
        var begun: String? = null
    }

    /** Null while the owner has something to do first. Otherwise whether it's locked now, and what to say about that. */
    class Done(val locked: Boolean, val note: String?)

    private fun small(need: Int, room: Int): Nothing = throw Cant("This tag has room for $room bytes and this needs $need. Use a larger tag.")

    fun write(t: Tag, w: Work, allowed: () -> Unit, say: (String, Map<String, Any?>) -> Unit): Done? {
        val id = uid(t); val b = w.bytes
        val msg = try { NdefMessage(b) } catch (e: FormatException) { throw Cant("Android can’t write this message") }
        val n = Ndef.get(t)
        if (n == null) {
            val f = NdefFormatable.get(t) ?: throw Cant("This kind of tag can’t hold a message")
            NfcA.get(t)?.takeIf { it.sak.toInt() == 0 }?.held { a -> when (version(a, t)?.second ?: 16) { 16, 20 -> 48; 41 -> 128; 44, 45 -> 144; 135 -> 504; 231 -> 888; else -> null } }?.let { if (NdefCode.laid(b).first.size - 1 > it) small(b.size, it - 2) }
            allowed(); say("writing", emptyMap()); w.begun = id
            f.held { it.format(msg) }
            say("again", emptyMap())
            return null
        }
        var note: String? = null; var locked = false
        n.held { x ->
            val was = try { x.ndefMessage?.toByteArray() } catch (e: FormatException) { null } ?: ByteArray(0)
            if (!was.contentEquals(b)) {
                if (!x.isWritable) throw Cant("This tag is locked, so it can’t be changed. Use another one.")
                if (b.size > x.maxSize) small(b.size, x.maxSize)
                if (w.lock && !x.canMakeReadOnly()) throw Cant("This kind of tag can’t be locked by a phone. Turn locking off, or use another tag.")
                if (!NdefCode.empty(was) && !w.over && w.begun != id) { say("full", mapOf("say" to NdefCode.sum(was).second)); return null }
                allowed(); say("writing", emptyMap()); w.begun = id
                x.writeNdefMessage(msg)
                if (x.ndefMessage?.toByteArray()?.contentEquals(b) != true) throw Cant("The tag holds something else than what was written. Try again, and use another tag if it happens twice.")
            } else if (!x.isWritable) { locked = true; note = "It held this already, and was locked." }
            if (w.lock && !locked) {
                allowed()
                if (!x.canMakeReadOnly()) note = "Written and checked. This kind of tag can’t be locked by a phone."
                else if (x.makeReadOnly()) locked = true
                else note = "Written and checked, but the tag refused the lock."
            }
        }
        if (w.lock && locked && note == null) try { seal(t) } catch (e: IOException) { note = "Locked, but it moved away before every part was checked. Read it once to make sure." }
        return Done(locked, note)
    }
}
