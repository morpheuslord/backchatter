package app.backchatter

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import io.flutter.plugin.common.MethodCall
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.Locale

/** What the globe and the street map ask for. Nothing here reaches the network before the owner has switched it on. */
object Street {
    /** Both servers ask for the app's name. It says nothing about the owner. */
    private const val AGENT = "Backchatter/0.1 (Android app)"
    private var tiles: Tiles? = null
    private fun tiles(c: Context) = synchronized(this) { tiles ?: Tiles(File(c.cacheDir, "tiles"), "https://tile.openstreetmap.org", AGENT).also { tiles = it } }
    private val masts = Masts("https://api.beacondb.net/v1/geolocate", AGENT)
    private fun on(c: Context, key: String) = c.getSharedPreferences("app", Context.MODE_PRIVATE).getString(key, null) == "on"

    fun answer(a: Activity, store: Store, call: MethodCall): Any? = when (call.method) {
        // The last place Android knows. Only with true does it look afresh, for 8 seconds at most.
        "map.here" -> Tools.where(a, fresh = call.arguments == true)?.let { mapOf("lat" to it.latitude, "lon" to it.longitude, "accuracy" to it.accuracy.toDouble(), "at" to it.time) }
        "map.tile" -> { if (!on(a, "mapTiles")) throw Cant("The street map is switched off"); tiles(a).get(call.argument<Int>("z")!!, call.argument<Int>("x")!!, call.argument<Int>("y")!!) }
        "map.size" -> tiles(a).size()
        "map.clear" -> { tiles(a).clear(); null }
        "map.places" -> if (call.arguments == "cell" || call.arguments == "near") Towers.places(Link.dbOf(store), call.arguments as String) else store.all("SELECT key, at, lat, lon, level FROM place WHERE kind = ? AND lat IS NOT NULL ORDER BY at DESC LIMIT 8000", call.arguments)
        "map.mast" -> mast(a, store, call.arguments as String)
        "map.open" -> {
            val at = String.format(Locale.ROOT, "%.6f,%.6f", call.argument<Double>("lat"), call.argument<Double>("lon"))
            open(a, "geo:$at?q=$at(${Uri.encode(call.argument<String>("name") ?: "")})")
        }
        "map.credit" -> open(a, "https://www.openstreetmap.org/copyright")
        else -> throw Cant("Unknown question")
    }

    private fun open(a: Activity, uri: String): Boolean = try { a.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(uri))); true } catch (_: Exception) { throw Cant("No app on this phone opens maps") }

    /** Where the open map has this tower. Every answer is kept beside the towers seen, also a no, so that each is asked for once. */
    @Synchronized private fun mast(a: Activity, store: Store, key: String): Map<String, Any?>? {
        store.one("SELECT lat, lon, data FROM seen WHERE kind = 'mast' AND key = ?", key)?.let { r -> return if (r["lat"] == null) null else mapOf("lat" to r["lat"], "lon" to r["lon"], "radius" to JSONObject(r["data"] as String).optDouble("radius")) }
        if (!on(a, "mapCells")) throw Cant("Asking the open map is switched off")
        val t = JSONObject(store.one("SELECT data FROM seen WHERE kind = 'cell' AND key = ?", key)?.get("data") as String? ?: throw Cant("This tower isn’t kept any more"))
        val got = masts.find(t)
        val now = System.currentTimeMillis()
        store.put("seen", "kind" to "mast", "key" to key, "first" to now, "last" to now, "n" to 1, "lat" to got?.first, "lon" to got?.second, "data" to JSONObject(mapOf("radius" to (got?.third ?: 0.0))))
        return got?.let { mapOf("lat" to it.first, "lon" to it.second, "radius" to it.third) }
    }

    fun forget(c: Context) = tiles(c).clear()
}

private fun InputStream.most(n: Int): ByteArray {
    val out = ByteArrayOutputStream(); val b = ByteArray(8192)
    while (true) { val k = read(b); if (k < 0) return out.toByteArray(); out.write(b, 0, k); if (out.size() > n) throw IOException("Too long") }
}

/**
 * Pieces of the street map, kept as OpenStreetMap's tile policy asks: as long as the server says, 7 days if it doesn't,
 * and a question with the old mark after that. None stays longer than 30 days, and all together take [most] bytes at most.
 */
internal class Tiles(private val dir: File, private val base: String, private val agent: String, private val most: Long = 60_000_000) {
    private class Piece(val mark: String, val until: Long, val made: Long, val png: ByteArray)
    @Volatile private var quiet = 0L
    private var put = 0

    init { dir.mkdirs(); trim(System.currentTimeMillis()) }

    private fun read(f: File): Piece? = runCatching { DataInputStream(ByteArrayInputStream(f.readBytes())).use { Piece(it.readUTF(), it.readLong(), it.readLong(), it.readBytes()) } }.getOrNull()?.takeIf { png(it.png) }
    private fun png(b: ByteArray) = b.size > 8 && b[0] == 0x89.toByte() && b[1] == 'P'.code.toByte() && b[2] == 'N'.code.toByte() && b[3] == 'G'.code.toByte()

    private fun write(f: File, p: Piece, now: Long) {
        val part = File.createTempFile("part", null, dir)
        DataOutputStream(part.outputStream()).use { it.writeUTF(p.mark); it.writeLong(p.until); it.writeLong(now); it.write(p.png) }
        part.setLastModified(now)
        if (!part.renameTo(f)) part.delete()
        if (synchronized(this) { ++put % 40 == 0 }) trim(now)
    }

