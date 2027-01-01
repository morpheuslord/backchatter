package app.backchatter

import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager
import android.nfc.NfcAdapter
import android.nfc.Tag
import android.nfc.cardemulation.CardEmulation
import android.nfc.cardemulation.HostApduService
import android.os.Bundle
import android.os.SystemClock
import android.util.Log
import app.backchatter.NdefCode.hex
import app.backchatter.NdefCode.unhex
import io.flutter.plugin.common.MethodCall
import java.io.IOException
import java.lang.ref.WeakReference
import java.util.UUID
import java.util.concurrent.ExecutionException
import java.util.concurrent.FutureTask

/** Answers every "nfc.…" question from the screens. Runs on a background thread. */
object Nfc {
    fun answer(a: MainActivity, store: Store, call: MethodCall): Any? {
        fun s(k: String) = call.argument<String>(k)
        val now = System.currentTimeMillis()
        return when (call.method) {
            "nfc.status" -> { if (shown == null) hide(a); mapOf("has" to (adapter(a) != null), "on" to (adapter(a)?.isEnabled == true), "emulate" to a.packageManager.hasSystemFeature(PackageManager.FEATURE_NFC_HOST_CARD_EMULATION)) }
            "nfc.read" -> listen(a, store, null)
            "nfc.write" -> {
                a.needLab()
                val t = s("id")?.let { tag(store, it) }; val b = t?.get("ndef") as ByteArray? ?: run(store, call.argument<Number>("run"))["ndef"].let { (it as String).unhex() }
                if (NdefCode.empty(b)) throw Cant("There is nothing in it to write")
                listen(a, store, TagReader.Work(b, call.argument<Boolean>("lock") == true, s("id"), t?.get("name") as String? ?: "A copy"))
            }
            "nfc.over" -> { work?.let { w -> w.over = true; held?.let { met(a, store, w, it) } }; null }
            "nfc.stop" -> { quiet(a); null }
            "nfc.list" -> store.all("SELECT * FROM tag ORDER BY changed DESC").map(::row)
            "nfc.tag" -> tag(store, s("id")!!).let { t ->
                val b = t["ndef"] as ByteArray? ?: ByteArray(0); val (map, mark) = if (b.isEmpty()) "" to "" else NdefCode.laid(b).let { it.first.hex() to it.second }
                row(t) + mapOf("records" to NdefCode.read(b), "whole" to NdefCode.whole(b), "map" to map, "mark" to mark, "signs" to signs(b),
                    "log" to store.all("SELECT at, result, data FROM run WHERE tool = 'nfc' AND data LIKE ? ORDER BY id DESC LIMIT 50", "%\"tag\":\"${t["id"]}\"%"))
            }
            "nfc.make" -> try {
                val b = NdefCode.make(s("kind")!!, fields(call)); val (on, mark) = NdefCode.laid(b)
                mapOf("map" to on.hex(), "mark" to mark)
            } catch (e: Cant) { mapOf("why" to e.message) }
            "nfc.save" -> keep(store, s("id"), s("name")!!, NdefCode.make(s("kind")!!, fields(call)), null, now)
            "nfc.keep" -> (call.argument<Number>("item")?.let { i -> Recorder.map((store.one("SELECT data FROM nfcitem WHERE id = ?", i.toLong()) ?: throw Cant("This record is gone"))["data"] as String) } ?: run(store, call.argument<Number>("run"))).let { r ->
                if (r["save"] != true) throw Cant("This kind of card isn’t kept")
                keep(store, null, s("name")!!, (r["ndef"] as String? ?: "").unhex(), r["uid"] as String?, now)
            }
            "nfc.rename" -> { store.run("UPDATE tag SET name = ?, rev = rev + 1, changed = ? WHERE id = ?", name(s("name")!!), now, s("id")); Live.tell("tags"); null }
            "nfc.delete" -> tag(store, s("id")!!).also { store.run("DELETE FROM tag WHERE id = ?", it["id"]); Live.tell("tags") }
            // Undo, straight after a delete.
            "nfc.back" -> { store.put("tag", *COLUMNS.map { it to call.argument<Any?>(it) }.toTypedArray()); Live.tell("tags"); null }
            "nfc.history" -> store.all("SELECT id, at, state, result FROM run WHERE tool = 'nfc' ORDER BY id DESC LIMIT 300")
            "nfc.ran" -> store.one("SELECT id, at, state, result, data FROM run WHERE id = ?", call.arguments)
            "nfc.latest" -> store.one("SELECT at, data FROM run WHERE tool = 'nfc' ORDER BY id DESC LIMIT 1")?.let { r ->
                val d = org.json.JSONObject(r["data"] as String)
                d.optString("map").ifEmpty { null }?.let { mapOf("at" to r["at"], "map" to it, "mark" to d.optString("mark"), "chip" to d.optString("chip").ifEmpty { null }) }
            }
            "nfc.show" -> { a.needLab(); show(a, tag(store, s("id")!!)) }
            "nfc.hide" -> { hide(a); null }
            else -> Recorder.answer(a, store, call)
        }
    }

