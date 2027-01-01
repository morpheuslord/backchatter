package app.backchatter

import android.app.Activity
import android.content.ComponentName
import android.content.ContentValues
import android.content.Context
import android.content.pm.PackageManager
import android.hardware.usb.UsbConstants
import android.media.AudioManager
import android.media.ToneGenerator
import android.nfc.NfcAdapter
import android.nfc.Tag
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.SystemClock
import android.os.VibrationEffect
import android.os.Vibrator
import android.provider.MediaStore
import android.view.InputDevice
import io.flutter.plugin.common.MethodCall
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.time.Instant
import java.time.ZoneId
import kotlin.concurrent.thread

/** Keeps every tag and card that was held to the phone while a recording runs, one row each. */
object Recorder {
    private const val MOST = 5000
    private const val CLOSED = "While Backchatter was closed"
    private const val ASKED = "Readers that asked this phone"
    private const val TYPED = "USB reader"

    fun running(store: Store) = store.one("SELECT id FROM nfcrec WHERE ended = 0 ORDER BY id DESC LIMIT 1")?.get("id") as Long?

    fun answer(a: MainActivity, store: Store, call: MethodCall): Any? {
        fun s(k: String) = call.argument<String>(k)
        val id = call.argument<Number>("id")?.toLong(); val now = System.currentTimeMillis()
        return when (call.method) {
            "nfc.recs" -> store.all("SELECT r.*, (SELECT COUNT(*) FROM nfcitem WHERE rec = r.id) AS items FROM nfcrec r ORDER BY r.ended = 0 DESC, r.start DESC LIMIT 300")
            "nfc.rec" -> (store.one("SELECT * FROM nfcrec WHERE id = ?", id) ?: throw Cant("This recording is gone")) + mapOf("items" to store.all("SELECT id, first, at, n, how, title, sub FROM nfcitem WHERE rec = ? ORDER BY at DESC", id))
            "nfc.item" -> store.one("SELECT i.*, r.name AS rec_name FROM nfcitem i JOIN nfcrec r ON r.id = i.rec WHERE i.id = ?", id) ?: throw Cant("This record is gone")
            "nfc.record" -> running(store) ?: store.put("nfcrec", "name" to name(s("name")), "start" to now, "ended" to 0).also { Live.tell("recs") }
            "nfc.end" -> { store.run("UPDATE nfcrec SET ended = ? WHERE ended = 0", now); Live.tell("recs"); null }
            "nfc.recname" -> { store.run("UPDATE nfcrec SET name = ? WHERE id = ?", name(s("name")), id); Live.tell("recs"); null }
            "nfc.recdrop" -> { store.transact { store.run("DELETE FROM nfcitem WHERE rec = ?", id); store.run("DELETE FROM nfcrec WHERE id = ?", id) }; Live.tell("recs"); null }
            "nfc.itemdrop" -> { store.run("DELETE FROM nfcitem WHERE id = ?", id); Live.tell("recs"); null }
            "nfc.export" -> export(a, store, id!!, s("as") == "json")
            "nfc.typed" -> typed(a, store, s("text")!!.take(200), now)
            "nfc.closed" -> { call.argument<Boolean>("on")?.let { closed(a, it) }; a.packageManager.getComponentEnabledSetting(part(a)) == PackageManager.COMPONENT_ENABLED_STATE_ENABLED }
            "nfc.came" -> { val c = came; came = null; c }
            "nfc.bands" -> {
                fun last(w: String) = store.one("SELECT id, at, result FROM run WHERE tool = 'nfc' AND data NOT LIKE '%\"wrote\":true%' AND data $w ORDER BY id DESC LIMIT 1")
                mapOf("nfc" to last("NOT LIKE '%\"NfcV\"%'"), "vicinity" to last("LIKE '%\"NfcV\"%'"), "typed" to store.one("SELECT id, at, title AS result, sub FROM nfcitem WHERE how = 'typed' ORDER BY at DESC LIMIT 1"), "plugged" to plugged(a))
            }
            else -> error("Unknown question ${call.method}")
        }
    }

    private fun name(s: String?) = Cards.tidy(s.orEmpty(), 80).ifEmpty { throw Cant("Give it a name") }

    // ---- rows ----

    /** Where something goes that wasn't held to the phone during a recording: one list a day for each way. */
    private fun place(store: Store, name: String, now: Long): Long = running(store) ?: run {
        val day = Instant.ofEpochMilli(now).atZone(ZoneId.systemDefault()).toLocalDate().atStartOfDay(ZoneId.systemDefault()).toInstant().toEpochMilli()
        store.one("SELECT id FROM nfcrec WHERE name = ? AND start >= ? LIMIT 1", name, day)?.get("id") as Long? ?: store.put("nfcrec", "name" to name, "start" to now, "ended" to now)
    }