    fun get(z: Int, x: Int, y: Int, now: Long = System.currentTimeMillis()): ByteArray {
        if (z !in 0..19 || x !in 0 until (1 shl z) || y !in 0 until (1 shl z)) throw Cant("No such place")
        val f = File(dir, "$z-$x-$y")
        val old = read(f)?.takeIf { now - it.made < KEEP }
        if (old != null && now < old.until) return old.png
        if (now < quiet) return old?.png ?: throw Cant("The map server asked for a pause")
        val c = URL("$base/$z/$x/$y.png").openConnection() as HttpURLConnection
        try {
            c.connectTimeout = 8000; c.readTimeout = 10_000; c.instanceFollowRedirects = false
            c.setRequestProperty("User-Agent", agent)
            if (old != null && old.mark.isNotEmpty()) c.setRequestProperty("If-None-Match", old.mark)
            val code = c.responseCode
            val until = now + life(c)
            if (code == 304 && old != null) { write(f, Piece(old.mark, until, now, old.png), now); return old.png }
            if (code == 403 || code == 429 || code >= 500) { quiet = now + 5 * 60_000; throw IOException("Refused with $code") }
            if (code != 200) throw IOException("Answered $code")
            val b = c.inputStream.use { it.most(1_000_000) }
            // A hotel's sign-in page also answers with 200.
            if (!png(b)) throw IOException("No picture")
            write(f, Piece(c.getHeaderField("ETag").orEmpty().take(200), until, now, b), now)
            return b
        } catch (e: IOException) {
            return old?.png ?: throw Cant(if (now < quiet) "The map server refused. Backchatter asks again in 5 minutes." else "The map server can’t be reached")
        } finally { c.disconnect() }
    }

    private fun life(c: HttpURLConnection): Long {
        val s = Regex("max-age=(\\d{1,9})").find(c.getHeaderField("Cache-Control").orEmpty())?.groupValues?.get(1)?.toLong()?.let { it * 1000 }
            ?: c.expiration.takeIf { it > 0 }?.let { it - c.date.let { d -> if (d > 0) d else System.currentTimeMillis() } } ?: (7 * DAY)
        return s.coerceIn(0, KEEP)
    }

    @Synchronized private fun trim(now: Long) {
        val l = dir.listFiles().orEmpty().sortedByDescending { it.lastModified() }
        var sum = 0L
        for (f in l) { sum += f.length(); if (sum > most || now - f.lastModified() > KEEP) f.delete() }
    }

    fun size() = dir.listFiles().orEmpty().sumOf { it.length() }
    fun clear() { dir.listFiles().orEmpty().forEach { it.delete() } }

    private companion object { const val DAY = 86_400_000L; const val KEEP = 30 * DAY }
}

/** Asks BeaconDB, a free and open map of transmitters, where one tower stands. Only the tower's own numbers go out. */
internal class Masts(private val url: String, private val agent: String) {
    private var quiet = 0L

    fun question(t: JSONObject): JSONObject {
        val kind = when (t.optString("gen")) { "2G" -> "gsm"; "3G" -> "wcdma"; "4G" -> "lte"; else -> throw Cant("The open map only takes 2G, 3G and 4G towers") }
        fun n(k: String) = t.opt(k)?.toString()?.toLongOrNull() ?: throw Cant("This tower didn’t give all its numbers")
        val cell = JSONObject().put("radioType", kind).put("mobileCountryCode", n("mcc")).put("mobileNetworkCode", n("mnc")).put("locationAreaCode", n("area")).put("cellId", n("cell"))
        // Without this it would guess from the internet address, or from the whole area.
        return JSONObject().put("considerIp", false).put("fallbacks", JSONObject().put("ipf", false).put("lacf", false)).put("cellTowers", org.json.JSONArray().put(cell))
    }

    /** Latitude, longitude and how far off it may be in metres. Null when the map doesn't know the tower. */
    fun find(t: JSONObject): Triple<Double, Double, Double>? {
        val ask = question(t).toString().toByteArray()
        if (System.currentTimeMillis() < quiet) throw Cant("The open map asked for a pause")
        val c = URL(url).openConnection() as HttpURLConnection
        try {
            c.connectTimeout = 8000; c.readTimeout = 10_000; c.instanceFollowRedirects = false; c.requestMethod = "POST"; c.doOutput = true
            c.setRequestProperty("User-Agent", agent); c.setRequestProperty("Content-Type", "application/json")
            c.outputStream.use { it.write(ask) }
            val code = c.responseCode
            if (code == 404) return null
            if (code != 200) { quiet = System.currentTimeMillis() + 5 * 60_000; throw IOException("Answered $code") }
            val r = JSONObject(String(c.inputStream.use { it.most(20_000) }))
            if (r.has("fallback")) return null
            val p = r.getJSONObject("location"); val la = p.getDouble("lat"); val lo = p.getDouble("lng")
            if (!(la in -90.0..90.0 && lo in -180.0..180.0)) throw IOException("No such place")
            return Triple(la, lo, r.optDouble("accuracy", 0.0).takeIf { it in 1.0..200_000.0 } ?: 1000.0)
        } catch (e: IOException) { throw Cant("The open map can’t be reached") } catch (e: org.json.JSONException) { throw Cant("The open map gave no answer that makes sense") } finally { c.disconnect() }
    }
}
