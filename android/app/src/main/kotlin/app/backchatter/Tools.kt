package app.backchatter

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationManager
import android.os.Build
import android.os.CancellationSignal
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** Something worth the owner's attention. [key] stays the same when it's found again. */
class Finding(val key: String, val state: String, val title: String, val detail: String, val advice: String)

/** What a run ended with: ok, wait, stop, leak or none, one line for the tile, and everything the page draws. */
class Outcome(val state: String, val line: String, val data: Map<String, Any?>, val findings: List<Finding> = emptyList())

/** A reason the owner can act on, such as Wi-Fi being off. */
class Cant(why: String) : Exception(why)

/** What a running tool can do: tell the screen how far it is, and notice that it was stopped. */
class Job(val tool: String, val args: Map<*, *>) {
    @Volatile var stopped = false
    fun say(more: Map<String, Any?>) { Live.tell("run", mapOf("tool" to tool) + more) }
    /** Waits, and returns false once stopped. */
    fun rest(ms: Long): Boolean { val end = System.currentTimeMillis() + ms; while (!stopped && System.currentTimeMillis() < end) Thread.sleep(50); return !stopped }
}

object Tools {
    private val jobs = ConcurrentHashMap<String, Job>()

    private val NEEDS = mapOf(
        "wifi" to listOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION) + if (Build.VERSION.SDK_INT >= 33) listOf("android.permission.NEARBY_WIFI_DEVICES") else emptyList(),
        "ble" to listOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT, Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION),
        "cell" to listOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION, Manifest.permission.READ_PHONE_STATE),
        "sat" to listOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION),
        "sound" to listOf(Manifest.permission.RECORD_AUDIO),
        "calls" to listOf(Manifest.permission.CALL_PHONE, Manifest.permission.READ_PHONE_STATE),
    )

    fun missing(c: Context, tool: String) = NEEDS[tool].orEmpty().filter { c.checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }

    fun stop(tool: String) { jobs[tool]?.stopped = true }

    fun run(c: Context, store: Store, tool: String, args: Map<*, *>): Map<String, Any?> {
        val job = Job(tool, args)
        if (jobs.putIfAbsent(tool, job) != null) throw Cant("It’s already running")
        try {
            val out = when (tool) {
                "wifi" -> Radio.wifi(c, store, job)
                "ble" -> Radio.ble(c, store, job)
                "cell" -> Radio.cell(c, store, job)
                "sat" -> Radio.sky(c, store, job)
                "sound" -> Sensors.sound(c, job)
                "magnet" -> Sensors.magnet(c, job)
                "home" -> Lan.scan(c, store, job)
                "link" -> Links.check(job)
                "posture" -> posture(c, store)
                "integrity" -> Proof.run(c)
                "calls" -> Calls.run(c, job)
                "inspect" -> Inspect.run(c, store, job)
                else -> throw Cant("Unknown tool")
            }
            return save(store, tool, out)
        } catch (e: SecurityException) { throw Cant("Android didn’t allow it. Check Backchatter’s permissions.") } finally { jobs.remove(tool) }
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

    private fun posture(c: Context, store: Store): Outcome {
        Apps(c, store).refresh()
        val l = Checkup(c, store).run()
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
        // A phone that stays put adds a place every 10 minutes, so months of watching stay small.
        val last = if (at == null) null else store.one("SELECT at, lat, lon FROM place WHERE kind = ? AND key = ? ORDER BY at DESC LIMIT 1", kind, key)
        val moved = last == null || now - (last["at"] as Long) > 600_000 || FloatArray(1).also { Location.distanceBetween(last["lat"] as Double, last["lon"] as Double, at!!.latitude, at.longitude, it) }[0] > 100
        if (at != null && moved) store.put("place", "kind" to kind, "key" to key, "at" to now, "lat" to at.latitude, "lon" to at.longitude, "level" to level)
        return was == null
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
