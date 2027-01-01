package app.backchatter

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.CancellationSignal
import android.os.Looper
import android.os.SystemClock
import android.view.WindowManager
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.math.exp

/** Something worth the owner's attention. [key] stays the same when it's found again. */
class Finding(val key: String, val state: String, val title: String, val detail: String, val advice: String)

/** What a run ended with: ok, wait, stop, leak or none, one line for the tile, and everything the page draws. */
class Outcome(val state: String, val line: String, val data: Map<String, Any?>, val findings: List<Finding> = emptyList())

/** A reason the owner can act on, such as Wi-Fi being off. */
class Cant(why: String) : Exception(why)

/** When something may start again, and how to calm a jumpy number. */
object Pace {
    /** The next moment for a start, when Android allows [most] of them in [within] ms and they should lie [gap] ms apart. */
    fun next(starts: List<Long>, now: Long, most: Int, within: Long, gap: Long): Long {
        val l = starts.filter { now - it in 0 until within }
        if (l.isEmpty()) return now
        return maxOf(now, l.last() + gap, if (l.size < most) now else l[l.size - most] + within)
    }

    /** Follows a signal strength without its flicker. A change counts in full after a few seconds. */
    fun smooth(was: Double, new: Int, ms: Long) = was + (new - was) * (1 - exp(-ms.coerceAtLeast(0) / 1500.0))

    /** At most [most] of the points, evenly spread, always with the last one. */
    fun <T> thin(l: List<T>, most: Int): List<T> = if (l.size <= most) l else List(most) { l[(it + 1) * l.size / most - 1] }
}

/**
 * What a running tool can do: tell the screen what it has, and notice that it should end. A scan goes on until the owner
 * stops it, for 30 minutes at most, and ends by itself when Backchatter has been in the background or the screen off for 3 minutes.
 */
class Job(val tool: String, val args: Map<*, *>, val by: Context? = null) {
    @Volatile var stopped = false
    /** Why it ended, when the owner didn't end it. */
    @Volatile var why: String? = null
    /** Backchatter isn't on the screen, so Android gives most tools nothing. */
    @Volatile var away = false; private set
    val from = System.currentTimeMillis()
    private val start = SystemClock.elapsedRealtime()
    /** Sweeps give each tool a few seconds. */
    private val length = (args["for"] as? Number)?.toLong()?.coerceIn(1, MOST)
    private var looked = 0L
    private var left = 0L
    private var gap = 0L
    val secs get() = (SystemClock.elapsedRealtime() - start) / 1000
    /** Seconds it heard nothing because Backchatter was in the background. */
    val paused get() = synchronized(this) { (gap + if (away) SystemClock.elapsedRealtime() - left else 0) / 1000 }
    val findings = LinkedHashMap<String, Finding>()

    fun end(because: String) { if (!stopped) { why = because; stopped = true } }

    /** False once it should end. */
    val on: Boolean get() {
        if (!stopped && secs >= (length ?: MOST)) { if (length != null) stopped = true else end("It ended by itself after 30 minutes") }
        if (!stopped) look()
        return !stopped
    }

    @Synchronized private fun look() {
        val t = SystemClock.elapsedRealtime()
        if (t - looked < 500) return
        looked = t
        val gone = (by as? LifecycleOwner)?.lifecycle?.currentState?.isAtLeast(Lifecycle.State.STARTED) == false
        if (gone != away) { if (gone) left = t else gap += t - left; away = gone; say(mapOf("away" to gone, "paused" to paused)) }
        if (gone && t - left > 180_000) end("It ended by itself after 3 minutes in the background")
    }

    /** Waits, and returns false once it should end. */
    fun rest(ms: Long): Boolean { val end = System.nanoTime() + ms * 1_000_000; while (on && System.nanoTime() < end) Thread.sleep(minOf(50, ms)); return !stopped }

    private val pending = HashMap<String, Any?>()
    private var sent = 0L
    private var due = false
    @Volatile private var over = false

    /** Goes to the screen at most 4 times a second. Of each part only the newest counts. */
    fun say(more: Map<String, Any?>) {
        synchronized(pending) {
            pending += more
            if (due) return
            due = true
            TICK.schedule(::send, (sent + 250 - SystemClock.elapsedRealtime()).coerceAtLeast(0), TimeUnit.MILLISECONDS)
        }
    }

    private fun send() {
        val m = synchronized(pending) { due = false; sent = SystemClock.elapsedRealtime(); HashMap(pending).also { pending.clear() } }
        if (!over) { Live.tell("run", m + ("tool" to tool)); Scans.saw(tool, m) }
    }

    fun done() { over = true; Scans.ended(tool) }

    /** Keeps a finding at once, so that it's there even if the scan never ends properly. */
    fun find(store: Store, f: Finding) { if (findings.put(f.key, f) == null) { store.transact { Tools.find(store, tool, f, System.currentTimeMillis()) }; Live.tell("runs") } }

