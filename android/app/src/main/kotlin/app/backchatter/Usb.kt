package app.backchatter

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbManager
import android.os.BatteryManager
import android.os.Build
import android.provider.Settings
import android.view.InputDevice
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodCall
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** One part of a USB device, as the device describes it. */
data class Part(val cls: Int, val sub: Int, val proto: Int)

/** What a USB device's own description means. Free of Android, so it can be tested. */
object Claims {
    /** The job a part says it does, and that in plain words. */
    fun of(p: Part): Pair<String, String>? = when (p.cls) {
        1 -> "audio" to "Plays or records sound"
        2 -> when (p.sub) { 2 -> "serial" to "Exchanges text with a machine, as a serial port"; 6, 0x0c, 0x0d, 0x0e -> NET; else -> "other" to "Communicates in a way this app doesn’t know" }
        3 -> when { p.sub == 1 && p.proto == 1 -> KEYS; p.sub == 1 && p.proto == 2 -> "mouse" to "Moves the pointer and clicks"; else -> "input" to "Sends button presses, and could be a keyboard" }
        5 -> "other" to "Gives force feedback"
        6 -> "photo" to "Shares photos or files"
        7 -> "printer" to "Prints"
        8 -> "disk" to "Stores files, like a disk"
        9 -> "hub" to "Splits one port into several"
        10 -> null // The data half of a serial port or network card, which has a part of its own.
        0x0b -> "card" to "Reads smart cards, or is one"
        0x0e -> "camera" to "Sends video, like a camera"
        0x0f -> "other" to "Measures something about your body"
        0x10 -> "audio" to "Sends sound and video"
        0x11 -> "other" to "Tells which display or charging modes it has"
        0xdc -> "other" to "Offers diagnostics"
        0xe0 -> if (p.sub == 1 && p.proto == 3) NET else if (p.sub == 1) "radio" to "Adds Bluetooth or another radio" else "radio" to "Adds a radio"
        0xef -> if (p.sub == 4) NET else if (p.sub == 2) null else "other" to "Does several things"
        0xfe -> if (p.sub == 1) "update" to "Takes new firmware" else "other" to "Does something only its maker’s app knows"
        0xff -> if (p.sub == 0x42) "debug" to "Accepts debugging commands" else "other" to "Does something only its maker’s app knows"
        else -> null
    }
    private val KEYS = "keyboard" to "Types keys by itself"
    private val NET = "network" to "Is a network card, which traffic could go through"

    /** Words on a stick or cable that promise it isn't a keyboard or network card. */
    private val PLAIN = Regex("""\b(cable|charg\w*|flash|disk|drive|stick|thumb|storage|cruzer|datatraveler|udisk)\b""", RegexOption.IGNORE_CASE)

    /** Why this needs a warning: the state, and what it claims beside its plain job. Null when nothing is odd. */
    fun odd(jobs: Set<String>, name: String): Pair<String, String>? {
        val plain = "disk" in jobs || PLAIN.containsMatchIn(name)
        return when {
            plain && "keyboard" in jobs -> "stop" to "a keyboard"
            plain && "network" in jobs -> "stop" to "a network card"
            plain && "input" in jobs -> "wait" to "an input device"
            else -> null
        }
    }

    /** Names come from the device, so they may hold anything. */
    fun clean(s: String?) = s?.filter { !it.isISOControl() && Character.getType(it) != Character.FORMAT.toInt() }?.trim()?.take(64)?.ifEmpty { null }
}

/** Answers every "usb.…" question from the screens. Runs on a background thread. */
object Usb {
    fun answer(a: MainActivity, store: Store, call: MethodCall): Any? = when (call.method) {
        "usb.look" -> { a.needLab(); watch(a); look(a, store) }
        else -> error("Unknown question ${call.method}")
    }

    fun manager(c: Context): UsbManager = c.getSystemService(UsbManager::class.java)

    // ---- plugging in and out ----
    private const val ASKED = "app.backchatter.USB"
    private var watching = false
    private val answers = ConcurrentHashMap<String, CountDownLatch>()
    /** Devices looked at since they were plugged in, so that each is kept in the history once. */
    private val kept = ConcurrentHashMap.newKeySet<String>()

    /** Hears cables come and go, for as long as the app runs. */
    @Synchronized fun watch(c: Context) {
        if (watching) return
        watching = true
        ContextCompat.registerReceiver(c.applicationContext, object : BroadcastReceiver() {
            override fun onReceive(c: Context, i: Intent) {
                val d = if (Build.VERSION.SDK_INT >= 33) i.getParcelableExtra(UsbManager.EXTRA_DEVICE, UsbDevice::class.java) else @Suppress("DEPRECATION") i.getParcelableExtra(UsbManager.EXTRA_DEVICE)
                when (i.action) {
                    ASKED -> answers.values.forEach { it.countDown() }
                    UsbManager.ACTION_USB_DEVICE_DETACHED -> if (d != null) { kept -= d.deviceName; Board.unplugged(d.deviceName) }
                }
                Live.tell("usb")
            }
        }, IntentFilter().apply { addAction(ASKED); addAction(UsbManager.ACTION_USB_DEVICE_ATTACHED); addAction(UsbManager.ACTION_USB_DEVICE_DETACHED) }, ContextCompat.RECEIVER_NOT_EXPORTED)
    }

