package app.backchatter

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.net.VpnService
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import java.util.concurrent.Executors

/** Shows the Flutter screens and answers their questions. All recording happens in [CaptureService]. */
class MainActivity : FlutterActivity() {
    private val worker = Executors.newFixedThreadPool(3)
    private val store by lazy { Store.of(this) }
    private val apps by lazy { Apps(applicationContext, store) }
    private var asked: MethodChannel.Result? = null

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        val m = engine.dartExecutor.binaryMessenger
        EventChannel(m, "backchatter/live").setStreamHandler(Live)
        MethodChannel(m, "backchatter/api").setMethodCallHandler { call, result ->
            when (call.method) {
                "allowVpn" -> allowVpn(result)
                "minute" -> result.success(Live.minute())
                "settings" -> result.success(settings(call.arguments as String))
                "launch" -> result.success(packageManager.getLaunchIntentForPackage(call.arguments as String)?.let { startActivity(it); true } ?: false)
                "service" -> { CaptureService.send(this, "app.backchatter." + call.argument<String>("do"), call.argument("label")); result.success(null) }
                else -> worker.execute {
                    val answer = runCatching { answer(call) }
                    runOnUiThread {
                        answer.fold(
                            { if (it === NOTHING) result.notImplemented() else result.success(it) },
                            { result.error("failed", it.message, null) },
                        )
                    }
                }
            }
        }
    }

    override fun onDestroy() { worker.shutdown(); super.onDestroy() }

    private fun allowVpn(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT >= 33) requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 2)
        val ask = VpnService.prepare(this) ?: return result.success(true)
        asked?.success(false)
        asked = result
        @Suppress("DEPRECATION") startActivityForResult(ask, 1)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(request: Int, code: Int, data: Intent?) {
        @Suppress("DEPRECATION") super.onActivityResult(request, code, data)
        if (request == 1) { asked?.success(code == Activity.RESULT_OK); asked = null }
    }

    @SuppressLint("BatteryLife")
    private fun settings(which: String): Boolean {
        val self = Uri.fromParts("package", packageName, null)
        val i = when {
            which == "usage" -> Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS, self)
            which == "battery" -> Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, self)
            which.startsWith("app:") -> Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", which.drop(4), null))
            else -> Intent(which)
        }
        return runCatching { startActivity(i) }.isSuccess
    }

    private fun answer(call: MethodCall): Any? {
        val now = System.currentTimeMillis()
        val day = now - 86_400_000
        return when (call.method) {
            "status" -> mapOf(
                "on" to CaptureService.on, "vpn" to (VpnService.prepare(this) == null), "usage" to Use.allowed(this),
                "battery" to getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(packageName),
                "running" to store.running(),
            )
            "apps" -> {
                apps.refresh()
                val last = Use.last(this)
                val n = store.all("SELECT pkg, COUNT(*) AS n, SUM(up) AS up, SUM(down) AS down, GROUP_CONCAT(DISTINCT host) AS hosts FROM flow WHERE at > ? GROUP BY pkg", day).associateBy { it["pkg"] }
                val hours = HashMap<Any?, LongArray>()
                store.all("SELECT pkg, (at - ?) / 3600000 AS h, COUNT(*) AS n FROM flow WHERE at > ? GROUP BY pkg, h", day, day).forEach {
                    hours.getOrPut(it["pkg"]) { LongArray(24) }[(it["h"] as Long).toInt().coerceIn(0, 23)] = it["n"] as Long
                }
                val changed = store.all("SELECT pkg, kind, MAX(at) AS at FROM change WHERE kind IN ('signer','installer') GROUP BY pkg").associateBy { it["pkg"] }
                store.all("SELECT * FROM app").map { a ->
                    val p = a["pkg"]
                    a + mapOf("n" to (n[p]?.get("n") ?: 0L), "up" to (n[p]?.get("up") ?: 0L), "down" to (n[p]?.get("down") ?: 0L), "hosts" to n[p]?.get("hosts"), "hours" to hours[p], "used" to last[p], "changed" to changed[p]?.get("kind"))
                } + listOf(Apps.ANDROID, Apps.UNKNOWN).mapNotNull { p -> n[p]?.let { it + mapOf("label" to if (p == "") "Unknown app" else "Android itself", "system" to 1L, "hours" to hours[p], "removed" to 0L) } }
            }
            "icon" -> apps.icon(call.arguments as String)
            "app" -> (call.arguments as String).let { p ->
                mapOf(
                    "servers" to store.all("SELECT * FROM server WHERE pkg = ? ORDER BY last DESC LIMIT 300", p),
                    "changes" to store.all("SELECT * FROM change WHERE pkg = ? ORDER BY at DESC LIMIT 200", p),
                    "permissions" to apps.permissions(p),
                )
            }
            "flows" -> {
                val w = ArrayList<String>()
                val a = ArrayList<Any?>()
                val add = { sql: String, v: Any? -> w += sql; a += v }
                call.argument<String>("pkg")?.let { add("pkg = ?", it) }
                call.argument<String>("host")?.let { w += "(host = ? OR ip = ?)"; a += it; a += it }
                call.argument<String>("find")?.let { q -> w += "(host LIKE ? OR ip LIKE ? OR pkg IN (SELECT pkg FROM app WHERE label LIKE ?))"; repeat(3) { a += "%$q%" } }
                call.argument<Number>("from")?.let { add("at >= ?", it.toLong()) }
                call.argument<Number>("to")?.let { add("at <= ?", it.toLong()) }
                call.argument<Number>("before")?.let { add("id < ?", it.toLong()) }
                a += (call.argument<Int>("limit") ?: 200)
                store.all("SELECT flow.*, (SELECT label FROM app WHERE app.pkg = flow.pkg) AS label FROM flow ${if (w.isEmpty()) "" else "WHERE " + w.joinToString(" AND ")} ORDER BY id DESC LIMIT ?", *a.toTypedArray())
            }
            "record" -> {
                store.running()?.let { return it }
                val steps = JSONArray(call.argument<String>("steps") ?: "[]")
                store.put(
                    "capture", "id" to now, "name" to call.argument<String>("name"), "start" to now, "ended" to 0,
                    "pkgs" to call.argument<List<String>>("pkgs")?.let { JSONArray(it) }, "minutes" to call.argument<Int>("minutes"),
                    "steps" to steps, "step" to 0, "step_at" to now, "alive" to now, "how" to null,
                )
                store.running()
            }
            "captures" -> store.all("SELECT * FROM capture ORDER BY id DESC").map { it + mapOf("sum" to sum(it)) }
            "capture" -> (call.arguments as Number).toLong().let { id ->
                val c = store.one("SELECT * FROM capture WHERE id = ?", id) ?: return null
                val live = c["ended"] == 0L
                c + mapOf(
                    "now" to now, "sum" to sum(c), "flows" to flows(c, "SELECT at, ended, flow.pkg, host, ip, port, proto, up, down, failed FROM flow", "ORDER BY at LIMIT 20000"),
                    "marks" to store.all("SELECT at, label FROM mark WHERE capture = ? ORDER BY at", id),
                    "gaps" to store.all("SELECT at, until, why FROM gap WHERE capture = ? ORDER BY at", id),
                    "usage" to if (live) Use.between(this, c["start"] as Long, now).map { mapOf("at" to it.first, "pkg" to it.second, "what" to it.third) } else store.all("SELECT at, pkg, what FROM usage WHERE capture = ? ORDER BY at", id),
                )
            }
            "server" -> store.all("SELECT * FROM server WHERE host = ? ORDER BY last DESC", call.arguments)
            "prefs" -> getSharedPreferences("app", MODE_PRIVATE).all.mapValues { it.value.toString() } + ("version" to packageManager.getPackageInfo(packageName, 0).versionName)
            "pref" -> { getSharedPreferences("app", MODE_PRIVATE).edit().putString(call.argument("key"), call.argument("value")).apply(); null }
            "wipe" -> { store.wipe(); null }
            "forget" -> { store.transact { store.forget((call.arguments as Number).toLong()) }; null }
            "checkup" -> { apps.refresh(); Checkup(this, store).run() }
            else -> NOTHING
        }
    }

    private fun flows(c: Map<String, Any?>, select: String, tail: String = ""): List<Map<String, Any?>> {
        val end = (c["ended"] as Long).takeIf { it > 0 } ?: Long.MAX_VALUE
        val only = Store.strings(c["pkgs"] as String?)
        return store.all("$select WHERE at >= ? AND at <= ? ${if (only == null) "" else "AND flow.pkg IN (${only.joinToString(",") { "?" }})"} $tail", c["start"], end, *only.orEmpty().toTypedArray())
    }

    private fun sum(c: Map<String, Any?>) = flows(c, "SELECT COUNT(*) AS n, COUNT(DISTINCT pkg) AS apps, COALESCE(SUM(up + down), 0) AS bytes FROM flow").first()

    private companion object { val NOTHING = Any() }
}
