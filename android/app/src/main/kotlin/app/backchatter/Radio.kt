package app.backchatter

import android.annotation.SuppressLint
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothManager
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.location.GnssNavigationMessage
import android.location.GnssStatus
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiInfo
import android.net.wifi.WifiManager
import android.net.wifi.rtt.RangingRequest
import android.net.wifi.rtt.RangingResult
import android.net.wifi.rtt.RangingResultCallback
import android.net.wifi.rtt.WifiRttManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Base64
import android.telephony.CellIdentityNr
import android.telephony.CellInfo
import android.telephony.CellInfoGsm
import android.telephony.CellInfoLte
import android.telephony.CellInfoNr
import android.telephony.CellInfoWcdma
import android.telephony.CellSignalStrengthGsm
import android.telephony.CellSignalStrengthLte
import android.telephony.CellSignalStrengthNr
import android.telephony.CellSignalStrengthWcdma
import android.telephony.SignalStrength
import android.telephony.SubscriptionManager
import android.telephony.TelephonyCallback
import android.telephony.TelephonyDisplayInfo
import android.telephony.TelephonyManager
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sqrt

/** Listens to what is in the air. It never sends, jams or joins anything. */
@SuppressLint("MissingPermission")
object Radio {
    private fun clean(s: String?) = s?.filter { !it.isISOControl() }?.take(60)
    /** When this app last asked for each kind of scan. Android counts them over all runs. */
    private val asked = HashMap<String, List<Long>>()
    private fun asks(what: String) = synchronized(asked) { asked[what].orEmpty() }
    private fun ask(what: String) = synchronized(asked) { asked[what] = (asks(what) + SystemClock.elapsedRealtime()).takeLast(8) }

    // ---- Wi-Fi ----

    private fun security(caps: String) = when {
        "WEP" in caps -> "WEP"
        "SAE" in caps && "PSK" in caps.replace("SAE", "") -> "WPA2/WPA3"
        "SAE" in caps -> "WPA3"
        "EAP" in caps -> "Enterprise"
        "OWE" in caps -> "Enhanced open"
        "RSN" in caps || "WPA2" in caps -> "WPA2"
        "WPA" in caps -> "WPA"
        else -> "Open"
    }

    private fun channel(mhz: Int) = when (mhz) { 2484 -> 14; in 2400..2500 -> (mhz - 2407) / 5; in 4900..5895 -> (mhz - 5000) / 5; in 5925..7125 -> (mhz - 5950) / 5; else -> 0 }

    private val OPEN = setOf("Open", "WEP")

    /** Networks without protection that carry the name of a protected one, and what gave them away. */
    private fun copies(nets: Collection<Map<String, Any?>>, store: Store): Map<String, String> {
        // Enhanced open often sits next to a plain open twin of the same network. That pair is normal.
        val locked = { s: Any? -> s !in OPEN && s != "Enhanced open" }
        val out = HashMap<String, String>()
        nets.groupBy { it["ssid"] as String }.filter { it.key.isNotEmpty() }.forEach { (name, l) ->
            val weak = l.filter { it["security"] in OPEN }
            val strong = l.firstOrNull { locked(it["security"]) }
            if (weak.isNotEmpty() && strong != null) weak.forEach { out[it["bssid"] as String] = "Another $name here uses ${strong["security"]}" }
            // The same name was locked on an earlier day.
            else if (weak.isNotEmpty()) store.all("SELECT data FROM seen WHERE kind = 'wifi' AND json_extract(data, '$.ssid') = ?", name).map { org.json.JSONObject(it["data"] as String).optString("security") }.firstOrNull { it.isNotEmpty() && locked(it) }
                ?.let { s -> weak.forEach { out[it["bssid"] as String] = "$name used $s before" } }
        }
        return out
    }

    /**
     * Measured distance in metres to access points that support Wi-Fi RTT (802.11mc), by bssid. The phone times a
     * round trip to each. Only those that answer come back. Empty where the phone or the access point can't do it.
     */
    private fun range(rtt: WifiRttManager, aps: List<android.net.wifi.ScanResult>): Map<String, Double> {
        if (aps.isEmpty() || !rtt.isAvailable) return emptyMap()
        val out = HashMap<String, Double>()
        val done = CountDownLatch(1)
        runCatching {
            rtt.startRanging(RangingRequest.Builder().apply { aps.take(RangingRequest.getMaxPeers()).forEach { addAccessPoint(it) } }.build(), { it.run() }, object : RangingResultCallback() {
                override fun onRangingFailure(code: Int) { done.countDown() }
                override fun onRangingResults(results: List<RangingResult>) {
                    for (r in results) if (r.status == RangingResult.STATUS_SUCCESS && r.distanceMm in 1..500_000) out[r.macAddress.toString()] = r.distanceMm / 1000.0
                    done.countDown()
                }
            })
            done.await(3, TimeUnit.SECONDS)
        }
        return out
    }

