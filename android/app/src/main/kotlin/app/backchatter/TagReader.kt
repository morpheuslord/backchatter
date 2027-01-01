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
import android.nfc.tech.NfcF
import android.nfc.tech.NfcV
import android.nfc.tech.TagTechnology
import app.backchatter.NdefCode.hex
import app.backchatter.NdefCode.unhex
import java.io.IOException

/** Talks to one tag held to the phone. An IOException means it moved away. */
object TagReader {
    /** What was read of a tag's memory. [mark] has one letter for each byte: 0 length and end, 1 what kind it is, 2 contents, 3 the tag's own, 4 unused, x not readable. */
    private class Memory(val chip: String, val map: ByteArray, val mark: CharArray, val ndef: ByteArray?, val room: Int?, val locked: Boolean?)

    fun uid(t: Tag): String = t.id?.joinToString(":") { "%02x".format(it) }.orEmpty()

    private inline fun <T : TagTechnology, R> T.held(work: (T) -> R): R { connect(); try { return work(this) } finally { runCatching { close() } } }
    private fun bytes(vararg v: Int) = ByteArray(v.size) { v[it].toByte() }
    private fun ByteArray.at(i: Int) = this[i].toInt() and 255

    fun read(t: Tag): Map<String, Any?> {
        val n = Ndef.get(t)
        val card = IsoDep.get(t)?.let(::card)
        val m = if (card != null) null else MifareClassic.get(t)?.let(::classic) ?: NfcA.get(t)?.takeIf { it.sak.toInt() == 0 && !it.atqa.contentEquals(bytes(0, 0x0C)) }?.let { pages(t, it) }
        val ndef = m?.ndef ?: n?.cachedNdefMessage?.toByteArray() ?: ByteArray(0)
        val private = card?.third == true
        val message = if (private) ByteArray(0) else ndef
        val (map, mark) = if (m != null) m.map to String(m.mark) else message to NdefCode.marks(message)
        val signs = if (message.isEmpty()) emptyList() else NdefCode.signs(message)
        val about = card?.second ?: when {
            m != null && m.mark.all { it == 'x' || it == '3' } && 'x' in m.mark -> "It answers only a reader that has its key. Its contents can’t be read or copied."
            m == null && n == null && NfcA.get(t)?.sak?.toInt()?.and(0x18) in setOf(0x08, 0x18) -> "A MIFARE Classic card. The NFC chip in this phone can’t read that kind."
            m == null && n == null && NfcF.get(t) != null -> "A FeliCa card, used for travel and payment in Japan. Its contents need a key."
            else -> null
        }
        return mapOf(
            "kind" to (card?.first ?: if (about != null && n == null) "Key or travel card" else "Tag"), "about" to about, "type" to (n?.let { type(it.type.orEmpty()) } ?: radio(t)), "chip" to m?.chip,
            // A payment card or passport is never told apart from another of its kind.
            "uid" to if (private) null else uid(t), "save" to !private, "size" to (n?.maxSize ?: m?.room), "locked" to if (private) null else (if (m?.locked == true) true else n?.let { !it.isWritable } ?: m?.locked),
            "blank" to (!private && NdefCode.empty(ndef) && (n != null || NdefFormatable.get(t) != null)), "used" to message.size,
            "ndef" to message.hex(), "records" to NdefCode.read(message), "map" to map.hex(), "mark" to mark, "signs" to signs.map { mapOf("state" to it.first, "text" to it.second) },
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

    private fun version(a: NfcA, t: Tag): Pair<String, Int>? {
        val v = a.ask(0x60)?.takeIf { it.size == 8 } ?: return if (MifareUltralight.get(t)?.type == MifareUltralight.TYPE_ULTRALIGHT_C) "MIFARE Ultralight C" to 44 else null
        return when (v.at(2) shl 8 or v.at(6)) {
            0x030B -> "MIFARE Ultralight EV1" to 20; 0x030E -> "MIFARE Ultralight EV1" to 41
            0x040B -> "NTAG210" to 20; 0x040E -> "NTAG212" to 41; 0x040F -> "NTAG213" to 45; 0x0411 -> "NTAG215" to 135
            0x0413 -> if (v.at(4) == 1) "NTAG216" to 231 else "NTAG I2C" to 0
            0x0415 -> "NTAG I2C" to 0
            else -> null
        }
    }

    private fun pages(t: Tag, tech: NfcA): Memory? = tech.held { a ->
        a.timeout = 600
        val v = version(a, t)
        val head = a.ask(0x30, 0) ?: return@held null
        val cc = if (head.size == 16 && head.at(12) == 0xE1) head.at(14) * 8 else null
        val n = (v?.second?.takeIf { it > 0 } ?: cc?.let { (4 + it / 4).coerceAtMost(256) } ?: 16) * 4
        val map = ByteArray(n); val mark = CharArray(n) { 'x' }
        for (p in 0 until n step 16) {
            val r = (if (p == 0) head else a.ask(0x30, p / 4))?.takeIf { it.size == 16 } ?: break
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

    private fun classic(tech: MifareClassic): Memory = tech.held { m ->
        val n = m.blockCount * 16; val map = ByteArray(n); val mark = CharArray(n) { 'x' }; val data = ArrayList<Int>()
        for (s in 0 until m.sectorCount) {
            val first = m.sectorToBlock(s); val last = first + m.getBlockCountInSector(s) - 1; val own = s == 0 || s == 16
            val open = try { KEYS.any { m.authenticateSectorWithKeyA(s, it) } || KEYS.any { m.authenticateSectorWithKeyB(s, it) } } catch (e: IOException) { if (s == 0) throw e else break }
            for (b in first..last) {
                if (!own && b != last) for (i in 0 until 16) data += b * 16 + i
                if (!open) continue
                val r = runCatching { m.readBlock(b) }.getOrNull()?.takeIf { it.size >= 16 } ?: continue
                for (i in 0 until 16) { map[b * 16 + i] = r[i]; mark[b * 16 + i] = '3' }
            }
        }
        val b = place(map, mark, data.toIntArray())
        Memory("MIFARE Classic " + when (m.size) { MifareClassic.SIZE_MINI -> "Mini"; MifareClassic.SIZE_2K -> "2K"; MifareClassic.SIZE_4K -> "4K"; else -> "1K" }, map, mark, b, null, null)
    }

    // ---- cards ----

    private val BRANDS = listOf("a000000003" to "Visa", "a000000004" to "Mastercard", "a000000524" to "RuPay", "a000000025" to "American Express", "a000000152" to "Discover", "a000000324" to "Discover", "a000000333" to "UnionPay", "a000000065" to "JCB", "a000000042" to "a French bank card", "a000000277" to "Interac")

    /** Asks a card only which kind it is: its name, what to say about it, and whether it's private. Null for a plain tag. */
    private fun card(tech: IsoDep): Triple<String, String, Boolean>? = tech.held { d ->
        d.timeout = 1500
        var first = true
        fun ask(hex: String): ByteArray? = try { d.transceive(hex.unhex()).also { first = false } } catch (e: IOException) { if (first || e is TagLostException) throw e; null }
        fun yes(r: ByteArray?) = r != null && r.size >= 2 && r.at(r.size - 2) == 0x90 && r.at(r.size - 1) == 0
        val pay = ask("00a404000e325041592e5359532e444446303100")
        if (yes(pay)) {
            val s = pay!!; val names = LinkedHashSet<String>()
            for (i in 0 until s.size - 7) if (s.at(i) == 0x4F && s.at(i + 1) in 5..16) s.copyOfRange(i + 2, i + 7).hex().let { id -> BRANDS.firstOrNull { it.first == id }?.let { names += it.second } }
            return Triple("Bank card", (if (names.isEmpty()) "It can pay." else "It can pay with ${names.joinToString(" and ")}.") + " Backchatter asked only what kind of card it is. Its number wasn’t read.", true)
        }
        if (yes(ask("00a4040c07a0000002471001"))) return Triple("Passport or ID card", "Its chip opens only with the details printed inside, so nothing was read.", true)
        if (yes(ask("00a4040008a0000006472f000100"))) return Triple("Security key", "It signs you in to accounts. Its secret can’t be read.", false)
        val v = ask("9060000000")
        if (v != null && v.size >= 9 && v.at(v.size - 2) == 0x91 && v.at(v.size - 1) == 0xAF && v.at(1) == 1)
            return Triple("Key or travel card", "A MIFARE DESFire card, used for doors and travel. It answers only a reader that has its key.", false)
        if (Ndef.get(d.tag) != null) null else Triple("Smart card", "It doesn’t say what it’s for, and its contents need a key.", false)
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