    // ---- library ----

    private val COLUMNS = listOf("id", "name", "type", "ndef", "uid", "made", "changed", "rev", "lock", "written")
    private fun tag(store: Store, id: String) = store.one("SELECT * FROM tag WHERE id = ?", id) ?: throw Cant("This tag isn’t in the library any more")
    private fun row(t: Map<String, Any?>): Map<String, Any?> { val b = t["ndef"] as ByteArray? ?: ByteArray(0); val (k, say) = NdefCode.sum(b); return t - "ndef" + mapOf("kind" to k, "say" to say, "size" to b.size) }
    private fun signs(b: ByteArray) = if (b.isEmpty()) emptyList() else NdefCode.signs(b).map { mapOf("state" to it.first, "text" to it.second) }
    private fun fields(call: MethodCall) = call.argument<Map<*, *>>("v").orEmpty().entries.associate { "${it.key}" to "${it.value ?: ""}" }
    private fun name(s: String) = s.trim().take(80).ifEmpty { throw Cant("Give it a name") }

    private fun run(store: Store, id: Number?): Map<String, Any?> {
        val d = store.one("SELECT data FROM run WHERE id = ? AND tool = 'nfc'", id?.toLong())?.get("data") as String? ?: throw Cant("That read isn’t kept any more. Read the tag again.")
        return org.json.JSONObject(d).let { j -> j.keys().asSequence().associateWith { k -> j.get(k).takeIf { it != org.json.JSONObject.NULL } } }
    }

    /** A change raises rev, and the newer one wins on the server. The message is kept as it is, without the tag's own length and end marks. */
    private fun keep(store: Store, id: String?, name: String, b: ByteArray, uid: String?, now: Long): String {
        if (b.size > NdefCode.MOST) throw Cant("This message is too long for the library")
        val was = id?.let { tag(store, it) }; val key = id ?: uuid(now)
        store.put("tag", "id" to key, "name" to name(name), "type" to NdefCode.sum(b).first, "ndef" to b, "uid" to (was?.get("uid") ?: uid), "made" to (was?.get("made") ?: now), "changed" to now,
            "rev" to ((was?.get("rev") as Long? ?: 0) + 1), "lock" to (was?.get("lock") ?: 0), "written" to (was?.get("written") ?: 0))
        Live.tell("tags")
        return key
    }

    /** Starts with the time, as the server asks (UUIDv7). */
    private fun uuid(now: Long): String { val r = UUID.randomUUID(); return UUID(now shl 16 or 0x7000 or (r.mostSignificantBits and 0xFFF), r.leastSignificantBits).toString() }

    // ---- listening for tags ----

    @Volatile private var work: TagReader.Work? = null
    @Volatile private var held: Tag? = null
    private var hooked = WeakReference<MainActivity>(null)

