package app.backchatter

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Environment
import android.provider.MediaStore
import app.backchatter.engine.Pcap
import io.flutter.plugin.common.MethodCall
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.concurrent.thread

/** Talks to the ESP32-P4 Nano on the USB-C port. Answers every "board.…" question, on a background thread. */
object Board {
    /** none, wrong, ask, opening, silent, blank, version, ready */
    @Volatile private var at = "none"
    private var talk: Talk? = null
    private var device = ""
    private var store: Store? = null
    private val lock = Any()
    @Volatile private var dirty = false

    // What the board last said. Every list has an end, because a broken board could talk forever.
    private var hello = emptyMap<String, Any?>()
    private var status = emptyMap<String, Any?>()
    private var progress = emptyMap<String, Any?>()
    private var usb = emptyMap<String, Any?>()
    private var update: Int? = null
    private var updateFailed = false
    private val found = LinkedHashMap<String, Map<String, Any?>>()
    private val recent = ArrayDeque<Map<String, Any?>>()
    private val rain = ArrayDeque<List<Long>>()
    private val kinds = HashMap<Char, Long>()
    private val talked = ArrayDeque<List<String>>()
    private var job: Work? = null
    private var ended: Map<String, Any?>? = null

    /** One thing the board was asked to do. */
    private class Work(val op: String, val name: String, val at: Long, val args: Map<String, Any?>) {
        @Volatile var id = 0
        var pcap: Pcap? = null
        var file: File? = null
        /** Puts the radio's own clock on real time. */
        var base = 0L
        var problem: String? = null
    }

    fun answer(a: MainActivity, store: Store, call: MethodCall): Any? {
        this.store = store
        return when (call.method) {
            "board.look" -> { a.needLab(); Usb.watch(a); look(a); state(a) }
            "board.open" -> { a.needLab(); open(a); state(a) }
            "board.start" -> { a.needLab(); start(a, call.argument("op")!!, call.argument<Map<String, Any?>>("args").orEmpty(), call.argument<String>("name").orEmpty()); state(a) }
            "board.stop" -> { ask("job.stop", ms = 4000); null }
            "board.type" -> { a.needLab(); ask("usb.type"); null }
            "board.update" -> { a.needLab(); synchronized(lock) { update = 0; updateFailed = false }; try { ask("radio.update", ms = 4000) } catch (e: Cant) { synchronized(lock) { update = null }; throw e }; dirty = true; null }
            "board.close" -> { shut(); null }
            "board.files" -> { a.needLab(); files(a) }
            "board.save" -> { a.needLab(); save(a, call.arguments as String); null }
            "board.share" -> { a.needLab(); share(a, call.arguments as String); null }
            "board.delete" -> { a.needLab(); file(a, call.arguments as String).delete(); null }
            else -> error("Unknown question ${call.method}")
        }
    }

    // ---- the cable ----
    private fun look(c: Context) {
        if (talk != null) return
        val l = Usb.manager(c).deviceList.values
        val d = l.firstOrNull(Ch343::fits)
        at = if (d == null) { if (l.isEmpty()) "none" else "wrong" } else if (!Usb.manager(c).hasPermission(d)) "ask" else if (at in setOf("silent", "blank", "version", "opening")) at else "plugged"
    }

    @Synchronized private fun open(a: MainActivity) {
        if (talk != null && at == "ready") return
        shut()
        look(a)
        val d = Usb.manager(a).deviceList.values.firstOrNull(Ch343::fits) ?: return
        if (!Usb.allowed(a, d)) { at = "ask"; return }
        at = "opening"; Live.tell("board", state(a))
        val t = try { Talk(Ch343(Usb.manager(a), d), ::event, ::packet, ::gone) } catch (e: IOException) { at = "plugged"; throw Cant(e.message ?: "The board’s port didn’t open") }
        synchronized(lock) { clear(); talk = t; device = d.deviceName }
        said(false, "hello")
        val h = t.hello()
        if (h == null) {
            at = if (t.foreign > 0) "version" else if (t.bytes > 0) "blank" else "silent"
            synchronized(lock) { if (talk === t) talk = null }
            t.close()
            return
        }
        synchronized(lock) { greeted(h) }
        at = "ready"
        watch(a, t)
        unlock(a)
    }

    /** Gives the board what is left of the Lab's time. It can't be made longer once it runs. */
    private fun unlock(a: MainActivity) {
        val r = talk?.ask("lab.open", mapOf("seconds" to (a.lab / 1000).toInt().coerceIn(1, 900))) ?: return
        said(false, "lab.open ${a.lab / 1000} s")
        if (!r.optBoolean("ok") && r.optString("err") != "lab_open") throw Cant(Claims.clean(r.optString("msg")) ?: "The board didn’t open its Lab")
    }

