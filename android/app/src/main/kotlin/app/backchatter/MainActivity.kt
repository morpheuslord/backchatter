package app.backchatter

import android.hardware.biometrics.BiometricPrompt as Prompt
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
    private val tools = Executors.newCachedThreadPool()
    private var allowed: MethodChannel.Result? = null
    private var allowing = ""
    private var asked: MethodChannel.Result? = null

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        val m = engine.dartExecutor.binaryMessenger
        EventChannel(m, "backchatter/live").setStreamHandler(Live)
        MethodChannel(m, "backchatter/api").setMethodCallHandler { call, result ->
            if (locked() && call.method !in OPEN) return@setMethodCallHandler result.error("locked", "Backchatter is locked", null)
            when (call.method) {
                "locked" -> result.success(locked())
                "unlock" -> unlock(result)
                "allow" -> {
                    val need = Tools.missing(this, call.arguments as String)
                    if (need.isEmpty()) result.success(true) else { allowed?.success(false); allowed = result; allowing = call.arguments as String; requestPermissions(need.toTypedArray(), 3) }
                }
                // Each of these may take a while and must not hold up the other screens.
                "tool" -> own(result) { Tools.run(this, store, call.argument("tool")!!, call.argument<Map<*, *>>("args").orEmpty()) }
                in Regex("nfc\\..+") -> own(result) { Nfc.answer(this, store, call) }
                in Regex("board\\..+") -> own(result) { Board.answer(this, store, call) }
                in Regex("usb\\..+") -> own(result) { Usb.answer(this, store, call) }
                in Regex("shell\\..+") -> own(result) { Shell.answer(this, store, call) }
                in Regex("link\\..+") -> own(result) { Link.answer(this, store, call) }
                in Regex("certs\\..+") -> own(result) { Certs.answer(this, store, call) }
                in Regex("keylog\\..+") -> own(result) { KeyLogs.answer(this, store, call) }
                in Regex("copy\\..+") -> own(result) { TestCopy.answer(this, store, call) }
                in Regex("clone\\..+") -> own(result) { Clone.answer(this, store, call) }
                in Regex("map\\..+") -> own(result) { Street.answer(this, store, call) }
                in Regex("burp\\..+") -> own(result) { ToBurp.answer(this, call) }
                in Regex("root\\..+") -> own(result) { Root.answer(this, call) }
                "lab" -> if (lab > 0 && call.arguments != "close") result.success(lab) else if (call.arguments == "open") {
                    if (!getSystemService(android.app.KeyguardManager::class.java).isDeviceSecure) result.error("cant", "Set a screen lock in Android first", null)
                    else prove("Open the Lab for 15 minutes") { ok -> if (ok) labUntil = android.os.SystemClock.elapsedRealtime() + 15 * 60_000; result.success(lab) }
                } else { labUntil = 0; result.success(0L) }
                "allowVpn" -> allowVpn(result)
                "pickFile" -> pickFile(call.arguments as? String ?: "*/*", result)
                "qr" -> own(result) { Qr.read(this, call.arguments as String) }
                "shared" -> result.success(ShareActivity.take())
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

    private operator fun Regex.contains(s: String) = matches(s)

    /** A [Cant] is a reason the owner can act on. Anything else is a fault and goes to the log. */
    private fun own(result: MethodChannel.Result, work: () -> Any?) = tools.execute {
        val answer = runCatching(work)
        answer.exceptionOrNull()?.let { if (it !is Cant) android.util.Log.e("Backchatter", "Tool failed", it) }
        runOnUiThread { answer.fold({ result.success(if (it === Unit) null else it) }, { result.error(if (it is Cant) "cant" else "failed", it.message, null) }) }
    }

    /** Parts that need the activity's events, such as a tag held to the phone. */
    val onIntent = ArrayList<(Intent) -> Unit>()
    override fun onNewIntent(i: Intent) { super.onNewIntent(i); onIntent.toList().forEach { it(i) } }
    override fun onPause() { super.onPause(); paused.toList().forEach { it() } }
    val paused = ArrayList<() -> Unit>()

    /** Opens the Lab for 15 minutes, after a fingerprint. It closes with the screen. */
    private var labUntil = 0L
    val lab get() = (labUntil - android.os.SystemClock.elapsedRealtime()).coerceAtLeast(0)
    fun needLab() { if (lab == 0L) throw Cant("Open the Lab with your fingerprint first") }

    /** The log is private: it opens with a fingerprint or the phone's own lock, and closes with the screen. */
    private var unlocked = false
    private var left = 0L
    private val dark = object : android.content.BroadcastReceiver() { override fun onReceive(c: android.content.Context, i: Intent) { unlocked = false; labUntil = 0 } }
    private val wantsLock get() = getSystemService(android.app.KeyguardManager::class.java).isDeviceSecure && getSharedPreferences("app", MODE_PRIVATE).getString("lock", null) != "off"
    private fun locked() = !unlocked && wantsLock
    /** The owner's own switch decides about screenshots. Until it's touched, they're blocked while the lock is on. */
    private val hidden get() = getSharedPreferences("app", MODE_PRIVATE).getString("shots", null)?.let { it == "off" } ?: wantsLock
    private fun hide() = window.run { if (hidden) addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) else clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }

    override fun onCreate(saved: android.os.Bundle?) { super.onCreate(saved); Root.resume(this); registerReceiver(dark, android.content.IntentFilter(Intent.ACTION_SCREEN_OFF)); hide(); CaptureService.restore(this); GuardService.restore(this) }
    override fun onStop() { super.onStop(); left = android.os.SystemClock.elapsedRealtime() }
    override fun onStart() { super.onStart(); if (left > 0 && android.os.SystemClock.elapsedRealtime() - left > 5 * 60_000) unlocked = false }

    private fun unlock(result: MethodChannel.Result) {
        if (!locked()) return result.success(true)
        prove("Open Backchatter") { ok -> unlocked = ok; result.success(ok) }
    }

    private fun prove(title: String, then: (Boolean) -> Unit) {
        val work = Unlock.begin()
        val heard = object : android.hardware.biometrics.BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(r: android.hardware.biometrics.BiometricPrompt.AuthenticationResult) {
                then(Unlock.accept(work != null, r.cryptoObject?.cipher))
            }
            override fun onAuthenticationError(code: Int, why: CharSequence) {
                // The reader or the key failed, rather than the owner pressing Back or being told to wait.
                if (work != null && code in BROKEN) Unlock.refused()
                then(false)
            }
        }
        val prompt = android.hardware.biometrics.BiometricPrompt.Builder(this).setTitle(title).setAllowedAuthenticators(Unlock.WHO).build()
        val keyed = work != null && try { prompt.authenticate(android.hardware.biometrics.BiometricPrompt.CryptoObject(work), android.os.CancellationSignal(), mainExecutor, heard); true }
            catch (_: IllegalArgumentException) { Unlock.refused(); return then(false) }
        if (!keyed) prompt.authenticate(android.os.CancellationSignal(), mainExecutor, heard)
    }

    override fun onDestroy() { unregisterReceiver(dark); worker.shutdown(); tools.shutdown(); super.onDestroy() }

    private fun allowVpn(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT >= 33) requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 2)
        val ask = VpnService.prepare(this) ?: return result.success(true)
        asked?.success(false)
        asked = result
        @Suppress("DEPRECATION") startActivityForResult(ask, 1)
    }

    /** Lets the owner pick one file, and answers with its address. Backchatter sees no other file. */
    private var picking: MethodChannel.Result? = null
    private fun pickFile(types: String, result: MethodChannel.Result) {
        picking?.success(null)
        picking = result
        val l = types.split(' ')
        val i = Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType(if (l.size == 1) l[0] else "*/*")
        if (l.size > 1) i.putExtra(Intent.EXTRA_MIME_TYPES, l.toTypedArray())
        @Suppress("DEPRECATION") runCatching { startActivityForResult(i, 4) }.onFailure { picking = null; result.error("cant", "This phone has no file picker", null) }
    }

    override fun onRequestPermissionsResult(request: Int, names: Array<out String>, grants: IntArray) {
        super.onRequestPermissionsResult(request, names, grants)
        if (request == 3) { allowed?.success(Tools.missing(this, allowing).isEmpty()); allowed = null }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(request: Int, code: Int, data: Intent?) {
        @Suppress("DEPRECATION") super.onActivityResult(request, code, data)
        if (request == 1) { asked?.success(code == Activity.RESULT_OK); asked = null }
        if (request == 4) { picking?.success(data?.data?.takeIf { code == Activity.RESULT_OK }?.toString()); picking = null }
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
                "streamAsk" to Link.asks(this), "lock" to wantsLock, "secure" to getSystemService(android.app.KeyguardManager::class.java).isDeviceSecure, "on" to CaptureService.on, "vpn" to (VpnService.prepare(this) == null), "usage" to Use.allowed(this),
                "battery" to getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(packageName),
                "running" to store.running(), "reading" to Decrypt.session?.let { mapOf("pkg" to it.pkg, "until" to it.until, "hold" to it.proxy.hold, "holdAnswers" to it.proxy.holdAnswers, "held" to it.proxy.held.size) },
                "burp" to ToBurp.status(), "root" to mapOf("have" to Root.have(), "on" to (Root.session != null), "until" to Root.session?.until),
                "ca" to Certificate.status(this), "ended" to getSharedPreferences("app", MODE_PRIVATE).getString("decryptEnd", null), "requests" to store.one("SELECT COUNT(*) AS n FROM http")?.get("n"),
                "verdict" to getSharedPreferences("app", MODE_PRIVATE).getString("decryptVerdict", null)?.let { j -> runCatching { org.json.JSONObject(j).let { o -> o.keys().asSequence().associateWith { k -> o.get(k) } } }.getOrNull() },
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
                    a + mapOf("n" to (n[p]?.get("n") ?: 0L), "up" to (n[p]?.get("up") ?: 0L), "down" to (n[p]?.get("down") ?: 0L), "hosts" to n[p]?.get("hosts"), "hours" to hours[p], "used" to last[p], "changed" to changed[p]?.get("kind"), "copy" to (a["signer"] != null && a["signer"] == TestCopy.signer()))
                } + listOf(Apps.ANDROID, Apps.UNKNOWN).mapNotNull { p -> n[p]?.let { it + mapOf("label" to if (p == "") "Unknown app" else "Android itself", "system" to 1L, "hours" to hours[p], "removed" to 0L) } }
            }
            "icon" -> apps.icon(call.arguments as String)
            "app" -> (call.arguments as String).let { p ->
                mapOf(
                    "servers" to store.all("SELECT * FROM server WHERE pkg = ? ORDER BY last DESC LIMIT 300", p),
                    "before" to store.one("SELECT COUNT(*) AS n FROM flow WHERE pkg = ? AND at <= ?", p, day)?.get("n"),
                    "days" to store.one("SELECT MIN(at) AS at FROM flow")?.get("at")?.let { ((day - it as Long) / 86_400_000).coerceAtLeast(0) },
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
            "talks" -> store.all("SELECT pkg, COALESCE(host, ip) AS host, COUNT(*) AS n, SUM(up + down) AS bytes, MAX(at) AS at FROM flow WHERE at > ? GROUP BY pkg, COALESCE(host, ip) ORDER BY bytes DESC LIMIT 400", now - (call.arguments as Number).toLong())
            "flowPackets" -> flowPackets(call.argument<Number>("flow")!!.toLong(), call.argument<Number>("before")?.toLong() ?: Long.MAX_VALUE, call.argument<Int>("limit") ?: 200)
            "captureBars" -> store.one("SELECT * FROM capture WHERE id = ?", call.arguments)?.let { c ->
                val from = c["start"] as Long
                val long = (((c["ended"] as Long).takeIf { it > 0 } ?: now) - from).coerceAtLeast(1)
                flows(c, "SELECT (at - $from) * 72 / ${long + 1} AS b, host, COUNT(*) AS n FROM flow", "GROUP BY b, host")
            }
            "record" -> {
                store.running()?.let { return it }
                val steps = JSONArray(call.argument<String>("steps") ?: "[]")
                store.put(
                    "capture", "id" to now, "name" to call.argument<String>("name"), "start" to now, "ended" to 0,
                    "pkgs" to call.argument<List<String>>("pkgs")?.let { JSONArray(it) }, "minutes" to call.argument<Int>("minutes"),
                    "steps" to steps, "step" to 0, "step_at" to now, "alive" to now, "how" to null, "packets" to (if (call.argument<Boolean>("packets") == true) 1 else 0),
                )
                store.running()
            }
            "captures" -> store.all("SELECT * FROM capture ORDER BY id DESC").map { it + mapOf("sum" to sum(it)) }
            "capture" -> (call.arguments as Number).toLong().let { id ->
                val c = store.one("SELECT * FROM capture WHERE id = ?", id) ?: return null
                val live = c["ended"] == 0L
                // The live recording page polls every second, so it gets the totals and the recent tail only.
                // The finished capture page reads this once and needs everything for its analysis.
                val since = if (live) (now - LIVE_TAIL).coerceAtLeast(c["start"] as Long) else 0L
                c + mapOf(
                    "now" to now, "sum" to sum(c),
                    "flows" to if (live) flows(c, "SELECT at, ended, flow.pkg, host, ip, port, proto, up, down, failed FROM flow", "ORDER BY id DESC LIMIT 1500").reversed()
                               else flows(c, "SELECT at, ended, flow.pkg, host, ip, port, proto, up, down, failed FROM flow", "ORDER BY at LIMIT 20000"),
                    "marks" to store.all("SELECT at, label FROM mark WHERE capture = ? ORDER BY at", id),
                    "gaps" to store.all("SELECT at, until, why FROM gap WHERE capture = ? ORDER BY at", id),
                    "usage" to if (live) Use.between(this, since, now).map { mapOf("at" to it.first, "pkg" to it.second, "what" to it.third) } else store.all("SELECT at, pkg, what FROM usage WHERE capture = ? ORDER BY at", id),
                )
            }
            "exits" -> exits()
            "exitsSave" -> saveExits()
            "targets" -> {
                apps.refresh()
                store.all("SELECT pkg, label, system FROM app WHERE removed = 0").map { a -> Readable.of(this, a["pkg"] as String).let { (k, why) -> a + mapOf("can" to k, "why" to why) } }
            }
            "readable" -> Readable.of(this, call.arguments as String).let { (k, why) -> mapOf("can" to k, "why" to why, "fixed" to Readable.untouchable(this, call.arguments as String), "private" to Readable.isPrivate(this, call.arguments as String)) }
            "steps" -> Steps.list(store, call.argument("flow")!!, call.argument("pkg")!!)
            "stepsSave" -> Steps.save(this, store, call.argument("flow")!!, call.argument("pkg")!!, call.argument("label") ?: call.argument<String>("pkg")!!)
            "stepsClear" -> { Steps.clear(store, call.argument("flow")!!, call.argument("pkg")!!); null }
            "caSave" -> Certificate.save(this)
            "caRenew" -> Certificate.renew(this)
            "caDelete" -> { Certificate.destroy(this); null }
            "certificates" -> Certificate.others().map { c -> mapOf("name" to c.subjectX500Principal.name, "from" to c.notBefore.time, "to" to c.notAfter.time, "sha" to java.security.MessageDigest.getInstance("SHA-256").digest(c.encoded).joinToString(":") { "%02X".format(it) }, "own" to (c == Certificate.current(this))) }
            "http" -> {
                val w = ArrayList<String>(); val a = ArrayList<Any?>()
                call.argument<String>("pkg")?.let { w += "pkg = ?"; a += it }
                call.argument<String>("host")?.let { w += "host = ?"; a += it }
                call.argument<String>("path")?.let { w += "(path = ? OR path LIKE ?)"; a += it; a += "$it?%" }
                call.argument<String>("find")?.let { q -> w += "(host LIKE ? OR path LIKE ? OR qh LIKE ? OR CAST(qb AS TEXT) LIKE ? OR CAST(rb AS TEXT) LIKE ?)"; repeat(5) { a += "%$q%" } }
                call.argument<Number>("before")?.let { w += "id < ?"; a += it.toLong() }
                a += (call.argument<Int>("limit") ?: 200)
                store.all("SELECT id, at, pkg, host, port, secure, method, path, status, type, up, down, ms, note, (SELECT COUNT(*) FROM personal WHERE http = http.id) AS personal FROM http ${if (w.isEmpty()) "" else "WHERE " + w.joinToString(" AND ")} ORDER BY at DESC, id DESC LIMIT ?", *a.toTypedArray())
            }
            "request" -> Decrypt.show(store, (call.arguments as Number).toLong())
            "editable" -> Decrypt.editable(store, (call.arguments as Number).toLong())
            "resend" -> Decrypt.resend(this, store, call.argument<Number>("id")!!.toLong(), call.argument<String>("text")!!)
            "personal" -> store.all("SELECT kind, value, pkg, host, place, COUNT(*) AS n, MAX(at) AS at, MAX(http) AS http FROM personal GROUP BY kind, value, pkg, host ORDER BY at DESC LIMIT 500")
            "endpoints" -> {
                val pkg = call.argument<String>("pkg")
                val where = if (pkg == null) "method != ''" else "method != '' AND pkg = ?"
                val a = if (pkg == null) arrayOf<Any?>() else arrayOf<Any?>(pkg)
                store.all("SELECT host, method, CASE WHEN INSTR(path, '?') > 0 THEN SUBSTR(path, 1, INSTR(path, '?') - 1) ELSE path END AS p, MAX(path) AS q, COUNT(*) AS n, MAX(at) AS at, GROUP_CONCAT(DISTINCT status) AS status, GROUP_CONCAT(DISTINCT type) AS type FROM http WHERE $where GROUP BY host, method, p ORDER BY host, p LIMIT 2000", *a)
            }
            "held" -> Decrypt.waiting()
            "release" -> { Decrypt.release(call.argument<Number>("id")!!.toLong(), call.argument("text"), call.argument<Boolean>("drop") == true); null }
            "hold" -> { Decrypt.session?.proxy?.let { it.hold = call.argument("host"); it.holdAnswers = call.argument<Boolean>("answers") == true; if (it.hold == null) it.held.keys.toList().forEach { h -> Decrypt.release(h, null, false) } }; null }
            "rules" -> store.all("SELECT rule.*, CASE pkg WHEN '*' THEN (SELECT COUNT(*) FROM flow WHERE flow.at > ? AND blocked = 1) ELSE (SELECT COUNT(*) FROM flow WHERE flow.pkg = rule.pkg AND flow.at > ? AND blocked = 1) END AS n FROM rule ORDER BY at DESC", day, day)
            "rule" -> { Rules.set(this, store, call.argument("pkg")!!, call.argument("mode"), now); CaptureService.reload(this); null }
            "ruleKeep" -> { store.run("UPDATE rule SET until = 0 WHERE pkg = ?", call.arguments); CaptureService.reload(this); null }
            "ruleBack" -> { Rules.back(store, call.arguments as String, now); CaptureService.reload(this); null }
            "rulesOff" -> { store.all("SELECT pkg FROM rule").forEach { Rules.set(this, store, it["pkg"] as String, null, now) }; CaptureService.reload(this); null }
            "trackers" -> { java.io.File(filesDir, "trackers").writeText((call.arguments as List<*>).joinToString("\n")); null }
            "stop" -> { Tools.stop(call.arguments as String); null }
            "runs" -> store.all("SELECT id, tool, at, state, result FROM run ORDER BY at DESC LIMIT 400")
            "last" -> store.all("SELECT * FROM run WHERE id IN (SELECT MAX(id) FROM run GROUP BY tool)")
            "ran" -> store.one("SELECT * FROM run WHERE id = ?", call.arguments)
            "findings" -> store.all("SELECT * FROM finding ORDER BY last DESC")
            "settle" -> { store.run("UPDATE finding SET settled = ? WHERE key = ?", call.argument<String>("as"), call.argument<String>("key")); null }
            "guards" -> GuardService.on(this).toList()
            "guard" -> { GuardService.set(this, call.argument("tool")!!, call.argument<Boolean>("on") == true); null }
            "visits" -> store.all("SELECT * FROM visit WHERE tool = ? ORDER BY at DESC LIMIT 300", call.arguments)
            "planted" -> GuardService.planted(store)
            "plant" -> GuardService.plant(this, store, call.arguments as String)
            "unplant" -> { GuardService.unplant(this, store, call.arguments as String); null }
            "here" -> mapOf("wifi" to (Lan.wifi(this) != null), "listening" to GuardService.listening, "android" to Build.VERSION.SDK_INT, "release" to Build.VERSION.RELEASE)
            "notices" -> Use.notices(this, now - 7 * 86_400_000).let { l ->
                mapOf("on" to Use.allowed(this), "times" to l.map { it.first }, "apps" to l.groupBy { it.second }.map { (p, n) -> mapOf("pkg" to p, "n" to n.size, "at" to n.maxOf { it.first }) }.sortedByDescending { it["n"] as Int })
            }
            "seen" -> { if (call.arguments == "near") Towers.refill(Link.dbOf(store)); store.all("SELECT * FROM seen WHERE kind = ? ORDER BY last DESC LIMIT 5000", call.arguments) }
            "server" -> store.all("SELECT * FROM server WHERE host = ? ORDER BY last DESC", call.arguments)
            "prefs" -> getSharedPreferences("app", MODE_PRIVATE).all.mapValues { it.value.toString() } + ("version" to packageManager.getPackageInfo(packageName, 0).versionName)
            "pref" -> { runOnUiThread { window.decorView.post { hide() } }; getSharedPreferences("app", MODE_PRIVATE).edit().putString(call.argument("key"), call.argument("value")).apply(); null }
            "wipe" -> { store.wipe(); null }
            "wipeTools" -> { store.wipeTools(); Street.forget(this); Live.tell("runs"); null }
            "packets" -> Tape.size(this, (call.arguments as Number).toLong())
            "packetsSave" -> Tape.save(this, call.argument<Number>("id")!!.toLong(), call.argument<String>("name") ?: "")
            "rebuilt" -> Rebuilt.save(this, store, call.argument("pkg"), call.argument<Number>("from")?.toLong(), call.argument<Number>("to")?.toLong(), call.argument<String>("name") ?: "")
            "forget" -> { store.transact { store.forget((call.arguments as Number).toLong()) }; null }
            "checkup" -> { apps.refresh(); Checkup(this, store).run() }
            else -> NOTHING
        }
    }

    /**
     * One connection's captured packets for the raw view, newest first: the recent in-memory window together with
     * whatever still waits in the offline store, with older ones the server already has long gone. [from] says how far
     * back the phone can still show, so the view stays honest about it.
     */
    private fun flowPackets(flowId: Long, before: Long, limit: Int): Map<String, Any?> {
        val flow = flowId.toString()
        val cap = limit.coerceIn(1, 1000)
        val seen = HashMap<Long, Map<String, Any?>>()
        for (r in store.all("SELECT us, len, kept, bytes FROM packet WHERE flow = ? AND us < ? ORDER BY us DESC LIMIT ?", flow, before, cap)) {
            val b = r["bytes"] as? ByteArray ?: ByteArray(0)
            val us = (r["us"] as Number).toLong()
            seen[us] = mapOf("us" to us, "len" to (r["len"] as Number).toInt(), "kept" to (r["kept"] as Number).toInt(), "sent" to Recent.sent(b), "bytes" to b)
        }
        for (s in Recent.of(flow, before)) seen[s.us] = mapOf("us" to s.us, "len" to s.len, "kept" to s.bytes.size, "sent" to s.sent, "bytes" to s.bytes)
        val oldestDb = store.one("SELECT MIN(us) AS u FROM packet WHERE flow = ?", flow)?.get("u") as? Long
        return mapOf(
            "packets" to seen.values.sortedByDescending { it["us"] as Long }.take(cap),
            "from" to listOfNotNull(oldestDb, Recent.oldest(flow)).minOrNull(),
            "waiting" to ((store.one("SELECT COUNT(*) AS n FROM packet WHERE flow = ?", flow)?.get("n") as? Number)?.toLong() ?: 0L),
            "window" to Recent.windowUs / 1000,
            "takes" to Link.takes(this, "packets"),
            "on" to CaptureService.on,
        )
    }

    private fun flows(c: Map<String, Any?>, select: String, tail: String = ""): List<Map<String, Any?>> {
        val end = (c["ended"] as Long).takeIf { it > 0 } ?: Long.MAX_VALUE
        val only = Store.strings(c["pkgs"] as String?)
        return store.all("$select WHERE at >= ? AND at <= ? ${if (only == null) "" else "AND flow.pkg IN (${only.joinToString(",") { "?" }})"} $tail", c["start"], end, *only.orEmpty().toTypedArray())
    }

    private fun sum(c: Map<String, Any?>) = flows(c, "SELECT COUNT(*) AS n, COUNT(DISTINCT pkg) AS apps, COALESCE(SUM(up + down), 0) AS bytes FROM flow").first()

    /** The most recent times Android ended this app, newest first: why, when, and for a freeze (ANR) the trace that shows where it got stuck. All bounded and parse-safe. */
    private fun exits(): List<Map<String, Any?>> {
        val am = getSystemService(android.app.ActivityManager::class.java) ?: return emptyList()
        val list = runCatching { am.getHistoricalProcessExitReasons(packageName, 0, 15) }.getOrNull() ?: return emptyList()
        return list.map { e ->
            val why = when (e.reason) {
                android.app.ApplicationExitInfo.REASON_ANR -> "Froze and stopped responding"
                android.app.ApplicationExitInfo.REASON_CRASH, android.app.ApplicationExitInfo.REASON_CRASH_NATIVE -> "Crashed"
                android.app.ApplicationExitInfo.REASON_LOW_MEMORY -> "Closed, the phone was low on memory"
                android.app.ApplicationExitInfo.REASON_USER_REQUESTED, android.app.ApplicationExitInfo.REASON_USER_STOPPED -> "You stopped it"
                android.app.ApplicationExitInfo.REASON_SIGNALED -> "Killed by the system"
                android.app.ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE -> "Closed, it used too much"
                android.app.ApplicationExitInfo.REASON_DEPENDENCY_DIED -> "A service it needs stopped"
                android.app.ApplicationExitInfo.REASON_EXIT_SELF -> "Closed itself"
                else -> "Ended"
            }
            val anr = e.reason == android.app.ApplicationExitInfo.REASON_ANR
            mapOf(
                "at" to e.timestamp, "why" to why, "anr" to anr,
                "detail" to (runCatching { e.description }.getOrNull() ?: ""),
                "trace" to if (anr) runCatching { e.traceInputStream?.use { read(it, 1 shl 20) } }.getOrNull() else null,
            )
        }
    }

    /** Reads at most [cap] bytes of text from a stream that another part of Android produced. */
    private fun read(s: java.io.InputStream, cap: Int): String {
        val b = ByteArray(cap); var n = 0
        while (n < cap) { val r = s.read(b, n, cap - n); if (r < 0) break; n += r }
        return String(b, 0, n)
    }

    /** Writes the exit history to a text file in Downloads that the owner can keep or share. */
    private fun saveExits(): String {
        val l = exits()
        if (l.isEmpty()) throw Cant("Android has no record of the app ending yet")
        val at = java.text.SimpleDateFormat("yyyy-MM-dd HH:mm:ss", java.util.Locale.US)
        val text = buildString {
            append("Backchatter exit history\n${Build.MANUFACTURER} ${Build.MODEL}, Android ${Build.VERSION.RELEASE}\n\n")
            for (e in l) {
                append(at.format(java.util.Date(e["at"] as Long))).append("  ").append(e["why"]).append('\n')
                (e["detail"] as String?)?.takeIf { it.isNotEmpty() }?.let { append(it).append('\n') }
                (e["trace"] as String?)?.let { append('\n').append(it).append('\n') }
                append("\n----\n\n")
            }
        }
        val name = "backchatter-exits.txt"
        val v = android.content.ContentValues().apply {
            put(android.provider.MediaStore.Downloads.DISPLAY_NAME, name)
            put(android.provider.MediaStore.Downloads.MIME_TYPE, "text/plain")
            put(android.provider.MediaStore.Downloads.RELATIVE_PATH, android.os.Environment.DIRECTORY_DOWNLOADS)
        }
        val uri = contentResolver.insert(android.provider.MediaStore.Downloads.EXTERNAL_CONTENT_URI, v) ?: throw Cant("Android didn’t allow the file")
        contentResolver.openOutputStream(uri)!!.use { it.write(text.toByteArray()) }
        return name
    }

    private companion object {
        val NOTHING = Any()
        /** The live recording page gets connections and screen use from no further back than this. */
        const val LIVE_TAIL = 30 * 60_000L
        /** What works before the fingerprint. None of it shows anything recorded. */
        /** Hardware not there, can't work with it, no space, nothing enrolled, a maker's own fault, no strong way in. */
        private val BROKEN = setOf(Prompt.BIOMETRIC_ERROR_HW_UNAVAILABLE, Prompt.BIOMETRIC_ERROR_UNABLE_TO_PROCESS, Prompt.BIOMETRIC_ERROR_NO_SPACE, Prompt.BIOMETRIC_ERROR_VENDOR, Prompt.BIOMETRIC_ERROR_NO_BIOMETRICS, Prompt.BIOMETRIC_ERROR_HW_NOT_PRESENT)
        val OPEN = setOf("locked", "unlock", "prefs", "trackers", "minute")
    }
}
