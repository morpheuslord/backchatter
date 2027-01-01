package app.backchatter

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.drawable.Icon
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.VpnService
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.ParcelFileDescriptor
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.system.StructPollfd
import android.util.Log
import app.backchatter.engine.Forwarder
import app.backchatter.engine.Resolvers
import org.json.JSONArray
import java.nio.channels.DatagramChannel
import java.nio.channels.SocketChannel
import kotlin.concurrent.thread

/**
 * Watches connections through Android's VPN slot, and records captures. It runs by itself, with no screen open:
 * the owner leaves the app, uses other apps, and steers it from the notification.
 */
class CaptureService : VpnService() {
    private lateinit var store: Store
    private lateinit var apps: Apps
    private lateinit var worker: Handler
    private val cm by lazy { getSystemService(ConnectivityManager::class.java) }
    private val notices by lazy { getSystemService(NotificationManager::class.java) }

    private var tunnel: ParcelFileDescriptor? = null
    private var forwarder: Forwarder? = null
    private var monitor: Monitor? = null
    private var watch: ConnectivityManager.NetworkCallback? = null
    private var route: ConnectivityManager.NetworkCallback? = null
    private var lostAt = 0L
    private var ticks = 0
    private var capture: Map<String, Any?>? = null
    @Volatile private var tape: Tape? = null
    @Volatile private var grabber: Grabber? = null
    private lateinit var rules: Rules
    private val dark = object : android.content.BroadcastReceiver() {
        override fun onReceive(c: Context, i: Intent) { worker.post { rules.front = ""; Decrypt.stop(this@CaptureService, "the screen locked"); ToBurp.stop(this@CaptureService, "the screen locked"); Root.stop(this@CaptureService, "the screen locked"); notices.notify(NOTICE, notice()) } }
    }

    override fun onCreate() {
        super.onCreate()
        store = Store.of(this)
        apps = Apps(this, store)
        rules = Rules(this, store, apps::owner)
        registerReceiver(dark, android.content.IntentFilter(Intent.ACTION_SCREEN_OFF))
        worker = Handler(HandlerThread("capture").apply { start() }.looper)
        notices.createNotificationChannel(
            NotificationChannel(CHANNEL, "Recording and watching", NotificationManager.IMPORTANCE_LOW).apply { setShowBadge(false) },
        )
    }

    override fun onStartCommand(intent: Intent?, flags: Int, id: Int): Int {
        // No intent means Android stopped the app and brought it back, or started it as the always-on VPN.
        try {
            // The recording was stored before this order came, so its notice can be right from the start.
            startForeground(NOTICE, notice(if (intent?.action == RECORD) store.running() else capture), if (Build.VERSION.SDK_INT >= 34) ServiceInfo.FOREGROUND_SERVICE_TYPE_SYSTEM_EXEMPTED else 0)
        } catch (e: RuntimeException) {
            Log.e(TAG, "Android refused the foreground service", e)
            stopSelf()
            return START_NOT_STICKY
        }
        worker.post { command(intent) }
        worker.removeCallbacks(settle)
        worker.postDelayed(settle, 2000)
        return START_STICKY
    }

    /** Android shows the notice of [startForeground] in its own time, now and then after the newer one from [command]. */
    private val settle = Runnable { if (tunnel != null) notices.notify(NOTICE, notice()) }

    private fun command(intent: Intent?) {
        when (intent?.action) {
            OFF -> { wanted(this, false); return shut("stopped") }
            FINISH -> finish("stopped")
            MARK -> capture?.let { store.put("mark", "capture" to it["id"], "at" to now(), "label" to (intent.getStringExtra("label") ?: "Mark")) }
            NEXT -> step()
            READ -> { rules.load(); if (connect()) intent.getStringExtra("label")?.let { p -> try { Decrypt.start(this, p) } catch (e: Exception) { Log.e(TAG, "No decryption", e) } }; Live.changed() }
            UNREAD -> Decrypt.stop(this, "you stopped it")
            RULES -> rules.load()
            else -> if (!connect()) return
        }
        if (intent?.action == RULES && tunnel == null) { stopForeground(STOP_FOREGROUND_REMOVE); stopSelf(); return }
        if (tunnel == null && !connect()) return
        if (intent?.action == RECORD) capture = store.running() else if (capture == null) resume()
        keep()
        notices.notify(NOTICE, notice())
    }

    /** Whole packets are captured for the server only while watching runs, the server takes them, the stop switch is on
     *  and the owner gave the first-time go-ahead. */
    private fun capturePackets() = Link.stage(this) == Link.ON && Link.prefs(this).getBoolean("started", false) && Link.takes(this, "packets") && Link.streaming(this)

