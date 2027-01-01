package app.backchatter

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Environment
import android.os.FileObserver
import android.os.Handler
import android.os.HandlerThread
import android.provider.MediaStore
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import java.io.File
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/** The tools that stay on: tower watch, honeypot and planted files. One quiet notification says which. */
class GuardService : Service() {
    private lateinit var store: Store
    private lateinit var worker: Handler
    private var doors = emptyList<ServerSocket>()
    private val eyes = ArrayList<FileObserver>()
    private val visitors = ThreadPoolExecutor(8, 8, 30, TimeUnit.SECONDS, ArrayBlockingQueue(32))
    private val quiet = java.util.concurrent.ConcurrentHashMap<String, Long>()
    private val logged = java.util.concurrent.ConcurrentHashMap<String, Long>()

    override fun onBind(i: Intent?) = null

    override fun onCreate() {
        super.onCreate()
        store = Store.of(this)
        worker = Handler(HandlerThread("guard").apply { start() }.looper)
        getSystemService(NotificationManager::class.java).apply {
            createNotificationChannel(NotificationChannel("guard", "Tools that stay on", NotificationManager.IMPORTANCE_MIN).apply { setShowBadge(false) })
            createNotificationChannel(NotificationChannel("alert", "Warnings", NotificationManager.IMPORTANCE_HIGH))
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, id: Int): Int {
        val on = on(this)
        if (on.isEmpty()) { stopSelf(); return START_NOT_STICKY }
        val here = "cell" in on && checkSelfPermission(android.Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
        val type = (if (here) ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION else 0) or (if (Build.VERSION.SDK_INT >= 34) ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE else 0)
        try { startForeground(2, notice(on), type) } catch (e: RuntimeException) {
            // From the background Android may refuse the location part. The rest can still run.
            try { startForeground(2, notice(on), if (Build.VERSION.SDK_INT >= 34) ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE else 0) } catch (_: RuntimeException) { stopSelf(); return START_NOT_STICKY }
        }
        worker.post { doors(on); eyes(on); worker.removeCallbacks(towers); if ("cell" in on) worker.post(towers) }
        return START_STICKY
    }

    override fun onDestroy() { worker.post { doors(emptySet()); eyes(emptySet()); worker.looper.quit() }; worker.removeCallbacks(towers); visitors.shutdownNow(); super.onDestroy() }

    private fun notice(on: Set<String>) = Notification.Builder(this, "guard").setSmallIcon(R.drawable.ic_notice).setOngoing(true)
        .setContentTitle(on.joinToString(", ") { NAMES[it]!! } + if (on.size == 1) " is on" else " are on").setContentIntent(open(this)).build()

    private fun warn(f: Finding, tool: String) {
        val now = System.currentTimeMillis()
        val told = store.one("SELECT settled, last FROM finding WHERE key = ?", f.key)
        Tools.find(store, tool, f, now)
        Live.tell("runs")
        if (told?.get("settled") == "ok" || now - (quiet[f.key] ?: 0) < 3_600_000) return
        quiet[f.key] = now
        getSystemService(NotificationManager::class.java).notify(f.key.hashCode(), Notification.Builder(this, "alert").setSmallIcon(R.drawable.ic_notice).setContentTitle(f.title).setContentText(f.detail).setStyle(Notification.BigTextStyle().bigText(f.detail + " " + f.advice)).setAutoCancel(true).setContentIntent(open(this)).build())
    }

    // ---- towers ----
    private val towers = object : Runnable {
        var last = ""
        override fun run() {
            try {
                val o = Radio.cell(this@GuardService, store, null)
                val own = (o.data["towers"] as List<*>).firstOrNull { (it as Map<*, *>)["own"] == true } as Map<*, *>?
                val key = "${own?.get("gen")} ${own?.get("area")} ${own?.get("cell")} ${o.state}"
                // A run is kept only when something changed.
                if (key != last) { last = key; Tools.save(store, "cell", o) }
                o.findings.forEach { warn(it, "cell") }
            } catch (_: Exception) {}
            worker.postDelayed(this, 60_000)
        }
    }

    // ---- honeypot ----
    /** Opens the ports only while the owner has the honeypot switched on. Visitors from outside the local network get nothing. */
    private fun doors(on: Set<String>) {
        if ("honey" !in on) { doors.forEach { runCatching { it.close() } }; doors = emptyList(); listening = emptyList(); return }
        if (doors.isNotEmpty()) return
        doors = BAIT.mapNotNull { (port, hello) ->
            runCatching { ServerSocket().apply { reuseAddress = true; bind(InetSocketAddress(port), 8) /* nosemgrep: kotlin-open-port */ } }.getOrNull()?.also { s ->
                thread(name = "honey$port", isDaemon = true) { while (!s.isClosed) { val v = try { s.accept() } catch (_: Exception) { break }; runCatching { visitors.execute { visit(v, port, hello) } }.onFailure { v.close() } } }
            }
        }
        listening = doors.map { it.localPort }
        Live.tell("runs")
    }

    private fun visit(s: Socket, port: Int, hello: String) = s.use {
        val from = (it.remoteSocketAddress as InetSocketAddress).address
        // Only the local network counts. On mobile data anyone may knock.
        if (!from.isSiteLocalAddress && !from.isLinkLocalAddress && (from.address.size != 16 || from.address[0].toInt() and 0xfe != 0xfc)) return@use
        it.soTimeout = 8000
        val said = StringBuilder()
        runCatching {
            val i = it.getInputStream(); val o = it.getOutputStream()
            fun hear() { val b = ByteArray(1024); val n = i.read(b); if (n > 0) said.append(String(b, 0, n, Charsets.ISO_8859_1)) }
            if (port == 8080) { hear(); o.write(hello.toByteArray()) } else { o.write(hello.toByteArray()); hear() }
            // A router login asks twice, so that what is tried shows up.
            if (port == 2323) { if ('\n' !in said) hear(); o.write("Password: ".toByteArray()); hear(); o.write("\r\nLogin incorrect\r\n".toByteArray()) }
        }
        val now = System.currentTimeMillis()
        val day = store.one("SELECT COUNT(*) AS n FROM visit WHERE tool = 'honey' AND at > ?", now - 86_400_000)?.get("n") as Long
        // A scanner in a loop must not fill the phone.
        if (day >= 2000) return@use
        val lately = store.one("SELECT COUNT(*) AS n FROM visit WHERE tool = 'honey' AND who = ? AND at > ?", from.hostAddress, now - 60_000)?.get("n") as Long
        if (lately >= 6) return@use
        store.put("visit", "at" to now, "tool" to "honey", "who" to from.hostAddress, "what" to port, "said" to said.filter { c -> c in ' '..'~' || c == '\n' }.take(600))
        val n = day + 1
        if (now - (logged.put("${from.hostAddress}", now) ?: 0) < 60_000) { Live.tell("runs"); return@use }
        Tools.save(store, "honey", Outcome("stop", "$n visit${if (n == 1L) "" else "s"} today", emptyMap()))
        warn(Finding("honey:${from.hostAddress}", "stop", "Something is looking around your network", "${from.hostAddress} knocked on a fake ${FAKE[port]} on this phone. Nothing normal does that.", "Find out which device has that address. A home network scan can name it."), "honey")
    }

    // ---- planted files ----
    private fun eyes(on: Set<String>) {
        eyes.forEach { it.stopWatching() }; eyes.clear()
        if ("files" !in on) return
        val down = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
        val mine = planted(store)
        if (mine.isEmpty()) return
        eyes += object : FileObserver(down, OPEN or ACCESS or MOVED_FROM or DELETE) {
            override fun onEvent(e: Int, name: String?) {
                if (name == null) return
                val what = when { e and DELETE != 0 -> "deleted"; e and MOVED_FROM != 0 -> "moved"; else -> "opened" }
                worker.post {
                    val now = System.currentTimeMillis()
                    // Android itself looks at a new file once. Files the owner removed are no longer on the list.
                    val bait = planted(store).firstOrNull { it["name"] == name } ?: return@post
                    if (now - (bait["first"] as Long) < 20_000) return@post
                    val before = store.one("SELECT MAX(at) AS at FROM visit WHERE tool = 'files' AND who = ?", name)?.get("at") as Long? ?: 0
                    if (now - before < 30_000) return@post
                    val front = Use.last(this@GuardService).filterKeys { it != packageName }.maxByOrNull { it.value }?.takeIf { now - it.value < 600_000 }?.key
                    store.put("visit", "at" to now, "tool" to "files", "who" to name, "what" to what, "said" to front)
                    Tools.save(store, "files", Outcome("stop", "$name was $what", emptyMap()))
                    warn(Finding("files:$name", "stop", "A planted file was $what", "$name in Downloads was $what.", "Android doesn’t say by whom. Check which apps may see all files, and which app was open at that moment."), "files")
                }
            }
        }.also { it.startWatching() }
    }

    companion object {
        val NAMES = mapOf("cell" to "Tower watch", "honey" to "Honeypot", "files" to "Planted files")
        private val BAIT = mapOf(2323 to "\r\nBusyBox v1.31.1 built-in shell (ash)\r\nlogin: ", 2222 to "SSH-2.0-dropbear_2019.78\r\n", 8080 to "HTTP/1.1 401 Unauthorized\r\nServer: lighttpd/1.4.35\r\nWWW-Authenticate: Basic realm=\"IP Camera\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", 1883 to "")
        private val FAKE = mapOf(2323 to "router login", 2222 to "SSH server", 8080 to "camera", 1883 to "smart home hub")

        /** The fake doors that are really open. Another app may hold one of the ports. */
        @Volatile var listening = emptyList<Int>()

        fun on(c: Context): Set<String> = c.getSharedPreferences("app", MODE_PRIVATE).getStringSet("guards", emptySet())!!
        fun set(c: Context, tool: String, on: Boolean) {
            val was = on(c)
            c.getSharedPreferences("app", MODE_PRIVATE).edit().putStringSet("guards", if (on) was + tool else was - tool).apply()
            restore(c)
        }
        fun restore(c: Context) { if (on(c).isNotEmpty()) runCatching { c.startForegroundService(Intent(c, GuardService::class.java)) } else c.stopService(Intent(c, GuardService::class.java)) }
        private fun open(c: Context) = PendingIntent.getActivity(c, 3, Intent(c, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)

        fun planted(store: Store) = store.all("SELECT key AS name, first FROM seen WHERE kind = 'bait'")

        /** Puts a file with a tempting name into Downloads. What's inside is made up. */
        fun plant(c: Context, store: Store, kind: String): String {
            val n = (100..999).random()
            val (name, text) = when (kind) {
                "passwords" -> "passwords-old-$n.txt" to "router  admin  ${word()}\nmail    ${word()}\nbackup  ${word()}\n"
                "wallet" -> "wallet-recovery-$n.txt" to List(12) { word() }.joinToString(" ") + "\n"
                else -> "scan-passport-$n.txt" to "Document copy. Keep private.\nRef ${word()}\n"
            }
            val v = ContentValues().apply { put(MediaStore.Downloads.DISPLAY_NAME, name); put(MediaStore.Downloads.MIME_TYPE, "text/plain"); put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS) }
            val uri = c.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, v) ?: throw Cant("Android didn’t allow the file")
            c.contentResolver.openOutputStream(uri)!!.use { it.write(text.toByteArray()) }
            store.put("seen", "kind" to "bait", "key" to name, "first" to System.currentTimeMillis(), "last" to Long.MAX_VALUE, "n" to 1, "data" to uri.toString())
            set(c, "files", true)
            return name
        }

        fun unplant(c: Context, store: Store, name: String) {
            val was = store.one("SELECT data FROM seen WHERE kind = 'bait' AND key = ?", name)
            store.run("DELETE FROM seen WHERE kind = 'bait' AND key = ?", name)
            was?.let { runCatching { c.contentResolver.delete(android.net.Uri.parse(it["data"] as String), null, null) } }
            set(c, "files", planted(store).isNotEmpty())
        }
        private fun word() = List(3) { "bcdfghklmnprstvz".random().toString() + "aeiou".random() }.joinToString("") + (10..99).random()
    }
}

/** Counts who notifies, and when. It never keeps what a notification says. */
class NoticeLog : NotificationListenerService() {
    override fun onNotificationPosted(s: StatusBarNotification) {
        if (s.isOngoing || s.packageName == packageName || s.notification.flags and Notification.FLAG_GROUP_SUMMARY != 0) return
        val n = Ranking().also { r -> currentRanking.getRanking(s.key, r) }
        runCatching { Store.of(this).put("notice", "at" to s.postTime, "pkg" to s.packageName, "loud" to (n.importance >= NotificationManager.IMPORTANCE_DEFAULT)) }
    }
}
