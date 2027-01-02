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
    /** none, wrong, ask, opening, silent, blank, loop, version, ready */
    @Volatile private var at = "none"
    private var talk: Talk? = null
    /** The open port while the app only listens, because the board doesn't answer or runs something else. */
    private var ear: Talk? = null
    private val serial = Serial()
    private var device = ""
    private var store: Store? = null
    /** Where captures are kept. */
    private var home: File? = null
    private val lock = Any()
    @Volatile private var dirty = false

    // What the board last said. Every list has an end, because a broken board could talk forever.
    private var hello = emptyMap<String, Any?>()
    private var status = emptyMap<String, Any?>()
    private var progress = emptyMap<String, Any?>()
    private var usb = emptyMap<String, Any?>()
    private var upgrade: Upgrade? = null
    /** The firmware file a chip that starts over and over most likely needs. */
    private var needs: String? = null
    private val finds = Finds()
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
        /** Frames that arrived on the phone. */
        var frames = 0L
        /** Raw samples go here, one snapshot after the other. */
        var out: java.io.OutputStream? = null
        /** Says when each snapshot was taken. */
        var times: java.io.Writer? = null
        var size = 0L
        /** Started with the board's own knob. */
        var knob = false
    }
    /** The board's number of the last job that ended, so a late message doesn't bring it back. */
    private var last = 0

    fun answer(a: MainActivity, store: Store, call: MethodCall): Any? {
        this.store = store; home = folder(a)
        return when (call.method) {
            "board.look" -> { a.needLab(); Usb.watch(a); look(a); state(a) }
            "board.open" -> { a.needLab(); open(a); state(a) }
            "board.start" -> { a.needLab(); start(a, call.argument("op")!!, call.argument<Map<String, Any?>>("args").orEmpty(), call.argument<String>("name").orEmpty()); state(a) }
            "board.stop" -> { ask("job.stop", ms = 4000); null }
            "board.chip" -> { a.needLab(); ask("display.chip", mapOf("chip" to call.arguments as String)); null }
            "board.card" -> { a.needLab(); file(a, call.arguments as String).readText() }
            // What the NFC data of a card says, in words.
            "board.ndef" -> { a.needLab(); runCatching { NdefCode.sum(Finds.bytes(call.arguments as String)).toList() }.getOrNull() }
            // A text or a link as the bytes of an NFC message.
            "board.make" -> { a.needLab(); NdefCode.run { make(call.argument<String>("kind")!!, call.argument<Map<String, String>>("v")!!).hex() } }
            "board.image" -> { a.needLab(); image(a, call.arguments as String); null }
            "board.type" -> { a.needLab(); ask("usb.type"); null }
            "board.update" -> { a.needLab(); if (upgrade?.runs == true) throw Cant("The update is already running"); synchronized(lock) { upgrade = Upgrade(Talk.now()) }; try { ask("radio.update", ms = 4000) } catch (e: Cant) { synchronized(lock) { upgrade = null }; throw e }; dirty = true; null }
            "board.close" -> { shut(); null }
            "board.log" -> { a.needLab(); mapOf("rows" to serial.after((call.arguments as Number).toLong()), "ear" to ear?.baud, "at" to at) }
            "board.listen" -> { a.needLab(); listen(a, call.arguments as Int); state(a) }
            "board.hush" -> { hush(); null }
            "board.restart" -> { a.needLab(); restart(); null }
            "board.say" -> { a.needLab(); say(call.arguments as String); null }
            "board.log.text" -> { a.needLab(); serial.text() }
            "board.log.save" -> { a.needLab(); val name = "Board serial${SimpleDateFormat(" yyyy-MM-dd HH.mm.ss", Locale.US).format(Date())}.txt"; down(a, name) { it.write(serial.text().toByteArray()) }; name }
            "board.log.clear" -> { a.needLab(); serial.clear(); null }
            "board.wifi.look" -> { a.needLab(); val f = file(a, call.arguments as String); WifiOpen.look(f, confirmed(f.name)) }
            "board.wifi.open" -> { a.needLab(); val f = file(a, call.argument<String>("name")!!); WifiOpen.open(f, confirmed(f.name), call.argument<String>("key").orEmpty(), call.argument<String>("ssid"), call.argument<Boolean>("keep") == true) }
            "board.files" -> { a.needLab(); files(a) }
            "board.air" -> { a.needLab(); Recording(file(a, call.argument<String>("name")!!)).run { (if (call.argument<Boolean>("about") == true) about() else emptyMap()) + view(call.argument<Int>("from") ?: 0, call.argument<Int>("to") ?: total, call.argument<Double>("low") ?: 0.0, call.argument<Double>("high") ?: 1.0) } }
            "board.sigmf" -> { a.needLab(); val r = Recording(file(a, call.argument<String>("name")!!)); val to = r.file.name.removeSuffix(".cs16") + ".sigmf"; val uri = down(a, to, r::sigmf); if (call.argument<Boolean>("share") == true) share(a, to, uri); null }
            "board.save" -> { a.needLab(); save(a, call.arguments as String); null }
            "board.share" -> { a.needLab(); share(a, call.arguments as String); null }
            "board.delete" -> { a.needLab(); drop(file(a, call.arguments as String)); null }
            else -> error("Unknown question ${call.method}")
        }
    }

    // ---- the cable ----
    private fun look(c: Context) {
        if (talk != null) return
        val l = Usb.manager(c).deviceList.values
        val d = l.firstOrNull(Ch343::fits)
        at = if (d == null) { if (l.isEmpty()) "none" else "wrong" } else if (!Usb.manager(c).hasPermission(d)) "ask" else if (at in setOf("silent", "blank", "loop", "version", "opening")) at else "plugged"
    }

    @Synchronized private fun open(a: MainActivity) {
        if (talk != null && at == "ready") return
        shut(); hush()
        look(a)
        val d = Usb.manager(a).deviceList.values.firstOrNull(Ch343::fits) ?: return
        if (!Usb.allowed(a, d)) { at = "ask"; return }
        at = "opening"; Live.tell("board", state(a))
        val t = try { Talk(Ch343(Usb.manager(a), d), ::event, ::packet, ::gone, ::samples, serial) } catch (e: IOException) { at = "plugged"; throw Cant(e.message ?: "The board’s port didn’t open") }
        synchronized(lock) { clear(); talk = t; device = d.deviceName }
        serial.add("note", "Opened at ${Talk.SLOW} baud, looking for the Backchatter firmware")
        said(false, "hello")
        // A board that hangs gets its reset button pressed.
        val h = t.hello(4) ?: if (t.foreign > 0) null else { serial.add("note", "No answer. Restarting the board"); runCatching { t.restart() }; t.hello() }
        if (h == null) {
            at = if (t.foreign > 0) "version" else if (t.bytes > 0) "blank" else "silent"
            if (at == "blank") {
                serial.add("note", "Reading the chip’s own start-up text at ${Talk.PLAIN} baud")
                val from = serial.last
                runCatching { t.startUp(); Thread.sleep(3000) }
                needs = Serial.loops(serial.after(from).map { it["text"] as String })?.also { at = "loop" }
            }
            synchronized(lock) { if (talk === t) talk = null }
            t.close()
            serial.add("note", "No answer from the Backchatter firmware. Closed")
            return
        }
        synchronized(lock) { greeted(h) }
        at = "ready"
        watch(a, t)
        unlock(a)
    }

    /** Opens the port without asking the board anything, so its own words can be read whatever runs on it. */
    @Synchronized private fun listen(a: MainActivity, baud: Int) {
        if (baud !in SPEEDS) throw Cant("The board doesn’t use that speed")
        if (talk != null && upgrade?.runs == true) throw Cant("The radio update is running. Wait until it ends.")
        shut(); hush(); look(a)
        val d = Usb.manager(a).deviceList.values.firstOrNull(Ch343::fits) ?: return
        if (!Usb.allowed(a, d)) { at = "ask"; return }
        val e = try { Talk(Ch343(Usb.manager(a), d), {}, {}, ::gone, {}, serial, baud) } catch (e: IOException) { throw Cant(e.message ?: "The board’s port didn’t open") }
        synchronized(lock) { ear = e; device = d.deviceName }
        serial.add("note", "Listening at $baud baud")
        thread(name = "board ear", isDaemon = true) { while (ear === e) { if (a.lab == 0L || a.isDestroyed) hush(); Thread.sleep(300) } }
    }
    private fun hush() { val e = synchronized(lock) { ear.also { ear = null } } ?: return; e.close(); serial.add("note", "Stopped listening") }

    private fun restart() {
        val t = ear ?: talk ?: throw Cant("The board isn’t connected")
        if (talk != null && upgrade?.phase == "writing") throw Cant("The radio update is being written. Wait until it ends.")
        serial.add("note", "Restarting the board")
        try { t.restart() } catch (e: IOException) { throw Cant(e.message ?: "The cable is gone") }
    }

    /** A question typed by hand that starts nothing. Jobs go through [start] like those of the screens. */
    private fun say(op: String) {
        if (op !in setOf("hello", "ping", "status")) throw Cant("That doesn’t work from here")
        val e = ear ?: return ask(op).let {}
        if (e.baud != Talk.SLOW) throw Cant("The Backchatter firmware talks at ${Talk.SLOW} baud")
        e.ask(op) ?: throw Cant("The board didn’t answer")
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
            val u = upgrade?.takeIf { it.runs }
            if (u != null) {
                val d = synchronized(lock) { u.next(now) }
                if (d == Upgrade.Do.SLOW) t.slower()
                if (d == Upgrade.Do.RESTART) { serial.add("note", "The board didn’t come back. Restarting it over the cable"); runCatching { t.restart() } }
                if (!u.runs) dirty = true
            }
            if (now - ping > 2500) {
                ping = now
                if (t.ask("ping", ms = 1200) != null) {
                    missed = 0
                    // It may have restarted without the phone hearing it.
                    if (at == "silent") { t.ask("hello")?.let { h -> synchronized(lock) { greeted(h) } }; at = "ready"; dirty = true }
                } else if (++missed >= 3 && talk === t) {
                    // It may have gone back to its first speed. While it restarts for the update, silence is normal.
                    if (u == null) at = "silent"; dirty = true; t.slower()
                    if (missed == 6 && u == null) { serial.add("note", "Still no answer. Restarting the board"); runCatching { t.restart() } }
                }
            }
            if (dirty) { dirty = false; Live.tell("board", state(a)) }
            Thread.sleep(200)
        }
    }

    /** Called when a USB device leaves. */
    fun unplugged(name: String) { if (name == device) thread(name = "board gone") { gone() } }

    private fun gone() { serial.add("note", "The cable came out"); hush(); upgrade = null; val was = talk; if (was != null) { finish("unplugged"); synchronized(lock) { talk = null }; was.close() }; at = "none"; Live.tell("board", mapOf("at" to "none", "ended" to ended)) }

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
        hello = emptyMap(); status = emptyMap(); progress = emptyMap(); usb = emptyMap(); upgrade = null; ended = null
        finds.clear(); recent.clear(); rain.clear(); kinds.clear(); talked.clear(); job = null; last = 0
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
        val frames = op in FRAMES
        if (frames || op.startsWith("sdr.")) talk?.faster()
        if (frames || op == "sdr.capture") {
            w.file = File(folder(a), (w.name.ifEmpty { op.substringBefore('.') }.replace(Regex("[^A-Za-z0-9 _-]"), "-").take(40).trim() + SimpleDateFormat(" yyyy-MM-dd HH.mm.ss", Locale.US).format(Date())).trim() + if (frames) ".pcap" else ".cs16")
            if (frames) w.pcap = Pcap(if (op.startsWith("wifi")) Pcap.WIFI else Pcap.ZIGBEE).apply { open(w.file!!) } else { w.out = w.file!!.outputStream().buffered(65536); w.times = Recording.beside(w.file!!).bufferedWriter() }
        }
        synchronized(lock) { progress = emptyMap(); usb = emptyMap(); ended = null; finds.clear(); recent.clear(); rain.clear(); kinds.clear(); job = w }
        try { w.id = ask(op, args, 4000).optInt("job") } catch (e: Cant) { synchronized(lock) { job = null }; w.pcap?.close(); runCatching { w.out?.close() }; runCatching { w.times?.close() }; w.file?.let(::drop); throw e }
        dirty = true
    }

    /** Closes the file and keeps the run. */
    private fun finish(result: String) {
        val w: Work; val line: String; var state = "ok"; val data: Map<String, Any?>
        synchronized(lock) {
            w = job ?: return
            job = null
            last = w.id
            runCatching { w.pcap?.close() }; runCatching { w.out?.close() }; runCatching { w.times?.close() }
            val n = w.pcap?.count ?: w.frames
            if (w.pcap != null && n == 0L || w.out != null && w.size == 0L) { w.file?.let(::drop); w.file = null }
            if (w.problem == null) w.problem = Finds.ENDS[result]
            if (w.op == "rfid.read" && !w.knob) finds.card()?.let { c -> home?.let { h -> runCatching { w.file = File(h, "Card ${c.optString("uid")}${SimpleDateFormat(" yyyy-MM-dd HH.mm.ss", Locale.US).format(Date())}.json").apply { writeText(c.put("at", System.currentTimeMillis()).toString()) } } } }
            val verdict = usb["verdict"]
            line = when {
                w.op == "usb.test" -> "A test ${POSE[w.args["as"]]} was " + when (verdict) { "allowed" -> { state = "wait"; "let in" }; "blocked" -> "kept out"; else -> { state = "none"; "not looked at" } }
                else -> finds.line(w.op, w.name, n, progress)
            }
            if (result in Finds.ENDS) state = "wait"
            if (result == "failed") state = "stop"
            data = mapOf("op" to w.op, "name" to w.name, "result" to result, "why" to w.problem, "ms" to System.currentTimeMillis() - w.at, "usb" to usb, "file" to w.file?.name?.takeIf { w.pcap != null }, "kept" to w.file?.name, "frames" to n, "args" to w.args.filterKeys { it !in SECRET }) + finds.kept()
            ended = mapOf("op" to w.op, "result" to result, "why" to w.problem, "line" to line, "file" to w.file?.name, "state" to state)
        }
        store?.let { s -> runCatching { Tools.save(s, "aux", Outcome(state, line, data)) } }
        dirty = true
    }

    // ---- what the board says ----
    private fun event(e: JSONObject) {
        fun s(k: String) = Claims.clean(e.optString(k))
        synchronized(lock) { upgrade?.heard(e.optString("ev") == "hello", e.optLong("t"), e.optJSONObject("radio")?.optString("state"), Talk.now()) }
        when (val ev = e.optString("ev")) {
            "hello" -> { said(true, "hello"); finish("failed"); synchronized(lock) { greeted(e) } }
            "status" -> { synchronized(lock) {
                val l = e.optJSONObject("lab"); val r = e.optJSONObject("radio"); val k = e.optJSONObject("link")
                status = mapOf(
                    "lab" to mapOf("open" to (l?.optBoolean("open") == true), "left" to l?.optInt("left_s")), "radio" to radio(r),
                    "job" to e.optJSONObject("job")?.let { j -> mapOf("op" to Claims.clean(j.optString("op")), "phase" to Claims.clean(j.optString("phase")), "ms" to j.optLong("ran_ms")) },
                    "lost" to k?.optLong("lost"), "baud" to k?.optInt("baud"), "temp" to if (e.isNull("temp_c")) null else e.optDouble("temp_c").takeIf { it.isFinite() }, "heap" to e.optInt("heap_kb"), "parts" to parts(e),
                )
                adopt(e.optJSONObject("job"))
            }
                // The message that ends a job can get lost. The board being idle says the same.
                if (e.isNull("job")) job?.let { if (it.id != 0 && System.currentTimeMillis() - it.at > 5000) finish("done") }
            }
            "job" -> { said(true, "job ${s("result")}"); val w = job; if (w == null || w.id == 0 || w.id == e.optInt("id")) finish(s("result") ?: "done"); last = e.optInt("id") }
            "progress" -> synchronized(lock) {
                val f = e.optJSONObject("frames")
                progress = mapOf("channel" to e.optInt("channel"), "step" to e.optInt("step"), "steps" to e.optInt("steps"), "heard" to listOf("mgmt", "data", "ctrl", "other").sumOf { f?.optLong(it) ?: 0 }, "kept" to e.optLong("kept"), "bytes" to e.optLong("bytes"), "missed" to e.optLong("lost_radio"), "fps" to e.optInt("fps"), "rssi" to e.optInt("rssi"), "sent" to e.optLong("sent"), "unsent" to e.optLong("unsent"))
            }
            "usb" -> { said(true, "usb ${s("phase")}"); synchronized(lock) { usb = mapOf("port" to s("port"), "as" to s("as"), "vid" to s("vid"), "pid" to s("pid"), "phase" to s("phase"), "verdict" to (if (e.has("verdict")) s("verdict") else usb["verdict"]), "reads" to e.optInt("reads")) } }
            "radio.update" -> synchronized(lock) { upgrade?.told(s("phase"), e.optInt("percent"), Talk.now()) }
            else -> synchronized(lock) { finds.event(e) }?.let { said(true, it) }
        }
        dirty = true
    }

    /** Takes over a job that was started with the board's own knob, so the screens show it. Nothing of it is kept in a file. */
    private fun adopt(j: JSONObject?) {
        val id = j?.optInt("id") ?: return; val op = Claims.clean(j.optString("op")) ?: return
        if (job != null || id == 0 || id == last || op !in OPS || j.optString("phase") == "stopping") return
        progress = emptyMap(); usb = emptyMap(); ended = null; finds.clear(); recent.clear(); rain.clear(); kinds.clear()
        job = Work(op, "", System.currentTimeMillis() - j.optLong("ran_ms"), emptyMap()).apply { this.id = id; knob = true }
    }

    /** What is plugged into the board's pins. Null when its firmware is too old to say. */
    private fun parts(e: JSONObject) = e.optJSONObject("parts")?.let { p -> listOf("rfid", "display").associateWith { k -> if (p.isNull(k)) null else Claims.clean(p.optString(k)) } }

    private fun radio(r: JSONObject?) = mapOf("state" to Claims.clean(r?.optString("state")), "fw" to r?.takeIf { !it.isNull("fw") }?.optString("fw")?.let { if (it == "unknown") "Too old to say" else Claims.clean(it) })
    private fun greeted(e: JSONObject) {
        val o = e.optJSONArray("ops")
        hello = mapOf("board" to Claims.clean(e.optString("board")), "fw" to Claims.clean(e.optString("fw")), "simulated" to e.optBoolean("simulated"), "ops" to List(minOf(o?.length() ?: 0, 64)) { Claims.clean(o!!.optString(it)) }, "sdr" to sources(e.optJSONArray("sdr")))
        status = mapOf("radio" to radio(e.optJSONObject("radio")), "parts" to parts(e))
    }

    /** What can show the board the air: its own radio today, a separate module one day. */
    private fun sources(l: org.json.JSONArray?) = (0 until minOf(l?.length() ?: 0, 8)).mapNotNull { l!!.optJSONObject(it) }.map { o ->
        val r = o.optJSONArray("rates_hz")
        mapOf("id" to o.optInt("id"), "name" to Claims.clean(o.optString("name")), "from" to o.optLong("min_hz"), "to" to o.optLong("max_hz"), "rates" to List(minOf(r?.length() ?: 0, 16)) { r!!.optLong(it) }.filter { it > 0 }, "most" to o.optInt("max_samples"))
    }.filter { (it["from"] as Long) in 1..(it["to"] as Long) && (it["rates"] as List<*>).isNotEmpty() }

    private fun samples(s: Samples) {
        var stop = false
        synchronized(lock) {
            val w = job ?: return
            if (!w.op.startsWith("sdr.")) return
            val whole = finds.samples(s)
            if (whole != null && w.out != null && w.problem == null) {
                if (w.size + whole.size > BIG) w.problem = "The file reached its limit of 64 MB, so the recording ended."
                else try { w.times!!.run { if (w.size == 0L) write(Recording.head(s.source, System.currentTimeMillis())); write(Recording.line(s)); flush() }; w.out!!.write(whole); w.size += whole.size } catch (_: IOException) { w.problem = "The phone couldn’t write the file. Its storage may be full." }
                stop = w.problem != null
            }
            dirty = true
        }
        if (stop) thread(name = "board stop") { runCatching { talk?.ask("job.stop", ms = 4000) } }
    }

    private fun packet(h: Heard) {
        var stop: String? = null
        synchronized(lock) {
            val w = job ?: return
            if (w.op !in FRAMES || h.wifi != w.op.startsWith("wifi")) return
            w.frames++
            val now = System.currentTimeMillis() * 1000
            if (w.base == 0L) w.base = now - h.us
            if (w.op == "wifi.capture") finds.shakes.heard(h.data, h.whole, now / 1000)
            kinds[h.kind] = (kinds[h.kind] ?: 0) + 1
            rain += listOf(h.kind.code.toLong(), h.whole.toLong(), h.us / 1000); while (rain.size > 160) rain.removeFirst()
            recent += mapOf("kind" to h.kind.toString(), "size" to h.whole, "hex" to h.data.take(16).joinToString(" ") { "%02x".format(it) }, "rssi" to h.rssi, "cut" to h.cut, "sent" to h.sent); while (recent.size > 8) recent.removeFirst()
            if (w.pcap != null && w.problem == null) {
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
            "at" to at, "needs" to needs, "ear" to ear?.baud, "lab" to a.lab, "hello" to hello, "status" to status, "progress" to progress, "usb" to usb, "update" to upgrade?.takeIf { it.runs }?.percent, "updateAt" to upgrade?.phase, "updateFailed" to (upgrade?.phase == "failed"), "updateWhy" to upgrade?.why,
            "recent" to recent.reversed(), "rain" to rain.toList(), "kinds" to listOf('n', 'a', 'd').map { kinds[it] ?: 0 },
            "talked" to synchronized(talked) { talked.reversed() }, "ended" to ended, "gaps" to talk?.lost,
            "job" to w?.let { mapOf("op" to it.op, "name" to it.name, "at" to it.at, "as" to it.args["as"], "port" to it.args["port"], "knob" to it.knob, "frames" to it.frames, "size" to (it.pcap?.size ?: it.size.takeIf { _ -> it.out != null })) },
        ) + finds.state()
    }

    // ---- captures on the phone ----
    fun folder(c: Context) = File(c.filesDir, "captures").apply { mkdirs() }
    private fun file(c: Context, name: String): File = files(c).firstOrNull { it["name"] == name }?.let { File(folder(c), name) } ?: throw Cant("That capture is gone")

    /** The network a capture was made for, from the list of past jobs. The owner confirmed it before the job started. */
    private fun confirmed(name: String): String? = store?.all("SELECT data FROM run WHERE tool = 'aux' AND instr(data, ?) > 0 ORDER BY id DESC LIMIT 20", name).orEmpty().firstNotNullOfOrNull { r ->
        runCatching { JSONObject(r["data"] as String) }.getOrNull()?.takeIf { it.optString("op") == "wifi.capture" && it.optString("file") == name }?.optJSONObject("args")?.optString("bssid")?.takeIf { it.length == 17 }
    }

    private fun files(c: Context): List<Map<String, Any?>> {
        val old = System.currentTimeMillis() - 90 * 86_400_000L
        val busy = job?.file?.name
        return folder(c).listFiles().orEmpty().filter { it.extension != "idx" || !File(it.path.removeSuffix(".idx")).exists() && !it.delete() }.filter { if (it.lastModified() < old) { drop(it); false } else it.name != busy && it.extension != "idx" }
            .sortedByDescending { it.lastModified() }.take(200).map { mapOf("name" to it.name, "size" to it.length(), "at" to it.lastModified()) }
    }

    /** Copies a capture to Downloads, where other apps can open it. */
    private fun save(c: Context, name: String): Uri { val f = file(c, name); return down(c, name) { o -> f.inputStream().use { it.copyTo(o) } } }

    private fun down(c: Context, name: String, write: (java.io.OutputStream) -> Unit): Uri {
        val v = ContentValues().apply { put(MediaStore.Downloads.DISPLAY_NAME, name); put(MediaStore.Downloads.MIME_TYPE, type(name)); put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS) }
        val to = c.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, v) ?: throw Cant("Android didn’t allow the file")
        try { c.contentResolver.openOutputStream(to)!!.use(write) } catch (_: IOException) { c.contentResolver.delete(to, null, null); throw Cant("The file didn’t fit in Downloads") }
        return to
    }

    /** A card's plain image in Downloads, for other tools. */
    private fun image(c: Context, name: String) {
        val card = JSONObject(file(c, name).readText()); val b = Finds.image(card) ?: throw Cant("Not every block and key of this card is known, so an image would be wrong")
        down(c, name.removeSuffix(".json") + if (card.optInt("block_bytes") == 16) ".mfd" else ".bin") { it.write(b) }
    }

    private fun drop(f: File) { f.delete(); Recording.beside(f).delete() }

    private fun share(a: MainActivity, name: String, uri: Uri = save(a, name)) {
        val i = Intent(Intent.ACTION_SEND).setType(type(name)).putExtra(Intent.EXTRA_STREAM, uri).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        a.runOnUiThread { a.startActivity(Intent.createChooser(i, name)) }
    }

    private fun type(name: String) = when (name.substringAfterLast('.')) { "pcap" -> "application/vnd.tcpdump.pcap"; "json" -> "application/json"; "txt" -> "text/plain"; else -> "application/octet-stream" }
    private val SPEEDS = setOf(Talk.SLOW, Talk.PLAIN)
    private const val BIG = 64L shl 20
    private val OPS = setOf(
        "wifi.survey", "wifi.capture", "wifi.devices", "wifi.monitor", "wifi.send", "ble.scan", "ble.read", "ble.advertise", "rfid.scan", "rfid.read", "rfid.write", "sdr.spectrum", "sdr.capture",
        "zigbee.survey", "zigbee.capture", "usb.test",
    )
    /** The jobs that send radio frames to the phone, which go into a file. */
    private val FRAMES = setOf("wifi.capture", "wifi.monitor", "wifi.send", "zigbee.capture")
    private val ARGS = setOf(
        "bssid", "channel", "pan", "as", "port", "vid", "pid", "product", "channels", "dwell_ms", "kinds", "address", "kind", "count", "every_ms", "ssid", "target", "frame", "active", "addr_type",
        "name", "services", "data", "company", "raw", "uid", "keys", "blocks", "key", "key_type", "trailers", "center_hz", "source", "rate_hz", "bins", "average", "gain", "samples",
    )
    /** What opens a card or is on it stays out of the list of past runs, which can go to the server. */
    private val SECRET = setOf("keys", "key", "blocks")
    private val POSE = mapOf("keyboard" to "keyboard", "storage" to "drive", "serial" to "serial port")
    private val WHY = mapOf(
        "lab_closed" to "The board locked itself. Start again.", "busy" to "The board does one job at a time. Stop this one first.", "no_job" to "The board isn’t doing anything",
        "radio_offline" to "The board’s radio chip doesn’t answer. Unplug the board and try again.", "radio_outdated" to "The radio needs its update first", "not_ready" to "The computer hasn’t accepted the keyboard yet",
    )
}