    private fun adapter(c: Context): NfcAdapter? = NfcAdapter.getDefaultAdapter(c)
    private fun say(step: String, more: Map<String, Any?> = emptyMap()) { Live.tell("nfc", mapOf("step" to step) + more) }

    private fun <T> ui(a: MainActivity, work: () -> T): T { val f = FutureTask(work); a.runOnUiThread(f); return try { f.get() } catch (e: ExecutionException) { throw e.cause ?: e } }

    private fun ready(a: MainActivity): NfcAdapter {
        val n = adapter(a) ?: throw Cant("This phone has no NFC")
        if (!n.isEnabled) throw Cant("NFC is off")
        return n
    }

    /** Everything ends when the owner leaves the app. */
    private fun hook(a: MainActivity) { if (hooked.get() !== a) { hooked = WeakReference(a); a.paused += { quiet(a); hide(a); say("paused") } } }

    private fun listen(a: MainActivity, store: Store, w: TagReader.Work?) {
        val n = ready(a); hide(a)
        // A recording has its own sound, which comes only once a tag is kept.
        val own = w == null && Recorder.running(store) != null
        ui(a) {
            hook(a); work = w
            val kinds = (if (own) NfcAdapter.FLAG_READER_NO_PLATFORM_SOUNDS else 0) or NfcAdapter.FLAG_READER_NFC_BARCODE or NfcAdapter.FLAG_READER_NFC_A or NfcAdapter.FLAG_READER_NFC_B or NfcAdapter.FLAG_READER_NFC_F or NfcAdapter.FLAG_READER_NFC_V
            n.enableReaderMode(a, { t -> met(a, store, w, t) }, kinds, null)
        }
    }

    private fun quiet(a: MainActivity) = ui(a) {
        work = null
        val n = adapter(a) ?: return@ui
        // Without this Android would open the link of a tag that is still at the phone.
        held?.let { t -> runCatching { n.ignore(t, 1000, null, null) } }; held = null
        runCatching { n.disableReaderMode(a) }
    }

    @Synchronized private fun met(a: MainActivity, store: Store, w: TagReader.Work?, t: Tag) {
        held = t
        // A write that is over stays quiet until the screen asks for something new.
        if (w !== work) return
        say("found")
        try {
            if (w == null) read(a, store, t) else {
                val d = TagReader.write(t, w, a::needLab) { step, more -> say(step, more) } ?: return
                work = null
                wrote(store, w, d, TagReader.uid(t))
            }
        } catch (e: Cant) { say("failed", mapOf("why" to e.message)) }
        catch (e: IOException) { say("lost", mapOf("begun" to (w?.begun == TagReader.uid(t)))) }
        catch (e: SecurityException) { say("lost") } // Android's word for a tag that was replaced by another
        catch (e: Throwable) { Log.e("Backchatter", "Tag not understood", e); say("failed", mapOf("why" to "The phone couldn’t make sense of this tag")) }
    }

    private fun read(c: Context, store: Store, t: Tag) {
        val (id, d, row) = keepRead(c, store, t) { s, _ -> Recorder.running(s) }
        say("read", mapOf("run" to id, "at" to System.currentTimeMillis(), "data" to d, "item" to row?.id, "n" to row?.n))
    }