    /** Shows what Android still knows at once, then asks for a new scan as often as Android allows, until stopped. */
    fun wifi(c: Context, store: Store, job: Job): Outcome {
        val wm = c.applicationContext.getSystemService(WifiManager::class.java) ?: throw Cant("This phone has no Wi-Fi")
        if (!wm.isWifiEnabled && !wm.isScanAlwaysAvailable) throw Cant("Turn on Wi-Fi first")
        if (!c.getSystemService(LocationManager::class.java).isLocationEnabled) throw Cant("Android only lists networks while Location is on")
        val cm = c.getSystemService(ConnectivityManager::class.java)
        val arrived = AtomicBoolean(); val answered = AtomicBoolean(); var fresh = false
        // Also hears scans that Android or another app started.
        val r = object : BroadcastReceiver() { override fun onReceive(c: Context, i: Intent) { answered.set(true); if (i.getBooleanExtra(WifiManager.EXTRA_RESULTS_UPDATED, false)) arrived.set(true) } }
        var using: String? = null; var strength = 0
        fun on(i: WifiInfo?) { using = i?.bssid?.takeIf { it != "02:00:00:00:00:00" }; strength = i?.rssi ?: 0 }
        val link = object : ConnectivityManager.NetworkCallback(FLAG_INCLUDE_LOCATION_INFO) {
            override fun onCapabilitiesChanged(n: Network, k: NetworkCapabilities) { (k.transportInfo as? WifiInfo)?.let(::on) }
            override fun onLost(n: Network) = on(null)
        }
        val nets = LinkedHashMap<String, Map<String, Any?>>(); val copies = HashMap<String, String>()
        var scanned = 0L; var placed = 0L
        val spot = Spot(c)
        // Wi-Fi RTT measures a real distance, but only where the phone has the hardware and the access point answers.
        val rtt = if (c.packageManager.hasSystemFeature(PackageManager.FEATURE_WIFI_RTT)) c.applicationContext.getSystemService(WifiRttManager::class.java) else null
        val ranged = ConcurrentHashMap<String, Double>(); var responders: List<android.net.wifi.ScanResult> = emptyList()
        fun take() {
            val now = System.currentTimeMillis(); val up = SystemClock.elapsedRealtime()
            @Suppress("DEPRECATION") val raw = runCatching { wm.scanResults }.getOrNull().orEmpty()
            if (rtt != null) responders = raw.filter { it.is80211mcResponder() }
            val l = raw.map {
                mapOf("ssid" to (clean(it.SSID) ?: ""), "bssid" to it.BSSID, "level" to it.level, "channel" to channel(it.frequency), "band" to if (it.frequency < 3000) "2.4 GHz" else if (it.frequency < 5925) "5 GHz" else "6 GHz", "security" to security(it.capabilities ?: ""), "seen" to now - (up - it.timestamp / 1000).coerceAtLeast(0)) +
                    Beacon.read(it.informationElements.orEmpty().map { e -> e.id to e.bytes.let { b -> ByteArray(b.remaining()).also(b.duplicate()::get) } })
            }
            if (l.isEmpty()) return
            val first = l.filter { it["bssid"] !in nets }
            l.forEach { nets[it["bssid"] as String] = it }
            scanned = nets.values.maxOf { it["seen"] as Long }
            // Looked up before anything is stored, or a copy would hide what its network used before.
            if (first.isNotEmpty()) copies += copies(nets.values, store)
            val again = now - placed > 60_000
            if (again) placed = now
            store.transact { for (n in l) {
                val key = n["bssid"] as String
                if (n in first) Tools.saw(store, "wifi", key, now, spot.at, n["level"] as Int, mapOf("ssid" to n["ssid"], "channel" to n["channel"], "band" to n["band"], "security" to n["security"]))
                else if (again && scanned - (n["seen"] as Long) < 10_000) Tools.place(store, "wifi", key, now, spot.at, n["level"] as Int)
            } }
            nets.values.filter { it["bssid"] in copies }.forEach { job.find(store, Finding("wifi:${it["bssid"]}", "stop", "A copy of ${it["ssid"]} without protection", "${copies[it["bssid"]]}. This one, ${it["bssid"]}, is ${(it["security"] as String).lowercase()}.", "Stay on mobile data here, and don’t join ${it["ssid"]}.")) }
        }
        fun gone(n: Map<String, Any?>) = scanned - (n["seen"] as Long) > 10_000
        fun list() = nets.values.map { n -> val mine = n["bssid"] == using; n + mapOf("using" to mine, "copy" to copies[n["bssid"]], "gone" to (!mine && gone(n))) + (ranged[n["bssid"]]?.let { mapOf("rtt" to it) } ?: emptyMap()) + if (mine && strength in -126..-1) mapOf("level" to strength) else emptyMap() }.sortedByDescending { it["level"] as Int }
        c.registerReceiver(r, IntentFilter(WifiManager.SCAN_RESULTS_AVAILABLE_ACTION))
        try {
            runCatching { cm.registerNetworkCallback(NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI).build(), link) }
            take()
            var since = 0L; var hold = 0L; var beat = 0L; var rangedAt = 0L
            while (job.rest(200)) {
                val t = SystemClock.elapsedRealtime()
                // Measure the access points that allow it, now and then, while on the screen. It's slow, so not every round.
                if (rtt != null && responders.isNotEmpty() && t - rangedAt > 30_000 && !job.away) { rangedAt = t; val m = range(rtt, responders); ranged.clear(); ranged.putAll(m) }
                val limited = wm.isScanThrottleEnabled
                // The second scan comes soon, so that a short look is a good one too.
                fun next() = asks("wifi").let { l -> maxOf(hold, if (limited) Pace.next(l, t, 4, 121_000, if (l.count { t - it < 121_000 } < 2) 10_000 else 30_000) else Pace.next(l, t, 1000, 121_000, 4_000)) }
                if (answered.getAndSet(false)) since = 0
                if (arrived.getAndSet(false)) { fresh = true; take(); beat = 0 }
                // An answer that never comes must not stop the next question.
                if (since > 0 && t - since > 15_000) since = 0
                @Suppress("DEPRECATION") if (since == 0L && t >= next() && !job.away) { if (wm.startScan()) { ask("wifi"); since = t } else hold = t + 10_000; beat = 0 }
                if (t - beat >= 1000) {
                    beat = t
                    // Android tells of a changed strength only now and then. This asks it every second.
                    @Suppress("DEPRECATION") runCatching { on(wm.connectionInfo) }
                    val out = list(); val now = System.currentTimeMillis()
                    job.say(mapOf("nets" to out.take(120), "n" to out.count { it["gone"] == false }, "scanned" to scanned, "scanning" to (since > 0), "next" to now + next() - t, "limited" to limited))
                }
            }
        } finally { c.unregisterReceiver(r); runCatching { cm.unregisterNetworkCallback(link) }; spot.close() }
        val all = list().take(400)
        all.filter { it["using"] == true && it["security"] in OPEN && it["bssid"] !in copies }.forEach {
            job.find(store, Finding("wifi:use:${it["bssid"]}", "wait", "You’re on a Wi-Fi without protection", "${it["ssid"]} is ${(it["security"] as String).lowercase()}. Anyone near can read what isn’t encrypted.", "Use mobile data for anything private."))
        }
        val n = all.size; val bad = copies.size
        return Outcome(
            if (bad > 0) "stop" else if (job.findings.isNotEmpty()) "wait" else "ok", if (bad == 1) "1 copycat network" else if (bad > 0) "$bad copycat networks" else if (n == 1) "1 network, no copycats" else "$n networks, no copycats",
            mapOf("nets" to all, "old" to !fresh, "scanned" to scanned), job.findings.values.toList(),
        )
    }

    // ---- Bluetooth ----

    private val APPLE = mapOf(0x02 to "iBeacon", 0x07 to "AirPods", 0x09 to "Apple TV or speaker", 0x0c to "Apple device", 0x10 to "Apple device", 0x0f to "Apple device", 0x12 to "Find My tag")

    /** The short number of a standard service. A maker's own long one has none. */
    private fun short(u: java.util.UUID) = u.toString().let { if (it.startsWith("0000") && it.endsWith("-0000-1000-8000-00805f9b34fb")) it.substring(4, 8) else "" }
    private fun metres(level: Int) = (10.0.pow((-59 - level) / 25.0) * 10).roundToInt() / 10.0

    private fun kind(r: ScanResult): Pair<String, Boolean> {
        val rec = r.scanRecord ?: return "Unknown device" to false
        val data = rec.serviceData.orEmpty().mapKeys { short(it.key.uuid) }
        val ids = rec.serviceUuids.orEmpty().map { short(it.uuid) } + data.keys
        rec.getManufacturerSpecificData(0x004c)?.let { a ->
            // A long Find My message means the tag is away from its owner.
            if (a.isNotEmpty()) { val t = a[0].toInt() and 255; return (APPLE[t] ?: "Apple device") to (t == 0x12 && a.size >= 25) }
        }
        return when {
            "fcb2" in ids -> "Tracking tag" to true
            "fd5a" in ids -> "Samsung SmartTag" to true
            "feed" in ids || "feec" in ids -> "Tile tag" to true
            "fe33" in ids -> "Chipolo tag" to true
            data["feaa"]?.firstOrNull()?.toInt()?.and(0xf0) == 0x40 -> "Google Find Hub tag" to true
            "180d" in ids -> "Heart rate sensor" to false
            "1812" in ids -> "Keyboard, mouse or remote" to false
            "fe2c" in ids || "184e" in ids -> "Headphones" to false
            "feaa" in ids -> "Shop beacon" to false
            else -> (when (r.device.bluetoothClass?.majorDeviceClass) { 0x0100 -> "Computer"; 0x0200 -> "Phone"; 0x0400 -> "Audio device"; 0x0700 -> "Watch or wearable"; else -> "Unknown device" }) to false
        }
    }

    /** One device, over the whole scan. */
    private class Heard(val key: String, rssi: Int, val first: Long) {
        @Volatile var level = rssi.toDouble(); @Volatile var last = first
        @Volatile var kind = "Unknown device"; @Volatile var tag = false; @Volatile var name: String? = null
        @Volatile var follows = false; @Volatile var places = 0; @Volatile var since: Any? = null
        var marked = 0L; var kept = false
        // What the last advertisement carried, for the record that leaves the phone.
        @Volatile var rssi = rssi; @Volatile var company: Int? = null; @Volatile var tx: Int? = null
        @Volatile var raw: String? = null; @Volatile var fields: String? = null; @Volatile var unknown: String? = null
        @Volatile var own = false
        // When a ble_seen record was last written, and a print of what it held, so a change starts a new one.
        var recAt = 0L; var recFp: String? = null
        fun fp() = "$raw|$kind|$name|$tag|$own|$company|$tx|$fields"
        fun row(now: Long) = mapOf("key" to key, "kind" to kind, "name" to name, "tag" to tag, "level" to level.roundToInt(), "metres" to metres(level.roundToInt()), "follows" to follows, "places" to places, "since" to since, "seen" to last, "gone" to (now - last > 15_000))
    }

    /** What a record that leaves the phone says about one device. Only the parts that are set go out. */
    private fun body(h: Heard, at: Long) = mapOf(
        "address" to h.key, "name" to h.name, "dbm" to h.rssi, "tx" to h.tx, "company" to h.company,
        "type" to h.kind, "own" to h.own, "tag" to (if (h.tag) h.kind else null),
        "raw" to h.raw, "fields" to h.fields?.let { runCatching { org.json.JSONObject(it) }.getOrNull() },
        "unknown" to h.unknown?.let { runCatching { org.json.JSONArray(it) }.getOrNull() },
        "at" to at, // the place goes beside the body, where it is rounded if the owner asked
    )

    /**
     * The server id of one BLE reading: its own record, not a running one. Salted per device (the pairing salt), and
     * unique per reading through the time and the fingerprint of what the advertisement carried, so two sightings of one
     * device differ and two phones never collide. The server groups the readings by their `address`. No `rev`.
     */
    internal fun bleId(at: Long, salt: String, address: String, fingerprint: String) =
        Envelope.uuid(at, salt, "ble:$address$fingerprint")

    /** Writes a ble_seen row and sends the record, both kept one day. [c] null skips sending (tests). */
    private fun record(c: Context?, store: Store, h: Heard, at: Long, place: Location?) {
        val b = body(h, at)
        store.put(
            "ble_seen", "address" to h.key, "name" to h.name, "dbm" to h.rssi, "tx" to h.tx, "company" to h.company,
            "type" to h.kind, "own" to (if (h.own) 1 else 0), "tag" to (if (h.tag) h.kind else null), "raw" to h.raw,
            "fields" to h.fields, "unknown" to h.unknown, "place" to place?.let { org.json.JSONObject(mapOf("lat" to it.latitude, "lon" to it.longitude, "accuracy" to it.accuracy.toDouble())).toString() }, "at" to at,
        )
        if (c != null) runCatching {
            // No rev: the server accepts rev only up to 2^31, and epoch ms is larger. Each reading is its own record.
            val salt = Link.prefs(c).getString("salt", "") ?: ""
            Emit.record(c, store, "ble", "ble.seen", bleId(at, salt, h.key, h.fp()), at, b, place = place?.let { mapOf("lat" to it.latitude, "lon" to it.longitude) })
        }
    }

    /** Reads the whole advertisement onto [h]: the raw bytes, maker, power, and whatever the published formats explain. */
    private fun decode(r: ScanResult, h: Heard) {
        val rec = r.scanRecord ?: return
        val m = rec.manufacturerSpecificData ?: android.util.SparseArray()
        val mf = HashMap<Int, ByteArray>(); for (i in 0 until m.size()) m.valueAt(i)?.let { mf[m.keyAt(i)] = it }
        val sd = rec.serviceData.orEmpty().entries.associate { short(it.key.uuid) to it.value }.filterKeys { it.isNotEmpty() }
        val ids = rec.serviceUuids.orEmpty().map { short(it.uuid) }.filter { it.isNotEmpty() }
        h.company = if (m.size() > 0) m.keyAt(0) else null
        h.tx = r.txPower.takeIf { it != ScanResult.TX_POWER_NOT_PRESENT } ?: rec.txPowerLevel.takeIf { it != Int.MIN_VALUE }
        h.raw = rec.bytes?.let { Base64.encodeToString(it, Base64.NO_WRAP) }
        val d = Advert.read(mf, sd, ids)
        h.fields = if (d.fields.isNotEmpty()) Tools.json(d.fields).toString() else null
        h.unknown = if (d.unknown.isNotEmpty()) Tools.json(d.unknown).toString() else null
    }

    private fun devType(t: Int) = when (t) { BluetoothDevice.DEVICE_TYPE_CLASSIC -> "classic"; BluetoothDevice.DEVICE_TYPE_LE -> "le"; BluetoothDevice.DEVICE_TYPE_DUAL -> "dual"; else -> "unknown" }
    private fun ownKind(dev: BluetoothDevice) = when (dev.bluetoothClass?.majorDeviceClass) { 0x0100 -> "Computer"; 0x0200 -> "Phone"; 0x0400 -> "Audio device"; 0x0700 -> "Watch or wearable"; 0x0500 -> "Keyboard, mouse or remote"; else -> "Paired device" }
    /** The battery level Android shows for a paired device, where it has it. Read only, never by connecting. */
    private fun battery(dev: BluetoothDevice) = runCatching { dev.javaClass.getMethod("getBatteryLevel").invoke(dev) as Int }.getOrNull()?.takeIf { it in 0..100 }

    /** Records a connect or disconnect of one of the owner's own paired devices, with what Android already knows of it. */
    private fun ownEvent(c: Context, store: Store, seen: Map<String, Heard>, at: Location?, dev: BluetoothDevice, event: String) {
        val now = System.currentTimeMillis()
        val h = Heard(dev.address, seen[dev.address]?.level?.roundToInt() ?: 0, now)
        h.own = true; h.name = runCatching { clean(dev.name) }.getOrNull()
        h.kind = runCatching { ownKind(dev) }.getOrDefault("Paired device")
        h.fields = Tools.json(mapOf("event" to event, "bond" to "paired", "device_type" to runCatching { devType(dev.type) }.getOrDefault("unknown"),
            "services" to runCatching { dev.uuids?.take(32)?.map { it.uuid.toString() } }.getOrNull(), "battery" to battery(dev))).toString()
        record(c, store, h, now, at)
    }

    /** Listens until stopped. Every device shows up the moment it's first heard, and its strength follows along. */
    fun ble(c: Context, store: Store, job: Job): Outcome {
        val a = c.getSystemService(BluetoothManager::class.java)?.adapter ?: throw Cant("This phone has no Bluetooth")
        if (!a.isEnabled) throw Cant("Turn on Bluetooth first")
        val heard = ConcurrentHashMap<String, Heard>()
        val failed = java.util.concurrent.atomic.AtomicInteger(); val fresh = AtomicBoolean()
        val cb = object : ScanCallback() {
            override fun onScanResult(t: Int, r: ScanResult) {
                if (r.rssi !in -126..20) return
                val now = System.currentTimeMillis()
                // A crowd that changes addresses all the time must not fill the memory.
                val h = heard[r.device.address] ?: if (heard.size >= 3000) return else Heard(r.device.address, r.rssi, now).also { heard[it.key] = it; fresh.set(true) }
                h.level = Pace.smooth(h.level, r.rssi, now - h.last); h.last = now; h.rssi = r.rssi
                val (kind, tag) = kind(r)
                if (tag || !h.tag && kind != "Unknown device") h.kind = kind
                if (tag && !h.tag) { h.tag = true; fresh.set(true) }
                clean(r.scanRecord?.deviceName)?.ifBlank { null }?.let { h.name = it }
                runCatching { decode(r, h) }
            }
            override fun onScanFailed(code: Int) { failed.set(code) }
        }
        val spot = Spot(c)
        val time = java.text.DateFormat.getTimeInstance(java.text.DateFormat.SHORT)
        /** Keeps new devices, and looks for each tag whether it was with the owner in several places. */
        fun keep(now: Long, all: Boolean) {
            // A place found a moment later is worth the wait.
            val l = heard.values.filter { h -> (!h.kept && (all || spot.at != null || now - h.first > 10_000)) || h.tag && h.kept && now - h.marked > 30_000 && now - h.last < 30_000 }
            if (l.isNotEmpty()) store.transact { for (h in l) {
                if (!h.kept) { h.kept = true; Tools.saw(store, "ble", h.key, now, spot.at, h.level.roundToInt(), mapOf("kind" to h.kind, "name" to h.name, "tag" to h.tag, "tx" to h.tx)) } else Tools.place(store, "ble", h.key, now, spot.at, h.level.roundToInt())
                if (!h.tag) continue
                h.marked = now
                val been = store.all("SELECT at, lat, lon FROM place WHERE kind = 'ble' AND key = ? ORDER BY at", h.key)
                h.places = spots(been).size; h.since = been.firstOrNull()?.get("at")
                h.follows = h.places >= 2 && (been.last()["at"] as Long) - (been.first()["at"] as Long) > 20 * 60_000
            } }
            heard.values.filter { it.follows }.forEach { h ->
                job.find(store, Finding("ble:${h.key}", "stop", "A tag was near you in ${h.places} places", "${h.kind}, first noticed ${time.format(h.since)}.", "Look in your bag, coat and car. If it isn’t yours, take out its battery, and ask the police if you feel unsafe."))
            }
        }
        /** Writes a ble_seen record for each device whose advertisement changed, or once a minute while it's still heard. */
        fun records(now: Long) {
            val due = heard.values.asSequence().filter { it.raw != null || it.fields != null }
                .filter { (it.fp() != it.recFp && now - it.recAt >= 3000) || now - it.recAt >= 60_000 }.take(80).toList()
            if (due.isNotEmpty()) store.transact { for (h in due) { record(c, store, h, now, spot.at); h.recAt = now; h.recFp = h.fp() } }
        }
        // The owner's own paired devices: when they connect or drop, what Android reports, never by connecting ourselves.
        val acl = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context, i: Intent) {
                @Suppress("DEPRECATION") val dev = i.getParcelableExtra<BluetoothDevice>(BluetoothDevice.EXTRA_DEVICE) ?: return
                if (runCatching { dev.bondState == BluetoothDevice.BOND_BONDED }.getOrDefault(false))
                    runCatching { ownEvent(c, store, heard, spot.at, dev, if (i.action == BluetoothDevice.ACTION_ACL_CONNECTED) "connected" else "disconnected") }
            }
        }
        c.registerReceiver(acl, IntentFilter().apply { addAction(BluetoothDevice.ACTION_ACL_CONNECTED); addAction(BluetoothDevice.ACTION_ACL_DISCONNECTED) })
        var begun = 0L
        try {
            var beat = 0L; var recBeat = 0L
            do {
                val t = SystemClock.elapsedRealtime(); val now = System.currentTimeMillis()
                val s = a.bluetoothLeScanner
                if (!a.isEnabled || s == null) { job.end("It ended because Bluetooth was turned off"); break }
                // Android quietly turns down a scan that runs for long, so it starts again in time. More than 5 starts in 30 seconds and Android goes silent.
                if ((begun == 0L || t - begun > 9 * 60_000) && Pace.next(asks("ble"), t, 4, 31_000, 0) <= t) {
                    if (begun > 0) runCatching { s.stopScan(cb) }
                    ask("ble"); begun = t
                    s.startScan(null, ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build(), cb)
                }
                if (failed.get() != 0) { if (heard.isEmpty()) throw Cant("Android didn’t start the Bluetooth search"); job.end("It ended because Android stopped the Bluetooth search"); break }
                if (fresh.getAndSet(false) || t - beat >= 500) {
                    beat = t
                    keep(now, false)
                    if (t - recBeat >= 2000) { recBeat = t; records(now) }
                    // Devices that went away fade first. After 2 minutes they leave the live list, and stay in the result.
                    val l = heard.values.filter { it.tag || now - it.last < 120_000 }.sortedByDescending { it.level }
                    job.say(mapOf("n" to heard.values.count { now - it.last < 15_000 }, "all" to heard.size, "devices" to (l.filter { it.tag } + l.filter { !it.tag }).take(80).map { it.row(now) }))
                }
            } while (job.rest(250))
        } finally { runCatching { c.unregisterReceiver(acl) }; runCatching { a.bluetoothLeScanner?.stopScan(cb) } }
        val now = System.currentTimeMillis()
        // A last record for anything whose latest advertisement was never written.
        try { keep(now, true); store.transact { for (h in heard.values) if ((h.raw != null || h.fields != null) && h.fp() != h.recFp) { record(c, store, h, now, spot.at); h.recFp = h.fp() } } } finally { spot.close() }
        val out = heard.values.sortedByDescending { it.level }.let { l -> l.filter { it.tag } + l.filter { !it.tag } }
        val tags = out.count { it.tag }; val found = job.findings.values.toList()
        return Outcome(
            if (found.isNotEmpty()) "stop" else "ok",
            if (found.isNotEmpty()) (if (found.size == 1) "1 tag follows you" else "${found.size} tags follow you") else "${out.size} near" + if (tags > 0) ", $tags tag${if (tags == 1) "" else "s"}" else ", no tags",
            mapOf("devices" to out.take(400).map { it.row(now) }, "located" to (spot.at != null)), found,
        )
    }

    /** Places more than 300 metres apart. */
    private fun spots(l: List<Map<String, Any?>>): List<Pair<Double, Double>> {
        val out = ArrayList<Pair<Double, Double>>()
        for (p in l) {
            val la = p["lat"] as Double; val lo = p["lon"] as Double
            val d = FloatArray(1)
            if (out.none { Location.distanceBetween(it.first, it.second, la, lo, d); d[0] < 300 }) out += la to lo
        }
        return out
    }

    // ---- Cell towers ----

    /** One SIM's own line to the radio. Android answers each only for the towers its SIM hears. */
    private class Sim(val n: Int?, val tm: TelephonyManager)
    private fun sims(c: Context): List<Sim> {
        val tm = c.getSystemService(TelephonyManager::class.java) ?: throw Cant("This phone has no mobile radio")
        val l = runCatching { c.getSystemService(SubscriptionManager::class.java)?.activeSubscriptionInfoList }.getOrNull().orEmpty()
        // With one SIM the plain way is the same, and works without knowing its number. The one for data comes first.
        return if (l.size < 2) listOf(Sim(null, tm)) else l.sortedBy { if (it.subscriptionId == SubscriptionManager.getDefaultDataSubscriptionId()) 0 else 1 }.map { Sim(it.simSlotIndex + 1, tm.createForSubscriptionId(it.subscriptionId)) }
    }

    fun cells(c: Context): List<Map<String, Any?>> {
        val sims = sims(c); val got = arrayOfNulls<List<CellInfo>>(sims.size); val done = CountDownLatch(sims.size)
        sims.forEachIndexed { i, s ->
            runCatching { s.tm.requestCellInfoUpdate({ it.run() }, object : TelephonyManager.CellInfoCallback() {
                override fun onCellInfo(l: MutableList<CellInfo>) { got[i] = l; done.countDown() }
                override fun onError(code: Int, e: Throwable?) { done.countDown() }
            }) }.onFailure { if (it is SecurityException) throw it; done.countDown() }
        }
        done.await(10, TimeUnit.SECONDS)
        return Towers.merge(sims.indices.flatMap { i -> read(got[i] ?: sims[i].tm.allCellInfo.orEmpty(), sims[i].n) })
    }

    /** The tower in use first, when Android says which one leads. */
    private fun read(l: List<CellInfo>, sim: Int? = null): List<Map<String, Any?>> {
        fun n(v: Int) = v.takeIf { it != CellInfo.UNAVAILABLE }
        // -140 stands for no strength given.
        fun dbm(v: Int) = if (v in -140..-20) v else -140
        return l.sortedBy { if (it.cellConnectionStatus == CellInfo.CONNECTION_PRIMARY_SERVING) 0 else 1 }.mapNotNull { i ->
            val own = i.isRegistered
            when (i) {
                is CellInfoLte -> i.cellIdentity.let { mapOf("gen" to "4G", "own" to own, "mcc" to it.mccString, "mnc" to it.mncString, "area" to n(it.tac), "cell" to n(it.ci)?.toLong(), "code" to n(it.pci), "channel" to n(it.earfcn), "band" to it.bands.firstOrNull(), "operator" to it.operatorAlphaLong?.toString(), "level" to dbm(i.cellSignalStrength.dbm), "ta" to n(i.cellSignalStrength.timingAdvance)) }
                is CellInfoNr -> (i.cellIdentity as CellIdentityNr).let { mapOf("gen" to "5G", "own" to own, "mcc" to it.mccString, "mnc" to it.mncString, "area" to n(it.tac), "cell" to it.nci.takeIf { x -> x != CellInfo.UNAVAILABLE_LONG }, "code" to n(it.pci), "channel" to n(it.nrarfcn), "band" to it.bands.firstOrNull(), "operator" to it.operatorAlphaLong?.toString(), "level" to dbm((i.cellSignalStrength as CellSignalStrengthNr).dbm)) +
                    // 5G counts in steps of another length, so it has a name of its own and isn't taken for 4G's.
                    if (Build.VERSION.SDK_INT >= 34) mapOf("nta" to n((i.cellSignalStrength as CellSignalStrengthNr).timingAdvanceMicros)?.takeIf { x -> x in 0..3846 }) else emptyMap() }
                is CellInfoWcdma -> i.cellIdentity.let { mapOf("gen" to "3G", "own" to own, "mcc" to it.mccString, "mnc" to it.mncString, "area" to n(it.lac), "cell" to n(it.cid)?.toLong(), "code" to n(it.psc), "channel" to n(it.uarfcn), "band" to null, "operator" to it.operatorAlphaLong?.toString(), "level" to dbm(i.cellSignalStrength.dbm)) }
                is CellInfoGsm -> i.cellIdentity.let { mapOf("gen" to "2G", "own" to own, "mcc" to it.mccString, "mnc" to it.mncString, "area" to n(it.lac), "cell" to n(it.cid)?.toLong(), "code" to n(it.bsic), "channel" to n(it.arfcn), "band" to null, "operator" to it.operatorAlphaLong?.toString(), "level" to dbm(i.cellSignalStrength.dbm), "ta" to n(i.cellSignalStrength.timingAdvance)) }
                else -> null
            }?.let { if (sim == null) it else it + ("sim" to sim) }
        }
    }

    private fun key(t: Map<String, Any?>) = Towers.key(t)
    /** Neighbours rarely give their number. Their channel and code tell them apart just as well here. */
    private fun id(t: Map<String, Any?>) = Towers.id(t)

    /** What speaks against the tower in use, going by its behaviour and by the ones met here before. */
    private fun weigh(store: Store, l: List<Map<String, Any?>>, now: Long, at: Location?) = l.map { t ->
        val k = key(t)
        val signs = ArrayList<String>()
        if (t["own"] == true) {
            if (t["gen"] == "2G") signs += "It uses 2G, where the phone can’t check who it talks to"
            if (l.none { it !== t && it["gen"] == t["gen"] }) signs += "It names no neighbours"
            if (t["mcc"] == "001" || t["mcc"] == "999") signs += "It uses a test network number"
            if (k != null && at != null) {
                val here = store.all("SELECT DISTINCT p.key FROM place p WHERE p.kind = 'cell' AND p.at < ? AND ABS(p.lat - ?) < 0.01 AND ABS(p.lon - ?) < 0.01", now - 86_400_000, at.latitude, at.longitude).map { it["key"] as String }
                if (here.size >= 5) {
                    if (k !in here) signs += "New here, where you have seen ${here.size} others"
                    if (here.none { it.startsWith("${t["mcc"]}-${t["mnc"]}-${t["area"]}-") }) signs += "Its area code is new here"
                }
            }
        }
        t + mapOf("id" to id(t), "signs" to signs, "odd" to (signs.size >= 3 || "It uses a test network number" in signs))
    }

    private fun odd(t: Map<String, Any?>) = Finding("cell:${key(t)}", "stop", "Tower ${t["cell"]} looks odd", (t["signs"] as List<*>).joinToString(". ") + ".", "Turn off 2G in Android’s SIM settings. If it stays, use Wi-Fi calling or move away.")
    private fun keep(store: Store, t: Map<String, Any?>, now: Long, at: Location?, again: Boolean = false) = Towers.saw(Link.dbOf(store), t, now, at?.latitude, at?.longitude, again)

    /** What changed between two towers in use, in words, and how serious it is. Null when it's the same one. */
    internal fun move(was: Map<String, Any?>?, now: Map<String, Any?>?): Pair<String, String>? {
        fun name(t: Map<String, Any?>) = "${t["gen"]}${t["cell"]?.let { " $it" } ?: ""}"
        if (was == null || now == null) return if (was === now) null else if (now == null) "wait" to "Lost the connection to ${name(was!!)}" else "none" to "Connected to ${name(now)}"
        if (was["gen"] != now["gen"]) return (if (now["gen"] == "2G") "stop" else "none") to "From ${was["gen"]} to ${name(now)}"
        val area = was["area"] != null && now["area"] != null && was["area"] != now["area"]
        // A number that's missing for a moment is no change.
        if (was["cell"] != null && now["cell"] != null && was["cell"] != now["cell"]) return "none" to "Moved to ${name(now)}" + if (area) ", in area ${now["area"]}" else ""
        return if (area) "wait" to "The same tower changed its area code from ${was["area"]} to ${now["area"]}" else null
    }

    /** With a [job] it listens until stopped. Without one it looks once, for the tower watch. */
    fun cell(c: Context, store: Store, job: Job?): Outcome {
        if (!c.getSystemService(LocationManager::class.java).isLocationEnabled) throw Cant("Android only lists towers while Location is on")
        if (job != null) return follow(c, store, job)
        val l = cells(c)
        if (l.isEmpty()) throw Cant(NONE)
        val now = System.currentTimeMillis(); val at = Tools.where(c, fresh = false)
        val out = weigh(store, l.sortedByDescending { it["level"] as Int }, now, at).map { t -> t + (keep(store, t, now, at)?.let { (k, first) -> mapOf("key" to k, "first" to first) } ?: emptyMap()) }
        // With two SIMs the one for data leads, not the stronger one.
        val own = l.firstOrNull { it["own"] == true }?.let(::id)
        return verdict(out, out.firstOrNull { it["id"] == own }, at, out.filter { it["odd"] == true }.map(::odd))
    }
    private const val NONE = "No towers heard. Is a SIM in, and airplane mode off?"

    private fun verdict(out: List<Map<String, Any?>>, own: Map<String, Any?>?, at: Location?, found: List<Finding>, more: Map<String, Any?> = emptyMap()) = Outcome(
        if (found.isNotEmpty()) "stop" else if (own?.get("gen") == "2G") "wait" else "ok",
        if (found.isNotEmpty()) (if (found.size == 1) "1 odd tower" else "${found.size} odd towers") else if (own == null) "No service" else "${own["gen"]}, nothing odd", mapOf("towers" to out, "lat" to at?.latitude, "lon" to at?.longitude) + more, found,
    )

    private class Ear : TelephonyCallback(), TelephonyCallback.CellInfoListener, TelephonyCallback.SignalStrengthsListener, TelephonyCallback.DisplayInfoListener {
        @Volatile var cells: List<CellInfo>? = null
        @Volatile var levels = emptyMap<String, Int>()
        @Volatile var shown: String? = null
        override fun onCellInfoChanged(l: MutableList<CellInfo>) { if (l.isNotEmpty()) cells = l }
        override fun onSignalStrengthsChanged(s: SignalStrength) {
            levels = s.cellSignalStrengths.filter { it.dbm in -140..-20 }.mapNotNull { x -> when (x) { is CellSignalStrengthNr -> "5G"; is CellSignalStrengthLte -> "4G"; is CellSignalStrengthWcdma -> "3G"; is CellSignalStrengthGsm -> "2G"; else -> null }?.let { it to x.dbm } }.toMap()
        }
        override fun onDisplayInfoChanged(d: TelephonyDisplayInfo) { shown = when (d.overrideNetworkType) { TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_NR_NSA, TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_NR_ADVANCED -> "5G"; TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_LTE_CA, TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_LTE_ADVANCED_PRO -> "4G+"; else -> null } }
    }

    private fun follow(c: Context, store: Store, job: Job): Outcome {
        val sims = sims(c); val ears = sims.map { Ear() }; val spot = Spot(c)
        // What each SIM heard last, and when, because they don't answer together.
        val heard = Array(sims.size) { 0L to emptyList<Map<String, Any?>>() }
        val all = LinkedHashMap<String, Map<String, Any?>>()
        // The key it's stored under, whether it was new, and when it was last written.
        val kept = HashMap<String, Triple<String?, Boolean?, Long>>()
        // Strength over time: seconds since the start, and dBm.
        val lines = LinkedHashMap<String, ArrayList<List<Int>>>()
        val steps = ArrayList<List<Any?>>(); val changes = ArrayList<Map<String, Any?>>()
        var own: Map<String, Any?>? = null; var lost = 0
        val answers = sims.indices.map { i -> object : TelephonyManager.CellInfoCallback() {
            override fun onCellInfo(l: MutableList<CellInfo>) { ears[i].cells = l }
            // Busy radios refuse now and then. What Android still knows is better than nothing.
            override fun onError(code: Int, e: Throwable?) { runCatching { sims[i].tm.allCellInfo }.getOrNull()?.takeIf { it.isNotEmpty() }?.let { ears[i].cells = it } }
        } }
        fun take(l: List<Map<String, Any?>>) {
            val now = System.currentTimeMillis()
            val main = l.firstOrNull { it["own"] == true }
            // One empty answer happens. Another one means no service.
            lost = if (main == null) lost + 1 else 0
            if (main != null || lost > sims.size) {
                move(own, main)?.let { (state, text) -> if (changes.size < 500) changes += mapOf("at" to now, "state" to state, "text" to text) }
                if (main?.get("gen") != steps.lastOrNull()?.get(1) || steps.isEmpty()) steps += listOf(job.secs.toInt(), main?.get("gen"))
                own = main
            }
            val out = weigh(store, l, now, spot.at)
            for ((k, t) in all) if (out.none { it["id"] == k }) all[k] = t + mapOf("own" to false, "gone" to true)
            store.transact { for (t in out) {
                val k = t["id"] as String
                val w = kept[k]
                if (w == null) { if (kept.size < 2000) kept[k] = keep(store, t, now, spot.at).let { Triple(it?.first, it?.second, now) } }
                // Once a minute what is kept about it catches up: when and how strong it was heard last.
                else if (now - w.third > 60_000) kept[k] = Triple(keep(store, t, now, spot.at, again = true)?.first, w.second, now)
                else w.first?.let { Towers.place(Link.dbOf(store), if (t["cell"] == null) "near" else "cell", it, t, now, spot.at?.latitude, spot.at?.longitude) }
                // Once odd stays odd for this run.
                val was = all[k]?.takeIf { it["odd"] == true }
                if (k in all || all.size < 500) all[k] = t + mapOf("key" to kept[k]?.first, "first" to kept[k]?.second, "seen" to now, "gone" to false) + (was?.let { mapOf("odd" to true, "signs" to it["signs"]) } ?: emptyMap())
            } }
            out.filter { it["odd"] == true }.forEach { job.find(store, odd(it)) }
        }
        fun now() = all.values.map { t -> if (t["own"] == true && t["gone"] == false) ears[sims.indexOfFirst { it.n == t["sim"] }.coerceAtLeast(0)].levels[t["gen"]]?.let { t + ("level" to it) } ?: t else t }.sortedWith(compareBy<Map<String, Any?>> { it["gone"] == true }.thenByDescending { it["level"] as Int })
        fun lines(most: Int) = lines.entries.sortedByDescending { it.value.size }.take(8).associate { it.key to Pace.thin(it.value, most) }
        try {
            sims.forEachIndexed { i, s -> runCatching { s.tm.registerTelephonyCallback(c.mainExecutor, ears[i]) } }
            var asked = 0L; var drawn = 0L; var said: Any? = null
            do {
                val t = SystemClock.elapsedRealtime()
                if (t - asked >= 4000 && !job.away) { asked = t; sims.forEachIndexed { i, s -> runCatching { s.tm.requestCellInfoUpdate({ it.run() }, answers[i]) } } }
                var fresh = false
                ears.forEachIndexed { i, e -> e.cells?.let { e.cells = null; heard[i] = t to read(it, sims[i].n); fresh = true } }
                if (fresh) take(Towers.merge(heard.filter { t - it.first < 15_000 }.flatMap { it.second }))
                val live = now()
                if (t - drawn >= 2000) {
                    drawn = t
                    for (x in live) if (x["gone"] == false && (x["level"] as Int) > -140 && (lines.size < 60 || x["id"] in lines)) lines.getOrPut(x["id"] as String) { ArrayList() }.let { it += listOf(job.secs.toInt(), x["level"] as Int); if (it.size > 900) { val half = it.filterIndexed { i, _ -> i % 2 == 1 }; it.clear(); it += half } }
                    job.say(mapOf("lines" to lines(150), "steps" to Pace.thin(steps, 200)))
                }
                val shown = ears[0].shown
                val news = listOf(live, changes.size, shown)
                if (news != said) { said = news; job.say(mapOf("towers" to live.take(60), "n" to live.count { it["gone"] == false }, "changes" to changes.takeLast(50), "shown" to shown, "lat" to spot.at?.latitude, "lon" to spot.at?.longitude)) }
                if (all.isEmpty()) job.say(mapOf("now" to if (job.secs < 8) "Asking for the towers" else NONE)) else job.say(mapOf("now" to null))
            } while (job.rest(250))
        } finally { sims.forEachIndexed { i, s -> runCatching { s.tm.unregisterTelephonyCallback(ears[i]) } }; spot.close() }
        if (all.isEmpty()) throw Cant(NONE)
        return verdict(now().take(200), own, spot.at, job.findings.values.toList(), mapOf("lines" to lines(300), "steps" to Pace.thin(steps, 400), "changes" to changes, "shown" to ears[0].shown))
    }

    // ---- Satellites ----

    private val SYSTEMS = mapOf(GnssStatus.CONSTELLATION_GPS to "GPS", GnssStatus.CONSTELLATION_GLONASS to "GLONASS", GnssStatus.CONSTELLATION_BEIDOU to "BeiDou", GnssStatus.CONSTELLATION_GALILEO to "Galileo", GnssStatus.CONSTELLATION_QZSS to "QZSS", GnssStatus.CONSTELLATION_IRNSS to "NavIC", GnssStatus.CONSTELLATION_SBAS to "SBAS")

    /** The constellation a navigation message belongs to, from the high byte of its type (GnssNavigationMessage). */
    private fun navSystem(type: Int) = when (type shr 8) { 1 -> "GPS"; 2 -> "SBAS"; 3 -> "GLONASS"; 4 -> "QZSS"; 5 -> "BeiDou"; 6 -> "Galileo"; 7 -> "NavIC"; else -> "Other" }

    /** What speaks against the position. */
    private fun doubts(used: List<Map<String, Any?>>, p: Location?, drift: Long?, net: Location?) = buildList {
        if (p != null && Build.VERSION.SDK_INT >= 31 && p.isMock) add("An app on this phone supplies the position")
        if (used.size >= 6) {
            val v = used.map { (it["db"] as Float).toDouble() }; val m = v.average()
            if (sqrt(v.sumOf { (it - m) * (it - m) } / v.size) < 1.5) add("All signals are equally strong, as from one transmitter")
            if (used.any { (it["el"] as Float) < 0 }) add("Satellites below the horizon are heard")
        }
        if (drift != null && abs(drift) > 30_000) add("Satellite time is ${abs(drift) / 1000} s off the phone’s")
        if (p != null && net != null && SystemClock.elapsedRealtimeNanos() - net.elapsedRealtimeNanos < 300_000_000_000 && p.distanceTo(net) > 5_000 + net.accuracy) add("Wi-Fi and towers place you ${(p.distanceTo(net) / 1000).roundToInt()} km away")
    }

    /** Listens until stopped, and tests the position anew with every message. */
    fun sky(c: Context, store: Store, job: Job): Outcome {
        val lm = c.getSystemService(LocationManager::class.java)
        if (!lm.hasProvider(LocationManager.GPS_PROVIDER)) throw Cant("This phone has no satellite receiver")
        if (!lm.isProviderEnabled(LocationManager.GPS_PROVIDER)) throw Cant("Turn on Location first")
        // The newest word from each satellite. [all] remembers every one of this run.
        var sats = emptyList<Map<String, Any?>>()
        val all = ConcurrentHashMap<String, Map<String, Any?>>()
        // The exact first and last time each satellite was heard this run, and its strength over time [secs, dBm].
        val firstAt = ConcurrentHashMap<String, Long>(); val lastAt = ConcurrentHashMap<String, Long>()
        val signal = ConcurrentHashMap<String, ArrayList<List<Number>>>()
        // Raw navigation words, where the receiver hands them over. Satellites only broadcast, so nothing is exchanged.
        val nav = ConcurrentHashMap<String, MutableMap<String, Any?>>()
        var fix: Location? = null
        var drift: Long? = null
        var first: Int? = null
        var spoofed = emptyList<String>(); var bad = 0
        fun net() = runCatching { lm.getLastKnownLocation(LocationManager.NETWORK_PROVIDER) }.getOrNull()
        val status = object : GnssStatus.Callback() {
            override fun onFirstFix(ms: Int) { if (first == null) first = ms }
            override fun onSatelliteStatusChanged(s: GnssStatus) {
                val now = System.currentTimeMillis()
                val l = (0 until s.satelliteCount).map { i -> mapOf("sys" to (SYSTEMS[s.getConstellationType(i)] ?: "Other"), "id" to s.getSvid(i), "az" to s.getAzimuthDegrees(i), "el" to s.getElevationDegrees(i), "db" to s.getCn0DbHz(i), "used" to s.usedInFix(i), "l5" to (s.hasCarrierFrequencyHz(i) && s.getCarrierFrequencyHz(i) < 1.3e9)) }
                if (l.isNotEmpty()) sats = l
                val heard = l.filter { (it["db"] as Float) > 0 }
                heard.forEach {
                    val k = "${it["sys"]} ${it["id"]}"; all[k] = it
                    firstAt.putIfAbsent(k, now); lastAt[k] = now
                    if (signal.size < 200 || signal.containsKey(k)) signal.getOrPut(k) { ArrayList() }.let { g ->
                        g += listOf(job.secs.toInt(), (it["db"] as Float).roundToInt())
                        if (g.size > 900) { val half = g.filterIndexed { i, _ -> i % 2 == 1 }; g.clear(); g += half }
                    }
                }
                val p = fix
                val signs = doubts(heard.filter { it["used"] == true }, p, drift, net())
                // One odd moment happens in any street. 5 seconds of it don't.
                bad = if (signs.size >= 2 || signs.any { it.startsWith("An app") }) bad + 1 else 0
                if (bad >= 5) spoofed = signs
                job.say(mapOf("sats" to l, "n" to heard.size, "signs" to signs, "lat" to p?.latitude, "lon" to p?.longitude, "accuracy" to p?.accuracy, "fix" to first, "now" to if (p == null) "Waiting for a position. It’s quicker outdoors" else "Position found, testing it"))
            }
        }
        // Counts how old the position already was when it got here, so a phone that slept doesn't look like a wrong clock.
        val spot = LocationListener { l -> fix = l; if (l.time > 0) drift = System.currentTimeMillis() - (SystemClock.elapsedRealtimeNanos() - l.elapsedRealtimeNanos) / 1_000_000 - l.time }
        // The raw navigation message, where the receiver exposes it. Its words are kept as what the satellite sent.
        val words = object : GnssNavigationMessage.Callback() {
            override fun onGnssNavigationMessageReceived(m: GnssNavigationMessage) {
                if (nav.size >= 300) return
                val k = "${navSystem(m.type)} ${m.svid}"
                val data = runCatching { m.data?.let { Base64.encodeToString(it, 0, it.size.coerceAtMost(120), Base64.NO_WRAP) } }.getOrNull()
                val e = nav.getOrPut(k) { java.util.concurrent.ConcurrentHashMap() }
                e["nav_count"] = (e["nav_count"] as? Int ?: 0) + 1
                e["nav_type"] = "0x%04x".format(m.type); e["nav_status"] = m.status; e["nav_data"] = data
            }
        }
        try {
            lm.registerGnssStatusCallback(status, Handler(Looper.getMainLooper()))
            runCatching { lm.registerGnssNavigationMessageCallback(words, Handler(Looper.getMainLooper())) }
            lm.requestLocationUpdates(LocationManager.GPS_PROVIDER, 1000, 0f, spot, Looper.getMainLooper())
            job.say(mapOf("now" to "Waiting for the first satellite"))
            while (job.rest(500)) if (!lm.isProviderEnabled(LocationManager.GPS_PROVIDER)) job.end("It ended because Location was turned off")
        } finally { lm.removeUpdates(spot); lm.unregisterGnssStatusCallback(status); runCatching { lm.unregisterGnssNavigationMessageCallback(words) } }
        val heard = sats.filter { (it["db"] as Float) > 0 }; val p = fix
        // Faking that came and went during the run still counts.
        val signs = spoofed.ifEmpty { doubts(heard.filter { it["used"] == true }, p, drift, net()) }
        val now = System.currentTimeMillis()
        // Each satellite keeps its exact first and last time, its strength over time, used or not, and any raw words.
        store.transact { all.forEach { (k, s) ->
            val data = (s - "used") + mapOf("first" to firstAt[k], "last" to lastAt[k], "signal" to signal[k]?.let { Pace.thin(it, 200) }) + nav[k].orEmpty()
            Tools.saw(store, "sat", k, now, null, null, data)
        } }
        bad = if (signs.size >= 2 || signs.any { it.startsWith("An app") }) 1 else 0
        return Outcome(
            if (bad > 0) "stop" else if (signs.isNotEmpty()) "wait" else if (p == null) "none" else "ok",
            if (bad > 0) "Position may be faked" else if (p == null) "${all.size} heard, no position" else if (signs.isNotEmpty()) "1 odd sign" else "No sign of faking",
            mapOf("sats" to sats, "signs" to signs, "lat" to p?.latitude, "lon" to p?.longitude, "accuracy" to p?.accuracy, "fix" to first, "all" to all.size, "words" to nav.values.sumOf { it["nav_count"] as? Int ?: 0 }),
            if (bad > 0) listOf(Finding("sat:spoof", "stop", "Your position may be faked", signs.joinToString(". ") + ".", "Don’t rely on maps here. Check for apps that may set a mock location in Developer options.")) else emptyList(),
        )
    }
}