    private companion object { const val MOST = 1800L; val TICK = Executors.newSingleThreadScheduledExecutor { Thread(it, "tick").apply { isDaemon = true } } }
}

/** Where the phone is while a scan runs. Null without the permission, or with Location off. */
class Spot(c: Context) : AutoCloseable {
    private val lm = c.getSystemService(LocationManager::class.java)
    @Volatile var at: Location? = Tools.where(c, fresh = false)?.takeIf { System.currentTimeMillis() - it.time < 120_000 }; private set
    private val l = LocationListener { at = it }
    init { runCatching { listOf("fused", LocationManager.NETWORK_PROVIDER, LocationManager.GPS_PROVIDER).firstOrNull { lm.hasProvider(it) && lm.isProviderEnabled(it) }?.let { @SuppressLint("MissingPermission") lm.requestLocationUpdates(it, 10_000, 0f, l, Looper.getMainLooper()) } } }
    override fun close() { runCatching { lm.removeUpdates(l) } }
}

object Tools {
    private val jobs = ConcurrentHashMap<String, Job>()

    private val NEEDS = mapOf(
        "wifi" to listOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION) + if (Build.VERSION.SDK_INT >= 33) listOf("android.permission.NEARBY_WIFI_DEVICES") else emptyList(),
        "ble" to listOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT, Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION),
        "cell" to listOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION, Manifest.permission.READ_PHONE_STATE),
        "sat" to listOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION),
        "calls" to listOf(Manifest.permission.CALL_PHONE, Manifest.permission.READ_PHONE_STATE),
    )

    fun missing(c: Context, tool: String) = NEEDS[tool].orEmpty().filter { c.checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }

    /** Tools that go on until they are stopped. The others look once. */
    private val SCANS = setOf("wifi", "ble", "cell", "sat", "home")

    /** "wifi" ends it for the owner. "wifi left" ends it because its page was closed long ago. */
    fun stop(what: String) { jobs[what.substringBefore(' ')]?.run { if (what.endsWith(" left")) end("It ended by itself 3 minutes after you left its page") else stopped = true } }

    /** A scan keeps the screen on, because Android silences every scan once it's off. */
    private fun awake(c: Context) = (c as? Activity)?.let { a -> a.runOnUiThread { val on = jobs.values.any { it.by === a && it.tool in SCANS }; a.window.run { if (on) addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) else clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) } } }

    fun run(c: Context, store: Store, tool: String, args: Map<*, *>): Map<String, Any?> {
        val job = Job(tool, args, c)
        // One that was started from a window that's gone can't be stopped by anyone else.
        jobs[tool]?.takeIf { it.by !== c }?.let { it.stopped = true; for (i in 1..40) if (jobs[tool] === it) Thread.sleep(100) }
        if (jobs.putIfAbsent(tool, job) != null) throw Cant("It’s already running")
        awake(c)
        // A scan can be watched live on the server, so wake the live copy even when no capture is running.
        if (Scans.group(tool) != null) Sender.liveScan(c)
        try {
            val out = when (tool) {
                "wifi" -> Radio.wifi(c, store, job)
                "ble" -> Radio.ble(c, store, job)
                "cell" -> Radio.cell(c, store, job)
                "sat" -> Radio.sky(c, store, job)
                "home" -> Lan.scan(c, store, job)
                "link" -> Links.check(job)
                "posture" -> posture(c, store, job)
                "integrity" -> Proof.run(c, job)
                "calls" -> Calls.run(c, job)
                "inspect" -> Inspect.run(c, store, job)
                "accept" -> Accept.scan(c, store, job)
                else -> throw Cant("Unknown tool")
            }
            return save(store, tool, if (tool in SCANS) Outcome(out.state, out.line, out.data + mapOf("secs" to job.secs, "why" to job.why, "paused" to job.paused), out.findings) else out)
        } catch (e: SecurityException) { throw Cant("Android didn’t allow it. Check Backchatter’s permissions.") } finally { job.done(); jobs.remove(tool, job); awake(c) }
    }

    fun save(store: Store, tool: String, o: Outcome, now: Long = System.currentTimeMillis()): Map<String, Any?> {
        val data = json(o.data).toString()
        var id = 0L
        store.transact {
            id = store.put("run", "tool" to tool, "at" to now, "state" to o.state, "result" to o.line, "data" to data)
            o.findings.forEach { find(store, tool, it, now) }
        }
        Live.tell("runs")
        return mapOf("id" to id, "tool" to tool, "at" to now, "state" to o.state, "result" to o.line, "data" to data)
    }

    /** Found again keeps its first time. One marked as fixed opens again. One that was accepted stays quiet. */
    fun find(store: Store, tool: String, f: Finding, now: Long) {
        val was = store.one("SELECT first, settled FROM finding WHERE key = ?", f.key)
        store.put(
            "finding", "key" to f.key, "tool" to tool, "first" to (was?.get("first") ?: now), "last" to now, "state" to f.state,
            "title" to f.title, "detail" to f.detail, "advice" to f.advice, "settled" to was?.get("settled")?.takeIf { it == "ok" },
        )
    }

    fun json(v: Any?): Any = when (v) {
        null -> JSONObject.NULL
        is Map<*, *> -> JSONObject().apply { v.forEach { (k, x) -> put(k.toString(), json(x)) } }
        is Iterable<*> -> JSONArray().apply { v.forEach { put(json(it)) } }
        is Float -> if (v.isFinite()) v.toDouble() else JSONObject.NULL
        is Double -> if (v.isFinite()) v else JSONObject.NULL
        is Number, is Boolean, is String -> v
        else -> v.toString()
    }

    private fun posture(c: Context, store: Store, job: Job): Outcome {
        job.say(mapOf("now" to "Reading the list of apps"))
        Apps(c, store).refresh()
        val l = Checkup(c, store) { job.say(mapOf("now" to "Reading the settings", "checks" to it)) }.run()
        val bad = l.filter { it["state"] == "stop" || it["state"] == "wait" }
        val stop = bad.any { it["state"] == "stop" }
        return Outcome(
            if (stop) "stop" else if (bad.isNotEmpty()) "wait" else "ok", if (bad.isEmpty()) "Nothing to fix" else "${bad.size} of ${l.size} to fix", mapOf("checks" to l),
            bad.filter { it["state"] == "stop" }.map { Finding("posture:${it["id"]}", "stop", "${it["name"]}", "${it["found"]}", "Open the phone checkup and change it in Android’s settings.") },
        )
    }

    /** Where the phone is, if the owner allowed it. A few seconds at most. */
    @SuppressLint("MissingPermission")
    fun where(c: Context, fresh: Boolean = true): Location? {
        if (c.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) return null
        val lm = c.getSystemService(LocationManager::class.java)
        val last = lm.getProviders(true).mapNotNull { runCatching { lm.getLastKnownLocation(it) }.getOrNull() }.maxByOrNull { it.time }
        if (!fresh || last != null && System.currentTimeMillis() - last.time < 120_000) return last
        val from = listOf("fused", LocationManager.NETWORK_PROVIDER, LocationManager.GPS_PROVIDER).firstOrNull { lm.hasProvider(it) && lm.isProviderEnabled(it) } ?: return last
        var got: Location? = null
        val done = CountDownLatch(1)
        val stop = CancellationSignal()
        lm.getCurrentLocation(from, stop, { it.run() }) { got = it; done.countDown() }
        if (!done.await(8, TimeUnit.SECONDS)) stop.cancel()
        return got ?: last
    }

    /** Remembers a network, device or tower, and where it was. Returns true the first time. */
    fun saw(store: Store, kind: String, key: String, now: Long, at: Location?, level: Int?, data: Map<String, Any?>): Boolean {
        val was = store.one("SELECT first, n FROM seen WHERE kind = ? AND key = ?", kind, key)
        store.put("seen", "kind" to kind, "key" to key, "first" to (was?.get("first") ?: now), "last" to now, "n" to ((was?.get("n") as Long? ?: 0) + 1), "lat" to at?.latitude, "lon" to at?.longitude, "data" to json(data).toString())
        place(store, kind, key, now, at, level)
        return was == null
    }

    /** Adds where it is now. A phone that stays put adds a place every 10 minutes, so months of watching stay small. */
    fun place(store: Store, kind: String, key: String, now: Long, at: Location?, level: Int?) {
        if (at == null) return
        val last = store.one("SELECT at, lat, lon FROM place WHERE kind = ? AND key = ? ORDER BY at DESC LIMIT 1", kind, key)
        val moved = last == null || now - (last["at"] as Long) > 600_000 || FloatArray(1).also { Location.distanceBetween(last["lat"] as Double, last["lon"] as Double, at.latitude, at.longitude, it) }[0] > 100
        if (moved) store.put("place", "kind" to kind, "key" to key, "at" to now, "lat" to at.latitude, "lon" to at.longitude, "level" to level)
    }
}

/**
 * For records that no table keeps. Everything in the tables run, finding, tag, flow, http, capture, place, app and change
 * goes to the owner's server by itself. Nothing is kept here while no server is paired or that kind is switched off.
 */
object Outbox {
    private val COVERED = setOf("tool.run", "finding", "nfc.tag", "flow", "http", "session", "app", "app.change")
    fun add(store: Store, kind: String, at: Long, body: Map<String, Any?>) {
        val group = Queue.group(kind)?.takeIf { kind !in COVERED } ?: return
        store.run("INSERT INTO outbox(id, kind, at, json, state) SELECT ?, ?, ?, ?, abs(random() / 2) WHERE EXISTS(SELECT 1 FROM sqlite_master WHERE type = 'trigger' AND name LIKE ?)", "own:$kind:${java.util.UUID.randomUUID()}", group, at, Tools.json(body).toString(), "link_${group}_%")
    }
}