    /** Reads a tag and keeps it: in the history, for the server, and in the recording [into] names, if any. */
    fun keepRead(c: Context, store: Store, t: Tag, into: (Store, Long) -> Long?): Triple<Long, Map<String, Any?>, Recorder.Row?> {
        val now = System.currentTimeMillis(); val started = SystemClock.elapsedRealtime()
        // How long the tag was held and talking, kept with the exact time of the tap.
        val d = TagReader.read(t) + mapOf("at" to now, "dwell" to (SystemClock.elapsedRealtime() - started))
        val b = (d["ndef"] as String).unhex()
        val signs = NdefCode.signs(b).takeIf { b.isNotEmpty() }.orEmpty(); val worst = listOf("stop", "wait").firstOrNull { s -> signs.any { it.first == s } }
        val what = "${d["chip"] ?: d["kind"]}"; val holds = if (d["blank"] == true) "empty" else if (b.isNotEmpty()) NdefCode.sum(b).second else if (d["save"] == true) "no message" else "nothing read"
        val seen = Recorder.seen(store, d)
        // The same physical tag, across taps, and what it last held, to tell what changed.
        val tag = Tap.id(d); val prev = tag?.let { store.one("SELECT data FROM nfcitem WHERE tag = ? ORDER BY at DESC LIMIT 1", it)?.let { r -> Recorder.map(r["data"] as String) } }
        // A card that is already in this recording only counts up there.
        val id = seen ?: log(store, worst ?: "none", if (signs.isNotEmpty()) signs.first { it.first == worst }.second else "$what, $holds", d, now).also {
            if (worst == "stop") Tools.find(store, "nfc", Finding("nfc:${b.contentHashCode()}", "stop", "A tag holds something odd", "${NdefCode.sum(b).second}. ${signs.filter { it.first == "stop" }.joinToString(". ") { it.second }}.", "Don’t open it. If the tag is in a public place, someone may have put it over the real one."), now)
            emit(c, store, d, tag, prev, now)
            Live.tell("runs")
        }
        val sub = if (d["private"] == true) "${d["about"]}".substringBefore(".") else listOfNotNull((d["uid"] as String?)?.let { if (d["random"] == true) "A new ID every time" else it }, holds.replaceFirstChar { it.uppercase() }).joinToString(", ")
        val row = into(store, now)?.let { Recorder.add(store, it, "tag", if (d["kind"] == "Tag") what else "${d["kind"]}", sub, d, id, now) }
        // The new columns: the stable tag id, the parts understood and not, and the exchange. Never for a payment card.
        if (row != null) store.run("UPDATE nfcitem SET tag = ?, fields = ?, unknown = ?, steps = ? WHERE id = ?", tag, Tap.fields(d, prev), Tap.unknown(d), steps(d), row.id)
        if (row != null) Recorder.signal(c)
        return Triple(id, d, row)
    }

    private fun wrote(store: Store, w: TagReader.Work, d: TagReader.Done, uid: String) {
        val now = System.currentTimeMillis(); val (map, mark) = NdefCode.laid(w.bytes); val how = if (d.locked) "Written and locked" else "Written"
        store.transact {
            if (w.tag != null) store.run("UPDATE tag SET written = written + 1, rev = rev + 1, changed = ? WHERE id = ?", now, w.tag)
            log(store, "ok", "$how: ${w.name}", mapOf("wrote" to true, "tag" to w.tag, "name" to w.name, "uid" to uid, "locked" to d.locked, "used" to w.bytes.size, "ndef" to w.bytes.hex(), "records" to NdefCode.read(w.bytes), "map" to map.hex(), "mark" to mark), now)
            Outbox.add(store, "event", now, mapOf("title" to "NFC tag written", "detail" to "${w.name}${if (d.locked) ", locked" else ""}"))
        }
        Live.tell("runs"); Live.tell("tags")
        say("done", mapOf("locked" to d.locked, "note" to d.note, "size" to w.bytes.size))
    }

    private fun log(store: Store, state: String, line: String, d: Map<String, Any?>, now: Long) = store.put("run", "tool" to "nfc", "at" to now, "state" to state, "result" to line, "data" to Tools.json(d).toString())

    /** The exchange as json, kept with the read. A payment card has none. */
    private fun steps(d: Map<String, Any?>): String? =
        (d["steps"] as? List<*>)?.takeIf { it.isNotEmpty() && d["private"] != true }?.let { Tools.json(it).toString() }