    class Row(val id: Long, val n: Long, val run: Long?)

    /** The place in the history of a card that is already in the running recording and still says the same. */
    fun seen(store: Store, d: Map<String, Any?>): Long? = running(store)?.let { store.one("SELECT run, data FROM nfcitem WHERE rec = ? AND key = ?", it, Cards.key(d)) }?.takeIf { map(it["data"] as String)["ndef"] == d["ndef"] }?.get("run") as Long?

    /** The same card again counts up. Within two seconds it's the same touch. */
    @Synchronized fun add(store: Store, rec: Long, how: String, title: String, sub: String, d: Map<String, Any?>, run: Long?, now: Long): Row {
        val was = if (how == "asked") null else store.one("SELECT id, n, at, data FROM nfcitem WHERE rec = ? AND key = ?", rec, Cards.key(d))
        val row = if (was != null) {
            val n = (was["n"] as Long) + if (now - was["at"] as Long > 2000) 1 else 0
            val old = map(was["data"] as String); val all = Cards.merge(old, map(Tools.json(d).toString()))
            if (all === old) store.run("UPDATE nfcitem SET at = ?, n = ? WHERE id = ?", now, n, was["id"])
            else store.run("UPDATE nfcitem SET at = ?, n = ?, title = ?, sub = ?, run = ?, data = ? WHERE id = ?", now, n, title, sub, run, JSONObject(all).toString(), was["id"])
            Row(was["id"] as Long, n, run)
        } else {
            if (store.one("SELECT COUNT(*) AS n FROM nfcitem WHERE rec = ?", rec)!!["n"] as Long >= MOST) throw Cant("This recording is full. Stop it and start a new one.")
            Row(store.put("nfcitem", "rec" to rec, "key" to if (how == "asked") "asked:$now" else Cards.key(d), "first" to now, "at" to now, "n" to 1, "how" to how, "title" to title.take(200), "sub" to sub.take(300), "run" to run, "data" to Tools.json(d).toString()), 1, run)
        }
        Live.tell("recs")
        return row
    }

    private fun plain(v: Any?): Any? = when (v) { JSONObject.NULL -> null; is JSONObject -> v.keys().asSequence().associateWith { plain(v.get(it)) }; is JSONArray -> List(v.length()) { plain(v.get(it)) }; else -> v }
    @Suppress("UNCHECKED_CAST") fun map(json: String) = plain(JSONObject(json)) as Map<String, Any?>

    /** A short sound and a tap in the hand. Silent mode mutes the sound. */
    fun signal(c: Context) {
        runCatching { ToneGenerator(AudioManager.STREAM_NOTIFICATION, 80).let { t -> t.startTone(ToneGenerator.TONE_PROP_ACK, 150); thread { Thread.sleep(400); t.release() } } }
        runCatching { c.getSystemService(Vibrator::class.java).vibrate(VibrationEffect.createOneShot(60, VibrationEffect.DEFAULT_AMPLITUDE)) }
    }

    // ---- a reader that asks this phone ----

    fun asked(c: Context, contact: Cards.Contact) {
        val ids = contact.asked.ifEmpty { return }; val d = contact.data(); val store = Store.of(c); val now = System.currentTimeMillis()
        val what = ids.joinToString(" and ") { Cards.app(it) ?: it }
        add(store, place(store, ASKED, now), "asked", "A reader asked this phone for $what", contact.words, d, null, now)
        Outbox.add(store, "nfc.reader", now, mapOf("title" to "A reader asked this phone for $what", "detail" to contact.words))
    }

    // ---- a USB reader that types ----

    private fun typed(c: Context, store: Store, s: String, now: Long): Any {
        val d = Cards.typed(s) ?: throw Cant("That doesn’t look like a card number")
        val sub = listOfNotNull(d["ten"], d["facility"]?.let { "facility $it, card ${d["card"]}" }, d["uid"].takeIf { d["ten"] == null }).joinToString(", ")
        val row = add(store, place(store, TYPED, now), "typed", d["kind"] as String, sub, d, null, now)
        if (row.n == 1L) Outbox.add(store, "nfc.read", now, mapOf("type" to d["kind"], "uid" to d["uid"], "ndef" to ""))
        signal(c)
        return d + mapOf("item" to row.id, "n" to row.n, "at" to now)
    }