    /** Keeps the board awake and the screen up to date, and ends everything with the Lab. */
    private fun watch(a: MainActivity, t: Talk) = thread(name = "board watch", isDaemon = true) {
        var ping = 0L; var missed = 0
        while (talk === t) {
            val now = Talk.now()
            if (a.lab == 0L || a.isDestroyed) { shut(); break }
            if (now - ping > 2500) {
                ping = now
                if (t.ask("ping", ms = 1200) != null) { missed = 0; if (at == "silent") { at = "ready"; dirty = true } } else if (++missed >= 3 && talk === t) {
                    // It may have gone back to its first speed.
                    at = "silent"; dirty = true; t.slower()
                }
            }
            if (dirty) { dirty = false; Live.tell("board", state(a)) }
            Thread.sleep(200)
        }
    }

    /** Called when a USB device leaves. */
    fun unplugged(name: String) { if (name == device) thread(name = "board gone") { gone() } }

    private fun gone() { val was = talk; if (was != null) { finish("unplugged"); synchronized(lock) { talk = null }; was.close() }; at = "none"; Live.tell("board", mapOf("at" to "none", "ended" to ended)) }

    /** Stops the job, locks the board and lets go of the cable. */
    fun shut() {
        val t = talk ?: return
        runCatching { t.ask("lab.close", ms = 800) }
        finish("lab_closed")
        synchronized(lock) { if (talk === t) talk = null }
        t.close()
        at = "plugged"
        Live.tell("board", mapOf("at" to at, "ended" to ended))
    }

    private fun clear() {
        hello = emptyMap(); status = emptyMap(); progress = emptyMap(); usb = emptyMap(); update = null; updateFailed = false; ended = null
        found.clear(); recent.clear(); rain.clear(); kinds.clear(); talked.clear(); job = null
    }

    // ---- jobs ----
    private fun ask(op: String, args: Map<String, Any?> = emptyMap(), ms: Long = 2000): JSONObject {
        val t = talk ?: throw Cant("The board isn’t connected")
        said(false, op)
        val r = t.ask(op, args, ms) ?: throw Cant("The board didn’t answer")
        if (!r.optBoolean("ok")) throw Cant(WHY[r.optString("err")] ?: Claims.clean(r.optString("msg")) ?: "The board said no")
        return r
    }

    @Synchronized private fun start(a: MainActivity, op: String, given: Map<String, Any?>, name: String) {
        if (op !in OPS) throw Cant("The board doesn’t know that job")
        if (job != null) throw Cant(WHY["busy"]!!)
        val args = given.filterKeys { it in ARGS }
        val w = Work(op, Claims.clean(name).orEmpty(), System.currentTimeMillis(), args)
        if ((status["lab"] as? Map<*, *>)?.get("open") != true) unlock(a)
        if (op.endsWith("capture")) {
            talk?.faster()
            w.file = File(folder(a), (w.name.ifEmpty { op.substringBefore('.') }.replace(Regex("[^A-Za-z0-9 _-]"), "-").take(40).trim() + SimpleDateFormat(" yyyy-MM-dd HH.mm.ss", Locale.US).format(Date())).trim() + ".pcap")
            w.pcap = Pcap(if (op.startsWith("wifi")) Pcap.WIFI else Pcap.ZIGBEE).apply { open(w.file!!) }
        }
        synchronized(lock) { progress = emptyMap(); usb = emptyMap(); ended = null; found.clear(); recent.clear(); rain.clear(); kinds.clear(); job = w }
        try { w.id = ask(op, args, 4000).optInt("job") } catch (e: Cant) { synchronized(lock) { job = null }; w.pcap?.close(); w.file?.delete(); throw e }
        dirty = true
    }

    /** Closes the file and keeps the run. */
    private fun finish(result: String) {
        val w: Work; val line: String; var state = "ok"; val data: Map<String, Any?>
        synchronized(lock) {
            w = job ?: return
            job = null
            runCatching { w.pcap?.close() }
            val n = w.pcap?.count ?: 0
            if (w.pcap != null && n == 0L) { w.file?.delete(); w.file = null }
            val verdict = usb["verdict"]
            line = when {
                w.op == "usb.test" -> "A test ${POSE[w.args["as"]]} was " + when (verdict) { "allowed" -> { state = "wait"; "let in" }; "blocked" -> "kept out"; else -> { state = "none"; "not looked at" } }
                w.op.endsWith("survey") -> "${found.size} network${if (found.size == 1) "" else "s"} found"
                else -> "$n frame${if (n == 1L) "" else "s"} from ${w.name.ifEmpty { "one network" }}"
            }
            if (result == "failed") state = "stop"
            data = mapOf("op" to w.op, "name" to w.name, "result" to result, "why" to w.problem, "ms" to System.currentTimeMillis() - w.at, "found" to found.values.toList(), "usb" to usb, "file" to w.file?.name, "frames" to n, "args" to w.args)
            ended = mapOf("op" to w.op, "result" to result, "why" to w.problem, "line" to line, "file" to w.file?.name, "state" to state)
        }
        store?.let { s -> runCatching { Tools.save(s, "aux", Outcome(state, line, data)) } }
        dirty = true
    }

