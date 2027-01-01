package app.backchatter

import android.annotation.SuppressLint
import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiInfo
import android.os.Build
import org.json.JSONArray
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * The phone's own Wi-Fi connection over time, as one `wifi_link` row per spell joined: when it joined and left, how it
 * ended, and the signal sampled about every ten seconds. Each flow records the link id it ran over (or "mobile"), so
 * the server can group apps, servers and sizes by connection. A changed row is sent again with a higher rev, so the
 * newer one wins. Like everything the radios give, this never connects or probes; it only reads what Android reports.
 *
 * Not tied to a screen. The lead starts [start] once from the always-on capture service, and [current] is read when a
 * connection opens (Monitor.opened). Until tracking starts it reads null, so a flow sends no link rather than a wrong one.
 */
object WifiLink {
    /** What a wifi_link row looks like at the moment a record is considered. */
    data class Snap(val left: Long, val why: String?, val samples: Int)

    /** Whether the row changed enough to send again with a higher rev: first time, it ended, or a new sample arrived. */
    fun bump(old: Snap?, new: Snap): Boolean = old == null || new.left != old.left || new.why != old.why || new.samples != old.samples

    /**
     * The UUID a row has on the server: the same every time so a higher rev replaces the earlier record, yet unique per
     * device because the pairing [salt] is folded in the way [Envelope.uuid] does. Without the salt, row 1 would be the
     * same UUID on every phone and after every reinstall, and the server would drop the second as a duplicate.
     */
    fun idFor(at: Long, row: Long, salt: String): String = Envelope.uuid(at, salt, "wifi.link:$row")

    @Volatile private var tracking = false
    @Volatile private var answered = false
    @Volatile private var linkId: String? = null
    @Volatile private var salt: String = ""

    /** Pure so it can be tested: null until a callback has answered, else the spell's UUID or "mobile". */
    internal fun link(tracking: Boolean, answered: Boolean, linkId: String?): String? =
        if (!tracking || !answered) null else linkId ?: "mobile"

    /**
     * The link id a connection runs over: the current spell's UUID, "mobile" when not on Wi-Fi, or null before the first
     * network callback has answered (so a connection opened in that window is not wrongly marked "mobile" on Wi-Fi). The
     * same id goes in the wifi.link record and in the flow's `link`.
     */
    fun current(): String? = link(tracking, answered, linkId)

    private var cm: ConnectivityManager? = null
    private var cb: ConnectivityManager.NetworkCallback? = null
    private var defaultCb: ConnectivityManager.NetworkCallback? = null
    private val pool = Executors.newSingleThreadScheduledExecutor { Thread(it, "wifi-link").apply { isDaemon = true } }

    private class Live(val row: Long, val bssid: String?, var rev: Long, val joined: Long, var left: Long, var why: String?, val signal: ArrayList<List<Long>>, var snap: Snap)
    @Volatile private var live: Live? = null