    /** Keeps the packets too, if the owner asked for it. */
    private fun keep() {
        val c = capture ?: return
        if (tape != null || c["packets"] != 1L) return
        val only = Store.strings(c["pkgs"] as? String)?.mapNotNull { p -> runCatching { packageManager.getPackageUid(p, 0) }.getOrNull() }?.toSet()
        tape = try { Tape(this, c["id"] as Long, only) { proto, local, remote -> cm.getConnectionOwnerUid(proto, local, remote) } } catch (e: java.io.IOException) { Log.e(TAG, "No packet file", e); null }
    }

    /** Picks up a capture that Android interrupted, and notes the time it missed. */
    private fun resume() {
        val c = store.running() ?: return
        val alive = c["alive"] as Long
        if (now() - alive > 15_000) store.put("gap", "capture" to c["id"], "at" to alive, "until" to now(), "why" to "Stopped by Android")
        capture = c
    }

    private fun connect(): Boolean {
        if (tunnel != null) return true
        if (prepare(this) != null) { shut("no permission"); return false }
        val started = now()
        store.run("UPDATE flow SET ended = at WHERE ended = 0")
        apps.refresh()
        rules.load()
        val b = Builder().setSession("Backchatter").setMtu(MTU)
            .addAddress("10.215.0.2", 30).addRoute("0.0.0.0", 0)
            .addAddress("fd62:6b63::2", 126).addRoute("::", 0)
            .setBlocking(false).setMetered(false)
            .setConfigureIntent(open())
            .addDisallowedApplication(packageName)
        val names = dns().also { l -> l.forEach { b.addDnsServer(it) } }.let(::Resolvers)
        val fd = try { b.establish() } catch (e: RuntimeException) { Log.e(TAG, "No tunnel", e); null }
        if (fd == null) { shut("no permission"); return false }
        tunnel = fd
        val m = Monitor(store, apps::owner, started).also { monitor = it }
        val f = Forwarder(
            write = { p -> tape?.packet(p, p.size, false); grabber?.packet(p, p.size, false); try { Os.write(fd.fileDescriptor, p, 0, p.size) } catch (_: ErrnoException) {} },
            protect = { c -> when (c) { is SocketChannel -> protect(c.socket()); is DatagramChannel -> protect(c.socket()) } },
            ownerOf = { proto, local, remote -> cm.getConnectionOwnerUid(proto, local, remote) },
            sink = m, policy = rules, mtu = MTU,
            // After the connection exists, or its first packet would belong to none and be left out.
            sent = { p -> grabber?.packet(p, p.size, true) },
            reach = names::reach,
        ).also { forwarder = it }
        // A fresh spell: whole-packet capture for the server and the raw view, tied to this forwarder's flows.
        val run = java.util.UUID.randomUUID().toString()
        Recent.start(run)
        grabber = Grabber(run, started * 1000, Link.packets(store), android.os.Process.myUid(), Link.prefs(this).getString("url", null)?.let { Address.of(it) }?.host, { Link.prefs(this).getString("salt", "") ?: "" }, f::tapped, apps::owner).also { it.on = capturePackets(); it.start() }
        // The phone's own Wi-Fi over time, so each connection records the link it ran over. Read only, never probes.
        WifiLink.start(this, store)
        thread(name = "forward") { try { f.run() } catch (e: Exception) { Log.e(TAG, "Forwarder ended", e); worker.post { shut("error") } } }
        thread(name = "tunnel") { try { read(fd, f) } finally { fd.close() } }
        follow(names)
        on = true
        wanted(this, true)
        worker.post(tick)
        Live.changed()
        return true
    }

    private fun read(fd: ParcelFileDescriptor, f: Forwarder) {
        val buffer = ByteArray(32768)
        val poll = arrayOf(StructPollfd().apply { this.fd = fd.fileDescriptor; events = OsConstants.POLLIN.toShort() })
        while (tunnel === fd) try {
            if (Os.poll(poll, 500) == 0) continue
            val n = Os.read(fd.fileDescriptor, buffer, 0, buffer.size)
            if (n > 0) { tape?.packet(buffer, n, true); f.offer(buffer.copyOf(n), n) }
        } catch (e: ErrnoException) {
            if (e.errno != OsConstants.EAGAIN && e.errno != OsConstants.EINTR) { if (tunnel === fd) worker.post { shut("error") }; return }
        } catch (_: java.io.IOException) { return }
    }