    // ---- what the board says ----
    private fun event(e: JSONObject) {
        fun s(k: String) = Claims.clean(e.optString(k))
        when (val ev = e.optString("ev")) {
            "hello" -> { said(true, "hello"); finish("failed"); synchronized(lock) { greeted(e) } }
            "status" -> { synchronized(lock) {
                val l = e.optJSONObject("lab"); val r = e.optJSONObject("radio"); val k = e.optJSONObject("link")
                status = mapOf(
                    "lab" to mapOf("open" to (l?.optBoolean("open") == true), "left" to l?.optInt("left_s")), "radio" to radio(r),
                    "job" to e.optJSONObject("job")?.let { j -> mapOf("op" to Claims.clean(j.optString("op")), "phase" to Claims.clean(j.optString("phase")), "ms" to j.optLong("ran_ms")) },
                    "lost" to k?.optLong("lost"), "baud" to k?.optInt("baud"), "temp" to if (e.isNull("temp_c")) null else e.optDouble("temp_c").takeIf { it.isFinite() }, "heap" to e.optInt("heap_kb"),
                )
                if (update != null && r?.optString("state") == "ready") update = null
            }
                // The message that ends a job can get lost. The board being idle says the same.
                if (e.isNull("job")) job?.let { if (it.id != 0 && System.currentTimeMillis() - it.at > 5000) finish("done") }
            }
            "job" -> { said(true, "job ${s("result")}"); finish(s("result") ?: "done") }
            "progress" -> synchronized(lock) {
                val f = e.optJSONObject("frames")
                progress = mapOf("channel" to e.optInt("channel"), "step" to e.optInt("step"), "steps" to e.optInt("steps"), "heard" to listOf("mgmt", "data", "ctrl", "other").sumOf { f?.optLong(it) ?: 0 }, "kept" to e.optLong("kept"), "bytes" to e.optLong("bytes"), "missed" to e.optLong("lost_radio"), "fps" to e.optInt("fps"), "rssi" to e.optInt("rssi"))
            }
            "wifi.ap", "zigbee.pan" -> synchronized(lock) {
                val key = s(if (ev == "wifi.ap") "bssid" else "pan") ?: return
                if (!KEY.matches(key)) return
                if (key !in found) { if (found.size >= 300) return; said(true, "$ev $key") }
                found[key] = mapOf("key" to key, "wifi" to (ev == "wifi.ap"), "name" to s("ssid"), "hidden" to e.optBoolean("hidden"), "channel" to e.optInt("channel"), "level" to e.optInt("rssi"), "security" to s("security"), "frames" to e.optLong("frames"))
            }
            "usb" -> { said(true, "usb ${s("phase")}"); synchronized(lock) { usb = mapOf("as" to s("as"), "vid" to s("vid"), "pid" to s("pid"), "phase" to s("phase"), "verdict" to (if (e.has("verdict")) s("verdict") else usb["verdict"]), "reads" to e.optInt("reads")) } }
            "radio.update" -> synchronized(lock) { if (s("phase") == "failed") { update = null; updateFailed = true } else update = e.optInt("percent").coerceIn(0, 100) }
        }
        dirty = true
    }

    private fun radio(r: JSONObject?) = mapOf("state" to Claims.clean(r?.optString("state")), "fw" to Claims.clean(r?.optString("fw")))
    private fun greeted(e: JSONObject) {
        val o = e.optJSONArray("ops")
        hello = mapOf("board" to Claims.clean(e.optString("board")), "fw" to Claims.clean(e.optString("fw")), "simulated" to e.optBoolean("simulated"), "ops" to List(minOf(o?.length() ?: 0, 32)) { Claims.clean(o!!.optString(it)) })
        status = mapOf("radio" to radio(e.optJSONObject("radio")))
    }

