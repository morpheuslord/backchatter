package app.backchatter

import android.annotation.SuppressLint
import android.bluetooth.BluetoothManager
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.location.GnssStatus
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.telephony.CellIdentityNr
import android.telephony.CellInfo
import android.telephony.CellInfoGsm
import android.telephony.CellInfoLte
import android.telephony.CellInfoNr
import android.telephony.CellInfoWcdma
import android.telephony.CellSignalStrengthNr
import android.telephony.TelephonyManager
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sqrt

/** Listens to what is in the air. It never sends, jams or joins anything. */
@SuppressLint("MissingPermission")
object Radio {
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

    fun wifi(c: Context, store: Store, job: Job): Outcome {
        val wm = c.applicationContext.getSystemService(WifiManager::class.java) ?: throw Cant("This phone has no Wi-Fi")
        if (!wm.isWifiEnabled && !wm.isScanAlwaysAvailable) throw Cant("Turn on Wi-Fi first")
        if (!c.getSystemService(LocationManager::class.java).isLocationEnabled) throw Cant("Android only lists networks while Location is on")
        val done = CountDownLatch(1)
        var fresh = false
        val r = object : BroadcastReceiver() { override fun onReceive(c: Context, i: Intent) { fresh = i.getBooleanExtra(WifiManager.EXTRA_RESULTS_UPDATED, false); done.countDown() } }
        c.registerReceiver(r, IntentFilter(WifiManager.SCAN_RESULTS_AVAILABLE_ACTION))
        @Suppress("DEPRECATION") val started = wm.startScan()
        if (started) for (i in 1..48) { job.say(mapOf("part" to i / 48.0)); if (done.await(250, TimeUnit.MILLISECONDS) || job.stopped) break }
        c.unregisterReceiver(r)
        if (job.stopped) throw Cant("Stopped before it finished")
        @Suppress("DEPRECATION") val using = wm.connectionInfo?.bssid?.takeIf { it != "02:00:00:00:00:00" }
        val now = System.currentTimeMillis()
        val at = Tools.where(c)
        @Suppress("DEPRECATION") val nets = wm.scanResults.orEmpty().sortedByDescending { it.level }.map {
            mapOf("ssid" to (it.SSID ?: ""), "bssid" to it.BSSID, "level" to it.level, "channel" to channel(it.frequency), "band" to if (it.frequency < 3000) "2.4 GHz" else if (it.frequency < 5925) "5 GHz" else "6 GHz", "security" to security(it.capabilities ?: ""), "using" to (it.BSSID == using))
        }
        val open = setOf("Open", "WEP")
        // Enhanced open often sits next to a plain open twin of the same network. That pair is normal.
        val locked = { s: Any? -> s !in open && s != "Enhanced open" }
        val copies = HashMap<String, String>()
        nets.groupBy { it["ssid"] as String }.filter { it.key.isNotEmpty() }.forEach { (name, l) ->
            val weak = l.filter { it["security"] in open }
            val strong = l.firstOrNull { locked(it["security"]) }
            if (weak.isNotEmpty() && strong != null) weak.forEach { copies[it["bssid"] as String] = "Another $name here uses ${strong["security"]}" }
            // The same name was locked on an earlier day.
            else if (weak.isNotEmpty()) store.all("SELECT data FROM seen WHERE kind = 'wifi' AND json_extract(data, '$.ssid') = ?", name).map { org.json.JSONObject(it["data"] as String).optString("security") }.firstOrNull { it.isNotEmpty() && locked(it) }
                ?.let { s -> weak.forEach { copies[it["bssid"] as String] = "$name used $s before" } }
        }
        store.transact { nets.forEach { Tools.saw(store, "wifi", it["bssid"] as String, now, at, it["level"] as Int, mapOf("ssid" to it["ssid"], "channel" to it["channel"], "security" to it["security"])) } }
        val found = nets.filter { it["bssid"] in copies }.map {
            Finding("wifi:${it["bssid"]}", "stop", "A copy of ${it["ssid"]} without protection", "${copies[it["bssid"]]}. This one, ${it["bssid"]}, is ${(it["security"] as String).lowercase()}.", "Stay on mobile data here, and don’t join ${it["ssid"]}.")
        } + nets.filter { it["using"] == true && it["security"] in open && it["bssid"] !in copies }.map {
            Finding("wifi:use:${it["bssid"]}", "wait", "You’re on a Wi-Fi without protection", "${it["ssid"]} is ${(it["security"] as String).lowercase()}. Anyone near can read what isn’t encrypted.", "Use mobile data for anything private.")
        }
        val n = nets.size
        return Outcome(
            if (copies.isNotEmpty()) "stop" else if (found.isNotEmpty()) "wait" else "ok", if (copies.isNotEmpty()) (if (copies.size == 1) "1 copycat network" else "${copies.size} copycat networks") else if (n == 1) "1 network, no copycats" else "$n networks, no copycats",
            mapOf("nets" to nets.map { it + ("copy" to copies[it["bssid"]]) }, "old" to !fresh), found,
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

    fun ble(c: Context, store: Store, job: Job): Outcome {
        val a = c.getSystemService(BluetoothManager::class.java)?.adapter ?: throw Cant("This phone has no Bluetooth")
        if (!a.isEnabled) throw Cant("Turn on Bluetooth first")
        val heard = ConcurrentHashMap<String, ScanResult>()
        var failed = 0
        val cb = object : ScanCallback() {
            override fun onScanResult(t: Int, r: ScanResult) { heard[r.device.address] = r }
            override fun onScanFailed(code: Int) { failed = code }
        }
        val s = a.bluetoothLeScanner ?: throw Cant("Turn on Bluetooth first")
        s.startScan(null, ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build(), cb)
        for (i in 1..24) { if (!job.rest(500) || failed != 0) break; job.say(mapOf("part" to i / 24.0, "n" to heard.size, "devices" to heard.values.sortedByDescending { it.rssi }.take(30).map { r -> kind(r).let { (k, tag) -> mapOf("key" to r.device.address, "kind" to k, "name" to r.scanRecord?.deviceName, "tag" to tag, "level" to r.rssi, "metres" to metres(r.rssi)) } })) }
        runCatching { s.stopScan(cb) }
        if (failed != 0) throw Cant("Android didn’t start the Bluetooth search")
        val now = System.currentTimeMillis()
        val at = Tools.where(c)
        val out = ArrayList<Map<String, Any?>>()
        val found = ArrayList<Finding>()
        store.transact {
            for (r in heard.values.sortedByDescending { it.rssi }) {
                val (kind, tag) = kind(r)
                val name = r.scanRecord?.deviceName
                val key = r.device.address
                Tools.saw(store, "ble", key, now, at, r.rssi, mapOf("kind" to kind, "name" to name, "tag" to tag))
                val been = if (tag) store.all("SELECT at, lat, lon FROM place WHERE kind = 'ble' AND key = ? ORDER BY at", key) else emptyList()
                val places = spots(been)
                val follows = places.size >= 2 && (been.last()["at"] as Long) - (been.first()["at"] as Long) > 20 * 60_000
                out += mapOf("key" to key, "kind" to kind, "name" to name, "tag" to tag, "level" to r.rssi, "metres" to metres(r.rssi), "follows" to follows, "places" to places.size, "since" to been.firstOrNull()?.get("at"))
                if (follows) found += Finding("ble:$key", "stop", "A tag was near you in ${places.size} places", "$kind, first noticed ${java.text.DateFormat.getTimeInstance(java.text.DateFormat.SHORT).format(been.first()["at"])}.", "Look in your bag, coat and car. If it isn’t yours, take out its battery, and ask the police if you feel unsafe.")
            }
        }
        val tags = out.count { it["tag"] == true }
        return Outcome(
            if (found.isNotEmpty()) "stop" else "ok",
            if (found.isNotEmpty()) (if (found.size == 1) "1 tag follows you" else "${found.size} tags follow you") else "${out.size} near" + if (tags > 0) ", $tags tag${if (tags == 1) "" else "s"}" else ", no tags",
            mapOf("devices" to out, "located" to (at != null)), found,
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

    fun cells(c: Context): List<Map<String, Any?>> {
        val tm = c.getSystemService(TelephonyManager::class.java) ?: throw Cant("This phone has no mobile radio")
        var got: List<CellInfo>? = null
        val done = CountDownLatch(1)
        tm.requestCellInfoUpdate({ it.run() }, object : TelephonyManager.CellInfoCallback() {
            override fun onCellInfo(l: MutableList<CellInfo>) { got = l; done.countDown() }
            override fun onError(code: Int, e: Throwable?) { done.countDown() }
        })
        done.await(10, TimeUnit.SECONDS)
        fun n(v: Int) = v.takeIf { it != CellInfo.UNAVAILABLE }
        // -140 stands for no strength given.
        fun dbm(v: Int) = if (v in -140..-20) v else -140
        return (got ?: tm.allCellInfo.orEmpty()).mapNotNull { i ->
            val own = i.isRegistered
            when (i) {
                is CellInfoLte -> i.cellIdentity.let { mapOf("gen" to "4G", "own" to own, "mcc" to it.mccString, "mnc" to it.mncString, "area" to n(it.tac), "cell" to n(it.ci)?.toLong(), "code" to n(it.pci), "channel" to n(it.earfcn), "band" to it.bands.firstOrNull(), "operator" to it.operatorAlphaLong?.toString(), "level" to dbm(i.cellSignalStrength.dbm)) }
                is CellInfoNr -> (i.cellIdentity as CellIdentityNr).let { mapOf("gen" to "5G", "own" to own, "mcc" to it.mccString, "mnc" to it.mncString, "area" to n(it.tac), "cell" to it.nci.takeIf { x -> x != CellInfo.UNAVAILABLE_LONG }, "code" to n(it.pci), "channel" to n(it.nrarfcn), "band" to it.bands.firstOrNull(), "operator" to it.operatorAlphaLong?.toString(), "level" to dbm((i.cellSignalStrength as CellSignalStrengthNr).dbm)) }
                is CellInfoWcdma -> i.cellIdentity.let { mapOf("gen" to "3G", "own" to own, "mcc" to it.mccString, "mnc" to it.mncString, "area" to n(it.lac), "cell" to n(it.cid)?.toLong(), "code" to n(it.psc), "channel" to n(it.uarfcn), "band" to null, "operator" to it.operatorAlphaLong?.toString(), "level" to dbm(i.cellSignalStrength.dbm)) }
                is CellInfoGsm -> i.cellIdentity.let { mapOf("gen" to "2G", "own" to own, "mcc" to it.mccString, "mnc" to it.mncString, "area" to n(it.lac), "cell" to n(it.cid)?.toLong(), "code" to n(it.bsic), "channel" to n(it.arfcn), "band" to null, "operator" to it.operatorAlphaLong?.toString(), "level" to dbm(i.cellSignalStrength.dbm)) }
                else -> null
            }
        }
    }

    private fun key(t: Map<String, Any?>) = if (t["cell"] == null) null else "${t["mcc"]}-${t["mnc"]}-${t["area"]}-${t["cell"]}"

    fun cell(c: Context, store: Store, job: Job?): Outcome {
        if (!c.getSystemService(LocationManager::class.java).isLocationEnabled) throw Cant("Android only lists towers while Location is on")
        val l = cells(c)
        if (l.isEmpty()) throw Cant("No towers heard. Is a SIM in, and airplane mode off?")
        val now = System.currentTimeMillis()
        val at = Tools.where(c, fresh = job != null)
        val found = ArrayList<Finding>()
        val out = l.sortedByDescending { it["level"] as Int }.map { t ->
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
            val first = k?.let { Tools.saw(store, "cell", it, now, at, t["level"] as Int, t - "level" - "own") }
            val odd = signs.size >= 3 || "It uses a test network number" in signs
            if (odd) found += Finding("cell:$k", "stop", "Tower ${t["cell"]} looks odd", signs.joinToString(". ") + ".", "Turn off 2G in Android’s SIM settings. If it stays, use Wi-Fi calling or move away.")
            t + mapOf("signs" to signs, "odd" to odd, "first" to first)
        }
        val own = out.firstOrNull { it["own"] == true }
        return Outcome(
            if (found.isNotEmpty()) "stop" else if (own?.get("gen") == "2G") "wait" else "ok",
            if (found.isNotEmpty()) (if (found.size == 1) "1 odd tower" else "${found.size} odd towers") else if (own == null) "No service" else "${own["gen"]}, nothing odd", mapOf("towers" to out, "lat" to at?.latitude, "lon" to at?.longitude), found,
        )
    }

    // ---- Satellites ----

    private val SYSTEMS = mapOf(GnssStatus.CONSTELLATION_GPS to "GPS", GnssStatus.CONSTELLATION_GLONASS to "GLONASS", GnssStatus.CONSTELLATION_BEIDOU to "BeiDou", GnssStatus.CONSTELLATION_GALILEO to "Galileo", GnssStatus.CONSTELLATION_QZSS to "QZSS", GnssStatus.CONSTELLATION_IRNSS to "NavIC", GnssStatus.CONSTELLATION_SBAS to "SBAS")

    fun sky(c: Context, store: Store, job: Job): Outcome {
        val lm = c.getSystemService(LocationManager::class.java)
        if (!lm.hasProvider(LocationManager.GPS_PROVIDER)) throw Cant("This phone has no satellite receiver")
        if (!lm.isProviderEnabled(LocationManager.GPS_PROVIDER)) throw Cant("Turn on Location first")
        var sats = emptyList<Map<String, Any?>>()
        var fix: Location? = null
        var drift: Long? = null
        val net = runCatching { lm.getLastKnownLocation(LocationManager.NETWORK_PROVIDER) }.getOrNull()
        val h = Handler(Looper.getMainLooper())
        val status = object : GnssStatus.Callback() {
            override fun onSatelliteStatusChanged(s: GnssStatus) {
                sats = (0 until s.satelliteCount).map { i -> mapOf("sys" to (SYSTEMS[s.getConstellationType(i)] ?: "Other"), "id" to s.getSvid(i), "az" to s.getAzimuthDegrees(i), "el" to s.getElevationDegrees(i), "db" to s.getCn0DbHz(i), "used" to s.usedInFix(i), "l5" to (s.hasCarrierFrequencyHz(i) && s.getCarrierFrequencyHz(i) < 1.3e9)) }
                job.say(mapOf("sats" to sats))
            }
        }
        val spot = LocationListener { l -> fix = l; if (l.time > 0) drift = (System.currentTimeMillis() - l.time) }
        lm.registerGnssStatusCallback(status, h)
        lm.requestLocationUpdates(LocationManager.GPS_PROVIDER, 1000, 0f, spot, Looper.getMainLooper())
        // Stops early once the position has settled.
        for (i in 1..60) { if (!job.rest(1000)) break; job.say(mapOf("part" to i / 60.0)); if (fix != null && i >= 12) break }
        lm.removeUpdates(spot)
        lm.unregisterGnssStatusCallback(status)
        val heard = sats.filter { (it["db"] as Float) > 0 }
        val used = heard.filter { it["used"] == true }
        val signs = ArrayList<String>()
        val p = fix
        if (p != null && (if (Build.VERSION.SDK_INT >= 31) p.isMock else false)) signs += "An app on this phone supplies the position"
        if (used.size >= 6) {
            val v = used.map { (it["db"] as Float).toDouble() }; val m = v.average()
            if (sqrt(v.sumOf { (it - m) * (it - m) } / v.size) < 1.5) signs += "All signals are equally strong, as from one transmitter"
            if (used.count { (it["el"] as Float) < 0 } > 0) signs += "Satellites below the horizon are heard"
        }
        if (drift != null && kotlin.math.abs(drift!!) > 30_000) signs += "Satellite time is ${kotlin.math.abs(drift!!) / 1000} s off the phone’s"
        if (p != null && net != null && System.currentTimeMillis() - net.time < 300_000 && p.distanceTo(net) > 5_000 + net.accuracy) signs += "Wi-Fi and towers place you ${(p.distanceTo(net) / 1000).roundToInt()} km away"
        val now = System.currentTimeMillis()
        store.transact { heard.forEach { Tools.saw(store, "sat", "${it["sys"]} ${it["id"]}", now, null, null, it - "used") } }
        val bad = signs.size >= 2 || signs.any { it.startsWith("An app") }
        return Outcome(
            if (bad) "stop" else if (signs.isNotEmpty()) "wait" else if (p == null) "none" else "ok",
            if (bad) "Position may be faked" else if (p == null) "${heard.size} heard, no position" else if (signs.isNotEmpty()) "1 odd sign" else "No sign of faking",
            mapOf("sats" to sats, "signs" to signs, "lat" to p?.latitude, "lon" to p?.longitude, "accuracy" to p?.accuracy),
            if (bad) listOf(Finding("sat:spoof", "stop", "Your position may be faked", signs.joinToString(". ") + ".", "Don’t rely on maps here. Check for apps that may set a mock location in Developer options.")) else emptyList(),
        )
    }
}