    /** Sends the read to the owner's server at the tap. A payment card sends only its kind, never its exchange. */
    private fun emit(c: Context, store: Store, d: Map<String, Any?>, tag: String?, prev: Map<String, Any?>?, now: Long) {
        val body = Cards.out(d).toMutableMap()
        val labels = ArrayList<String>()
        if (d["locked"] == true) labels += "locked"
        if (d["private"] != true) {
            tag?.let { body["tag"] = it }
            d["dwell"]?.let { body["dwell"] = it }
            val steps = d["steps"] as? List<*>
            steps?.takeIf { it.isNotEmpty() }?.let { body["steps"] = it }
            if (steps?.any { (it as? Map<*, *>)?.get("ok") == false } == true) labels += "refused"
            Tap.changed(prev, d)?.let { body["changed"] = it }
            Tap.unknown(d)?.let { body["unknown"] = it }
        }
        Emit.record(c, store, "nfc", "nfc.read", uuid(now), now, body, labels = labels.ifEmpty { null })
    }

    // ---- the phone as a tag ----

    private class Shown(val card: Type4, val until: Long)
    @Volatile private var showing: Shown? = null
    /** Ends with the Lab, whatever the screen does. */
    val shown: Type4? get() = showing?.takeIf { SystemClock.elapsedRealtime() < it.until }?.card

    private fun part(c: Context) = ComponentName(c, ShowTag::class.java)
    private fun enable(c: Context, on: Boolean) = c.packageManager.setComponentEnabledSetting(part(c), if (on) PackageManager.COMPONENT_ENABLED_STATE_ENABLED else PackageManager.COMPONENT_ENABLED_STATE_DEFAULT, PackageManager.DONT_KILL_APP)

    private fun show(a: MainActivity, t: Map<String, Any?>) {
        val b = t["ndef"] as ByteArray? ?: ByteArray(0)
        if (NdefCode.empty(b)) throw Cant("There is nothing in it to show")
        val n = ready(a); quiet(a)
        if (!a.packageManager.hasSystemFeature(PackageManager.FEATURE_NFC_HOST_CARD_EMULATION)) throw Cant("This phone can’t stand in for a tag")
        ui(a) { hook(a) }
        showing = Shown(Type4(b), SystemClock.elapsedRealtime() + a.lab)
        enable(a, true)
        val e = CardEmulation.getInstance(n)
        // Android takes a moment to notice that the service is there.
        for (i in 1..30) { if (ui(a) { runCatching { e.setPreferredService(a, part(a)) }.getOrDefault(false) }) return; Thread.sleep(100) }
        if (runCatching { e.isDefaultServiceForAid(part(a), Type4.AID.hex().uppercase()) }.getOrDefault(false)) return
        hide(a)
        throw Cant("Android didn’t let the phone stand in for a tag. Try again.")
    }

    private fun hide(a: MainActivity) {
        showing = null
        val n = adapter(a) ?: return
        if (a.packageManager.getComponentEnabledSetting(part(a)) != PackageManager.COMPONENT_ENABLED_STATE_ENABLED) return
        ui(a) { runCatching { CardEmulation.getInstance(n).unsetPreferredService(a) } }
        enable(a, false)
    }

    /** A reader has let go. */
    fun left(c: Context, with: Cards.Contact) {
        if (with.asked.isNotEmpty()) Thread { runCatching { Recorder.asked(c.applicationContext, with) }.onFailure { Log.e("Backchatter", "Reader not kept", it) } }.start()
        if (with.all) say("taken", mapOf("at" to System.currentTimeMillis()))
        shown?.reset()
    }
}

/** Answers a reader with the chosen tag. Switched off in Android unless the owner is showing one. */
class ShowTag : HostApduService() {
    private var contact = Cards.Contact()
    override fun processCommandApdu(c: ByteArray, extras: Bundle?): ByteArray = (Nfc.shown?.answer(c) ?: byteArrayOf(0x6A, 0x82.toByte())).also { contact.heard(c, it, Nfc.shown?.taken == true) }
    override fun onDeactivated(reason: Int) { Nfc.left(this, contact); contact = Cards.Contact() }
}