    private fun packet(h: Heard) {
        var stop: String? = null
        synchronized(lock) {
            val w = job ?: return
            if (w.pcap == null || h.wifi != w.op.startsWith("wifi")) return
            val now = System.currentTimeMillis() * 1000
            if (w.base == 0L) w.base = now - h.us
            kinds[h.kind] = (kinds[h.kind] ?: 0) + 1
            rain += listOf(h.kind.code.toLong(), h.whole.toLong(), h.us / 1000); while (rain.size > 160) rain.removeFirst()
            recent += mapOf("kind" to h.kind.toString(), "size" to h.whole, "hex" to h.data.take(16).joinToString(" ") { "%02x".format(it) }, "rssi" to h.rssi, "cut" to h.cut); while (recent.size > 8) recent.removeFirst()
            if (w.problem == null) {
                val ok = try { w.pcap!!.packet(h.data, h.data.size, w.base + h.us, h.whole) } catch (_: IOException) { w.problem = "The phone couldn’t write the file. Its storage may be full."; false }
                if (!ok) { stop = w.problem ?: "The file reached its limit of 64 MB, so the capture ended."; w.problem = stop }
            }
            dirty = true
        }
        // Not from here: this is the thread that hears the answer.
        if (stop != null) thread(name = "board stop") { runCatching { talk?.ask("job.stop", ms = 4000) } }
    }

    private fun said(board: Boolean, what: String) = synchronized(talked) { talked += listOf(if (board) "b" else "p", what.take(40)); while (talked.size > 7) talked.removeFirst(); dirty = true }

    private fun state(a: MainActivity): Map<String, Any?> = synchronized(lock) {
        val w = job
        mapOf(
            "at" to at, "lab" to a.lab, "hello" to hello, "status" to status, "progress" to progress, "usb" to usb, "update" to update, "updateFailed" to updateFailed,
            "found" to found.values.sortedByDescending { it["level"] as Int }, "recent" to recent.reversed(), "rain" to rain.toList(), "kinds" to listOf('n', 'a', 'd').map { kinds[it] ?: 0 },
            "talked" to synchronized(talked) { talked.reversed() }, "ended" to ended, "gaps" to talk?.lost,
            "job" to w?.let { mapOf("op" to it.op, "name" to it.name, "at" to it.at, "as" to it.args["as"], "frames" to it.pcap?.count, "size" to it.pcap?.size) },
        )
    }

    // ---- captures on the phone ----
    private fun folder(c: Context) = File(c.filesDir, "captures").apply { mkdirs() }
    private fun file(c: Context, name: String): File = files(c).firstOrNull { it["name"] == name }?.let { File(folder(c), name) } ?: throw Cant("That capture is gone")

    private fun files(c: Context): List<Map<String, Any?>> {
        val old = System.currentTimeMillis() - 90 * 86_400_000L
        val busy = job?.file?.name
        return folder(c).listFiles().orEmpty().filter { if (it.lastModified() < old) { it.delete(); false } else it.name != busy }
            .sortedByDescending { it.lastModified() }.take(200).map { mapOf("name" to it.name, "size" to it.length(), "at" to it.lastModified()) }
    }

    /** Copies a capture to Downloads, where other apps can open it. */
    private fun save(c: Context, name: String): Uri {
        val f = file(c, name)
        val v = ContentValues().apply { put(MediaStore.Downloads.DISPLAY_NAME, name); put(MediaStore.Downloads.MIME_TYPE, TYPE); put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS) }
        val to = c.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, v) ?: throw Cant("Android didn’t allow the file")
        try { c.contentResolver.openOutputStream(to)!!.use { o -> f.inputStream().use { it.copyTo(o) } } } catch (_: IOException) { c.contentResolver.delete(to, null, null); throw Cant("The file didn’t fit in Downloads") }
        return to
    }

    private fun share(a: MainActivity, name: String) {
        val i = Intent(Intent.ACTION_SEND).setType(TYPE).putExtra(Intent.EXTRA_STREAM, save(a, name)).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        a.runOnUiThread { a.startActivity(Intent.createChooser(i, name)) }
    }

    private const val TYPE = "application/vnd.tcpdump.pcap"
    private val OPS = setOf("wifi.survey", "wifi.capture", "zigbee.survey", "zigbee.capture", "usb.test")
    private val ARGS = setOf("bssid", "channel", "pan", "as", "vid", "pid", "product")
    private val KEY = Regex("([0-9a-f]{2}:){5}[0-9a-f]{2}|0x[0-9a-f]{4}")
    private val POSE = mapOf("keyboard" to "keyboard", "storage" to "drive", "serial" to "serial port")
    private val WHY = mapOf(
        "lab_closed" to "The board locked itself. Start again.", "busy" to "The board does one job at a time. Stop this one first.", "no_job" to "The board isn’t doing anything",
        "radio_offline" to "The board’s radio chip doesn’t answer. Unplug the board and try again.", "radio_outdated" to "The radio needs its update first", "not_ready" to "The computer hasn’t accepted the keyboard yet",
    )
}