    /** The resolvers of the real network, so names resolve as they did before. */
    private fun dns() = cm.allNetworks.filter { n ->
        cm.getNetworkCapabilities(n)?.let { !it.hasTransport(NetworkCapabilities.TRANSPORT_VPN) && it.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) } == true
    }.flatMap { cm.getLinkProperties(it)?.dnsServers.orEmpty() }.filterNot { it.isLinkLocalAddress }.distinct()
        .ifEmpty { listOf(java.net.InetAddress.getByName("9.9.9.9")) }

    private fun follow(names: Resolvers) {
        val networks = HashSet<Network>()
        val request = android.net.NetworkRequest.Builder().addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN).build()
        val c = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(n: Network) {
                networks += n
                val from = lostAt
                lostAt = 0
                if (from > 0) capture?.let { store.put("gap", "capture" to it["id"], "at" to from, "until" to now(), "why" to "No network") }
            }
            override fun onLost(n: Network) { networks -= n; if (networks.isEmpty()) lostAt = now() }
        }
        cm.registerNetworkCallback(request, c, worker)
        watch = c
        // Backchatter itself is outside the tunnel, so its default network is the real one.
        val d = object : ConnectivityManager.NetworkCallback() {
            override fun onLinkPropertiesChanged(n: Network, p: android.net.LinkProperties) = names.use(p.dnsServers)
        }
        cm.registerDefaultNetworkCallback(d, worker)
        route = d
    }

    private val tick = object : Runnable {
        override fun run() {
            val m = monitor ?: return
            val (up, down) = m.flush()
            Live.publish(up, down)
            val c = capture
            val t = now()
            if (c != null) {
                if (ticks % 5 == 0) store.run("UPDATE capture SET alive = ? WHERE id = ?", t, c["id"])
                val minutes = c["minutes"] as Long
                if (minutes > 0 && t - (c["start"] as Long) >= minutes * 60_000) finish("time")
                else {
                    val s = step(c)
                    // Waiting and locking end by themselves. Using an app ends when the owner taps Next.
                    if (s != null && s.optString("k") != "open" && t - (c["step_at"] as Long) >= s.optLong("n") * 1000) { step(); notices.notify(NOTICE, notice()) }
                }
            }
            Decrypt.session?.let { if (t > it.until) { Decrypt.stop(this@CaptureService, "15 minutes were over"); notices.notify(NOTICE, notice()) } }
            ToBurp.session?.let { if (t > it.until) { ToBurp.stop(this@CaptureService, "15 minutes were over"); notices.notify(NOTICE, notice()) } }
            Root.session?.let { if (t > it.until) { Root.stop(this@CaptureService, "15 minutes were over"); notices.notify(NOTICE, notice()) } }
            if (rules.watches) rules.front = Use.front(this@CaptureService, t) ?: rules.front
            if (ticks % 5 == 0) grabber?.on = capturePackets()
            if (ticks % 5 == 0 && rules.undoLate(t)) Live.changed()
            if (ticks % 3600 == 0) store.clean(t)
            if (ticks % 600 == 599) { m.forgetOwners(); apps.refresh() }
            Sender.tick(this@CaptureService, capture != null)
            ticks++
            worker.postDelayed(this, 1000)
        }
    }

    private fun step(c: Map<String, Any?>, ahead: Int = 0) =
        JSONArray(c["steps"] as? String ?: "[]").optJSONObject((c["step"] as Long).toInt() + ahead)

    private fun step() {
        val c = capture ?: return
        var i = (c["step"] as Long) + 1
        val steps = JSONArray(c["steps"] as? String ?: "[]")
        while (i < steps.length() && steps.getJSONObject(i.toInt()).optString("k") == "mark") {
            store.put("mark", "capture" to c["id"], "at" to now(), "label" to steps.getJSONObject(i.toInt()).optString("a"))
            i++
        }
        store.run("UPDATE capture SET step = ?, step_at = ? WHERE id = ?", i, now(), c["id"])
        capture = store.running()
    }

    private fun finish(how: String) {
        val c = capture ?: store.running() ?: return
        monitor?.flush()
        tape?.close(); tape = null
        val t = now()
        if (lostAt > 0) store.put("gap", "capture" to c["id"], "at" to lostAt, "until" to t, "why" to "No network")
        store.transact {
            Use.between(this, c["start"] as Long, t).forEach { (at, pkg, what) -> store.put("usage", "capture" to c["id"], "at" to at, "pkg" to pkg, "what" to what) }
            store.run("UPDATE capture SET ended = ?, how = ? WHERE id = ?", t, how, c["id"])
        }
        capture = null
        Live.changed()
        notices.notify(NOTICE, notice())
    }

    private fun shut(how: String) {
        if (capture != null || how != "stopped") finish(how)
        watch?.let(cm::unregisterNetworkCallback); watch = null
        route?.let(cm::unregisterNetworkCallback); route = null
        worker.removeCallbacks(tick)
        WifiLink.stop()
        grabber?.stop(); grabber = null
        forwarder?.stop(); forwarder = null
        monitor?.flush(); monitor = null
        Decrypt.stop(this, "watching was turned off")
        ToBurp.stop(this, "watching was turned off")
        Root.stop(this, "watching was turned off")
        tunnel = null // its reader closes it, so the descriptor is never used after that
        on = false
        Live.changed()
        Sender.wake(this); Sender.packets(this)
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    /** Another VPN took the slot, or the owner switched this one off in Android's settings. */
    override fun onRevoke() { worker.post { shut("Another VPN took over") } }

    override fun onDestroy() {
        on = false
        unregisterReceiver(dark)
        worker.post { if (tunnel != null) shut("Stopped by Android"); worker.looper.quitSafely() }
        super.onDestroy()
    }

    private fun open() = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP), PendingIntent.FLAG_IMMUTABLE)
    private fun order(action: String) = PendingIntent.getService(this, action.hashCode(), intent(this, action), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    private fun button(icon: Int, text: String, go: PendingIntent) = Notification.Action.Builder(Icon.createWithResource(this, icon), text, go).build()

    private fun notice(c: Map<String, Any?>? = capture): Notification {
        val b = Notification.Builder(this, CHANNEL).setSmallIcon(R.drawable.ic_notice).setContentIntent(open()).setOngoing(true)
            .setOnlyAlertOnce(true).setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE).setCategory(Notification.CATEGORY_SERVICE)
        val read = Decrypt.session
        if (c == null && read != null) return b.setContentTitle("Reading " + (store.one("SELECT label FROM app WHERE pkg = ?", read.pkg)?.get("label") ?: read.pkg)).setContentText("Ends when the screen locks, or in 15 minutes")
            .setWhen(read.until).setShowWhen(true).setUsesChronometer(true).setChronometerCountDown(true).addAction(button(R.drawable.ic_stop, "Stop reading", order(UNREAD))).build()
        if (c == null) return b.setContentTitle("Watching connections").setContentText("Tap to see what your apps do").setShowWhen(false)
            .addAction(button(R.drawable.ic_stop, "Turn off", order(OFF))).build()
        val total = JSONArray(c["steps"] as? String ?: "[]").length()
        val now = step(c)
        val next = step(c, 1)
        b.setContentTitle("Recording ${c["name"]}").setWhen(c["start"] as Long).setShowWhen(true).setUsesChronometer(true)
            .setContentText(if (now == null) "Use your phone as usual" else "Step ${(c["step"] as Long) + 1} of $total: ${describe(now)}")
            .addAction(button(R.drawable.ic_mark, "Mark", order(MARK)))
        if (now != null) b.addAction(
            button(
                R.drawable.ic_next, if (next == null) "Finish steps" else "Next: ${describe(next)}",
                // Only a tap may open another app, and it has to come through an activity.
                if (next?.optString("k") == "open") PendingIntent.getActivity(
                    this, 7, Intent(this, StepActivity::class.java).putExtra("pkg", next.optString("a")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
                ) else order(NEXT),
            ),
        )
        return b.addAction(button(R.drawable.ic_stop, "Stop", order(FINISH))).build()
    }

    private fun describe(s: org.json.JSONObject) = when (s.optString("k")) {
        "open" -> "use " + (store.one("SELECT label FROM app WHERE pkg = ?", s.optString("a"))?.get("label") ?: s.optString("a"))
        "lock" -> "lock the screen"
        "mark" -> "marker"
        else -> "leave the phone alone"
    }

    private fun now() = System.currentTimeMillis()

    companion object {
        private const val TAG = "Backchatter"
        private const val CHANNEL = "capture"
        private const val NOTICE = 1
        private const val MTU = 1500
        const val ON = "app.backchatter.ON"
        const val OFF = "app.backchatter.OFF"
        const val RECORD = "app.backchatter.RECORD"
        const val FINISH = "app.backchatter.FINISH"
        const val MARK = "app.backchatter.MARK"
        const val NEXT = "app.backchatter.NEXT"
        const val READ = "app.backchatter.READ"
        const val UNREAD = "app.backchatter.UNREAD"
        const val RULES = "app.backchatter.RULES"

        @Volatile var on = false
            private set

        fun intent(c: Context, action: String) = Intent(c, CaptureService::class.java).setAction(action)
        private fun wanted(c: Context, on: Boolean) = c.getSharedPreferences("app", MODE_PRIVATE).edit().putString("watch", if (on) "1" else null).apply()

        /** Starts again after a restart, an update or a forced stop, if it was on. */
        fun restore(c: Context) {
            if (!on && c.getSharedPreferences("app", MODE_PRIVATE).getString("watch", null) != null && prepare(c) == null) runCatching { send(c, ON) }.onFailure { Log.e(TAG, "Couldn’t start again", it) }
        }

        /** Rules changed. Only matters while it runs. */
        fun reload(c: Context) { if (on) send(c, RULES) }
        fun send(c: Context, action: String, label: String? = null) { c.startForegroundService(intent(c, action).putExtra("label", label)) }
    }
}