    /** Asks the owner, through Android, whether this app may use the device. Waits for the answer. */
    fun allowed(c: Context, d: UsbDevice): Boolean {
        val m = manager(c)
        if (m.hasPermission(d)) return true
        watch(c)
        val wait = answers.computeIfAbsent(d.deviceName) { CountDownLatch(1) }
        // Android adds the answer to this intent, so it has to be changeable. It names this app, so nobody else can get it.
        m.requestPermission(d, PendingIntent.getBroadcast(c, 9, Intent(ASKED).setPackage(c.packageName), PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
        wait.await(60, TimeUnit.SECONDS)
        answers.remove(d.deviceName)
        return m.hasPermission(d)
    }

    // ---- who it says it is ----
    private fun look(c: Context, store: Store): Map<String, Any?> {
        val l = manager(c).deviceList.values.sortedBy { it.deviceName }.take(16).map { describe(it) }
        for (d in l) if (kept.add(d["id"] as String)) keep(store, d)
        return mapOf("devices" to l, "power" to power(c))
    }

    private fun describe(d: UsbDevice): Map<String, Any?> {
        val parts = (listOf(Part(d.deviceClass, d.deviceSubclass, d.deviceProtocol)).filter { it.cls != 0 } + (0 until minOf(d.interfaceCount, 64)).map { d.getInterface(it).run { Part(interfaceClass, interfaceSubclass, interfaceProtocol) } }).distinct().take(24)
        val jobs = parts.mapNotNull(Claims::of).distinctBy { it.second }
        val maker = Claims.clean(d.manufacturerName); val name = Claims.clean(d.productName)
        val odd = Claims.odd(jobs.mapTo(HashSet()) { it.first }, listOfNotNull(maker, name).joinToString(" "))
        // Android took it as a keyboard already, whatever the description says.
        val typing = InputDevice.getDeviceIds().toList().mapNotNull(InputDevice::getDevice).any { it.vendorId == d.vendorId && it.productId == d.productId && it.keyboardType == InputDevice.KEYBOARD_TYPE_ALPHABETIC }
        return mapOf(
            "id" to d.deviceName, "maker" to maker, "name" to name, "version" to Claims.clean(d.version), "vid" to "%04x".format(d.vendorId), "pid" to "%04x".format(d.productId),
            "board" to Ch343.fits(d), "typing" to typing, "state" to odd?.first, "also" to odd?.second,
            "jobs" to jobs.map { mapOf("job" to it.first, "words" to it.second) },
            "parts" to parts.map { p -> mapOf("hex" to "%02x %02x %02x".format(p.cls, p.sub, p.proto), "job" to Claims.of(p)?.first) },
        )
    }

    private fun keep(store: Store, d: Map<String, Any?>) {
        val name = (d["name"] ?: d["maker"] ?: "Device ${d["vid"]}:${d["pid"]}") as String
        val odd = d["also"] as String?
        Tools.save(store, "usb", Outcome(
            (d["state"] ?: "ok") as String, if (odd == null) name else "$name also claims to be $odd", d - "id",
            if (odd == null) emptyList() else listOf(Finding(
                "usb:${d["vid"]}:${d["pid"]}:$odd", d["state"] as String, "A USB device also claims to be $odd",
                "$name looks like a stick or a cable, but tells the phone it is also $odd." + when (odd) { "a network card" -> " It could send this phone’s traffic through itself."; else -> " It could type commands by itself." },
                "Pull it out, and don’t plug it into a computer. If you know it does both jobs, accept this.",
            )),
        ))
    }

    // ---- power and data ----
    private fun power(c: Context): Map<String, Any?> {
        val b = c.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED)) ?: return emptyMap()
        val bm = c.getSystemService(BatteryManager::class.java)
        val now = bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CURRENT_NOW).takeIf { it != Int.MIN_VALUE && it != 0 }
            // Microamps by the rules, though some phones answer in milliamps.
            ?.let { kotlin.math.abs(it) }?.let { if (it < 15_000) it else it / 1000 }
        // Android keeps the last state of the port in this broadcast, for any app to read.
        val u = c.registerReceiver(null, IntentFilter("android.hardware.usb.action.USB_STATE"))
        fun on(k: String) = u?.getBooleanExtra(k, false) == true
        return mapOf(
            "from" to when (b.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0)) { 0 -> "none"; BatteryManager.BATTERY_PLUGGED_AC -> "charger"; BatteryManager.BATTERY_PLUGGED_USB -> "usb"; BatteryManager.BATTERY_PLUGGED_WIRELESS -> "wireless"; else -> "dock" },
            "charging" to (b.getIntExtra(BatteryManager.EXTRA_STATUS, 0) == BatteryManager.BATTERY_STATUS_CHARGING), "level" to bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY).takeIf { it in 0..100 },
            "mv" to b.getIntExtra(BatteryManager.EXTRA_VOLTAGE, 0).takeIf { it > 0 }, "ma" to now, "temp" to b.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, Int.MIN_VALUE).takeIf { it != Int.MIN_VALUE }?.let { it / 10.0 },
            "debug" to (Settings.Global.getInt(c.contentResolver, Settings.Global.ADB_ENABLED, 0) == 1), "wireless" to (Settings.Global.getInt(c.contentResolver, "adb_wifi_enabled", 0) == 1),
            "known" to (u != null), "computer" to on("configured"),
            "uses" to listOf("mtp" to "files", "ptp" to "photos", "rndis" to "internet sharing", "ncm" to "internet sharing", "midi" to "music data", "adb" to "debugging").filter { on(it.first) }.map { it.second }.distinct(),
        )
    }
}