    @SuppressLint("MissingPermission")
    fun start(c: Context, store: Store): Unit = synchronized(this) {
        if (cb != null) return
        val ctx = c.applicationContext
        val m = ctx.getSystemService(ConnectivityManager::class.java) ?: return
        cm = m
        salt = Link.prefs(ctx).getString("salt", "") ?: ""
        val callback = object : ConnectivityManager.NetworkCallback(FLAG_INCLUDE_LOCATION_INFO) {
            override fun onCapabilitiesChanged(n: Network, k: NetworkCapabilities) { answered = true; (k.transportInfo as? WifiInfo)?.let { runCatching { onWifi(ctx, store, it) } } }
            override fun onLost(n: Network) { answered = true; runCatching { close(ctx, store, "lost") } }
        }
        cb = callback
        runCatching { m.registerNetworkCallback(NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI).build(), callback) }
        // The Wi-Fi callback above is silent on a phone that is on mobile data, so the default-network callback is what
        // tells us "we have looked" there: until one of them answers, current() stays null rather than guessing "mobile".
        val dflt = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(n: Network) { answered = true }
            override fun onLost(n: Network) { answered = true }
        }
        defaultCb = dflt
        runCatching { m.registerDefaultNetworkCallback(dflt) }
        pool.scheduleWithFixedDelay({ runCatching { sample(ctx, store) } }, 10, 10, TimeUnit.SECONDS)
        tracking = true
    }

    fun stop(): Unit = synchronized(this) {
        cb?.let { c -> runCatching { cm?.unregisterNetworkCallback(c) } }
        defaultCb?.let { c -> runCatching { cm?.unregisterNetworkCallback(c) } }
        cb = null; defaultCb = null; live = null; linkId = null; tracking = false; answered = false
    }

    /** A fresh WifiInfo. When the bssid changed, the old spell ends and a new row opens. */
    @Synchronized private fun onWifi(c: Context, store: Store, info: WifiInfo) {
        val bssid = info.bssid?.takeIf { it != "02:00:00:00:00:00" } ?: return
        if (live?.bssid == bssid) { add(store, info); return }
        close(c, store, "changed")
        val now = System.currentTimeMillis()
        val ssid = info.ssid?.trim('"')?.takeIf { it.isNotEmpty() && it != "<unknown ssid>" }
        val channel = channel(info.frequency)
        val security = security(info)
        val dbm = info.rssi.takeIf { it in -126..-1 }
        val sig = ArrayList<List<Long>>(); dbm?.let { sig += listOf(now, it.toLong()) }
        val place = Tools.where(c, fresh = false)
        val row = store.put(
            "wifi_link", "rev" to 0L, "ssid" to ssid, "bssid" to bssid, "security" to security, "channel" to channel,
            "joined" to now, "left" to 0L, "why" to null, "signal" to JSONArray(sig.map { JSONArray(it) }).toString(),
            "place" to place?.let { org.json.JSONObject(mapOf("lat" to it.latitude, "lon" to it.longitude)).toString() },
        )
        val l = Live(row, bssid, 0, now, 0, null, sig, Snap(-1, "", -1))
        live = l; linkId = idFor(now, row, salt)
        emit(c, store, l)
    }

    /** Adds a signal reading to the open spell, at most one about every ten seconds, and re-sends if it changed. */
    @Synchronized private fun add(store: Store, info: WifiInfo) {
        val l = live ?: return
        val dbm = info.rssi.takeIf { it in -126..-1 } ?: return
        if (l.signal.isNotEmpty() && System.currentTimeMillis() - l.signal.last()[0] < 9000) return
        if (l.signal.size >= 2000) { val half = l.signal.filterIndexed { i, _ -> i % 2 == 1 }; l.signal.clear(); l.signal += half }
        l.signal += listOf(System.currentTimeMillis(), dbm.toLong())
        persist(store, l)
    }

    @SuppressLint("MissingPermission")
    @Synchronized private fun sample(c: Context, store: Store) {
        val l = live ?: return
        val info = (cm?.getNetworkCapabilities(cm?.activeNetwork)?.transportInfo as? WifiInfo) ?: return
        val dbm = info.rssi.takeIf { it in -126..-1 } ?: return
        if (l.signal.isNotEmpty() && System.currentTimeMillis() - l.signal.last()[0] < 9000) return
        if (l.signal.size >= 2000) { val half = l.signal.filterIndexed { i, _ -> i % 2 == 1 }; l.signal.clear(); l.signal += half }
        l.signal += listOf(System.currentTimeMillis(), dbm.toLong())
        persist(store, l)
        emit(c, store, l)
    }

    /** Ends the open spell, writes when and why, and sends it one last time. */
    @Synchronized private fun close(c: Context, store: Store, why: String) {
        val l = live ?: return
        l.left = System.currentTimeMillis(); l.why = why
        store.run("UPDATE wifi_link SET left = ?, why = ? WHERE id = ?", l.left, why, l.row)
        persist(store, l)
        emit(c, store, l)
        live = null; linkId = null
    }

    private fun persist(store: Store, l: Live) =
        store.run("UPDATE wifi_link SET signal = ? WHERE id = ?", JSONArray(l.signal.map { JSONArray(it) }).toString(), l.row)

    private fun emit(c: Context, store: Store, l: Live) {
        val snap = Snap(l.left, l.why, l.signal.size)
        if (l.snap.samples >= 0 && !bump(l.snap, snap)) return
        l.snap = snap; l.rev += 1
        store.run("UPDATE wifi_link SET rev = ? WHERE id = ?", l.rev, l.row)
        val row = store.one("SELECT * FROM wifi_link WHERE id = ?", l.row) ?: return
        val body = mapOf(
            "ssid" to row["ssid"], "bssid" to row["bssid"], "security" to row["security"], "channel" to row["channel"],
            "joined" to row["joined"], "left" to (row["left"] as? Long)?.takeIf { it > 0 }, "why" to row["why"],
            "signal" to runCatching { JSONArray(row["signal"] as? String ?: "[]") }.getOrNull(),
        )
        val p = (row["place"] as? String)?.let { runCatching { org.json.JSONObject(it) }.getOrNull() }?.let { mapOf("lat" to it.optDouble("lat"), "lon" to it.optDouble("lon")) }
        Emit.record(c, store, "wifi", "wifi.link", idFor(l.joined, l.row, salt), l.joined, body, place = p, rev = l.rev)
    }

    private fun channel(mhz: Int) = when (mhz) { 2484 -> 14; in 2400..2500 -> (mhz - 2407) / 5; in 4900..5895 -> (mhz - 5000) / 5; in 5925..7125 -> (mhz - 5950) / 5; else -> 0 }

    private fun security(info: WifiInfo): String {
        if (Build.VERSION.SDK_INT < 31) return "unknown"
        return when (info.currentSecurityType) {
            WifiInfo.SECURITY_TYPE_OPEN -> "Open"
            WifiInfo.SECURITY_TYPE_WEP -> "WEP"
            WifiInfo.SECURITY_TYPE_PSK -> "WPA2"
            WifiInfo.SECURITY_TYPE_EAP, WifiInfo.SECURITY_TYPE_EAP_WPA3_ENTERPRISE, WifiInfo.SECURITY_TYPE_EAP_WPA3_ENTERPRISE_192_BIT -> "Enterprise"
            WifiInfo.SECURITY_TYPE_SAE -> "WPA3"
            WifiInfo.SECURITY_TYPE_OWE -> "Enhanced open"
            else -> "unknown"
        }
    }
}