    /** RTL-SDR, HackRF and Airspy. Only recognised, to say that they aren't used yet. */
    private val SDR = setOf("0bda:2832", "0bda:2838", "1d50:6089", "1d50:60a1")

    /** What is plugged in that could read or receive, as far as Android says without asking. */
    private fun plugged(c: Context): List<Map<String, Any?>> {
        val usb = runCatching { Usb.manager(c).deviceList.values.take(16) }.getOrDefault(emptyList()).mapNotNull { d ->
            val id = "%04x:%04x".format(d.vendorId, d.productId)
            val kind = if (id in SDR) "sdr" else if ((0 until minOf(d.interfaceCount, 32)).any { d.getInterface(it).interfaceClass == UsbConstants.USB_CLASS_CSCID }) "ccid" else return@mapNotNull null
            mapOf("kind" to kind, "name" to (Claims.clean(runCatching { d.productName }.getOrNull()) ?: "A USB device"))
        }
        return usb + InputDevice.getDeviceIds().toList().mapNotNull(InputDevice::getDevice).filter { !it.isVirtual && it.isExternal && it.sources and InputDevice.SOURCE_KEYBOARD == InputDevice.SOURCE_KEYBOARD }.take(8).map { mapOf("kind" to "keys", "name" to (Claims.clean(it.name) ?: "A keyboard")) }
    }

    // ---- tags while the app is closed ----

    @Volatile private var came: Any? = null
    @Volatile private var since = 0L
    private fun part(c: Context) = ComponentName(c, TagActivity::class.java)
    private fun closed(c: Context, on: Boolean) = c.packageManager.setComponentEnabledSetting(part(c), if (on) PackageManager.COMPONENT_ENABLED_STATE_ENABLED else PackageManager.COMPONENT_ENABLED_STATE_DEFAULT, PackageManager.DONT_KILL_APP)

    /** Reads it at once, because it may be gone when the screens are up. Any app could send this, so one at a time. */
    fun arrived(c: Context, t: Tag) {
        val now = SystemClock.elapsedRealtime()
        if (since > 0 && now - since < 20_000) return
        since = now
        thread(name = "tag") {
            came = try { Nfc.keepRead(c, Store.of(c), t) { s, n -> place(s, CLOSED, n) }.first }
            catch (e: IOException) { "The tag moved away too soon. Hold it still for a second." } catch (e: SecurityException) { "The tag moved away too soon. Hold it still for a second." }
            catch (e: Cant) { e.message } catch (e: Throwable) { android.util.Log.e("Backchatter", "Tag not understood", e); "The phone couldn’t make sense of this tag" }
            since = 0
            Live.tell("came")
        }
    }

    // ---- export ----

    private fun export(c: Context, store: Store, id: Long, json: Boolean): String {
        val r = store.one("SELECT * FROM nfcrec WHERE id = ?", id) ?: throw Cant("This recording is gone")
        val items = store.all("SELECT first, at, n, data FROM nfcitem WHERE rec = ? ORDER BY first", id).map { it + mapOf("data" to map(it["data"] as String)) }
        val name = r["name"] as String; val start = r["start"] as Long
        val title = name.replace(Regex("[^\\p{L}\\p{N} ._-]"), "").trim().take(60).ifEmpty { "Recording" } + if (json) ".json" else ".txt"
        val v = ContentValues().apply { put(MediaStore.Downloads.DISPLAY_NAME, title); put(MediaStore.Downloads.MIME_TYPE, if (json) "application/json" else "text/plain"); put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS) }
        val to = c.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, v) ?: throw Cant("Android didn’t allow the file")
        try { c.contentResolver.openOutputStream(to)!!.bufferedWriter().use { it.write(if (json) Cards.json(name, start, items) else Cards.text(name, start, items)) } } catch (_: IOException) { c.contentResolver.delete(to, null, null); throw Cant("The file didn’t fit in Downloads") }
        return title
    }
}

/** Gets a tag from Android while Backchatter is closed. Off until the owner switches it on. Nothing on the tag is opened. */
class TagActivity : Activity() {
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        val t = runCatching { if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(NfcAdapter.EXTRA_TAG, Tag::class.java) else @Suppress("DEPRECATION") intent.getParcelableExtra(NfcAdapter.EXTRA_TAG) }.getOrNull()
        if (t != null) { Recorder.arrived(applicationContext, t); packageManager.getLaunchIntentForPackage(packageName)?.let(::startActivity) }
        finish()
    }
}
