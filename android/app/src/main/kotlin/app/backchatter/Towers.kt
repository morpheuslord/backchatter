package app.backchatter

import org.json.JSONObject
import kotlin.math.asin
import kotlin.math.cos
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * What is remembered about cell towers. One that says who it is stays under 'cell' in the table seen. A neighbour that
 * only shows its channel and code stays under 'near', which never goes to the server and never counts as a known tower.
 */
object Towers {
    /** The same channel and code are used again some way off. Within this many metres they count as the same neighbour. */
    private const val SAME = 5_000.0
    private const val NONE = -140

    /** The full number of a tower, or null when it didn't give one. */
    fun key(t: Map<String, Any?>) = if (t["cell"] == null) null else "${t["mcc"]}-${t["mnc"]}-${t["area"]}-${t["cell"]}"
    fun mark(t: Map<String, Any?>) = "${t["gen"]} ${t["channel"]} ${t["code"]}"
    fun id(t: Map<String, Any?>) = key(t) ?: mark(t)

    fun metres(la: Double, lo: Double, lb: Double, ob: Double): Double {
        val k = Math.PI / 180
        return 12_742_000 * asin(sqrt((sin((lb - la) * k / 2).pow(2) + cos(la * k) * cos(lb * k) * sin((ob - lo) * k / 2).pow(2)).coerceAtMost(1.0)))
    }

    /**
     * What all SIMs hear at one moment, as one list. Two SIMs often hear the same tower. One in use counts more than one
     * only heard, and a neighbour that gives no number is dropped when a tower with its channel and code stands beside it.
     */
    fun merge(l: List<Map<String, Any?>>): List<Map<String, Any?>> {
        val known = l.filter { it["cell"] != null }.map(::mark).toSet()
        val out = LinkedHashMap<String, Map<String, Any?>>()
        for (t in l) {
            if (t["cell"] == null && t["own"] != true && t["code"] != null && mark(t) in known) continue
            val was = out[id(t)]
            if (was == null || was["own"] != true && t["own"] == true) out[id(t)] = t
        }
        return out.values.toList()
    }

    /** The key a neighbour without a number is kept under. The same channel and code far away is another one. */
    fun near(db: Db, t: Map<String, Any?>, lat: Double?, lon: Double?): String {
        val base = mark(t)
        val l = db.all("SELECT key, lat, lon FROM seen WHERE kind = 'near' AND (key = ? OR key LIKE ?) ORDER BY last DESC", base, "$base#%")
        if (l.isEmpty()) return base
        if (lat == null || lon == null) return l.first()["key"] as String
        l.firstOrNull { it["lat"] != null && metres(it["lat"] as Double, it["lon"] as Double, lat, lon) < SAME }?.let { return it["key"] as String }
        return (l.firstOrNull { it["lat"] == null }?.get("key") ?: "$base#${l.maxOf { (it["key"] as String).substringAfter('#', "1").toIntOrNull() ?: 1 } + 1}") as String
    }

    /** Remembers a tower and how strong it was. [again] is for one that is still heard in the same look, which counts once. Returns its key, and whether it's new. */
    fun saw(db: Db, t: Map<String, Any?>, now: Long, lat: Double?, lon: Double?, again: Boolean = false): Pair<String, Boolean>? {
        if (t["cell"] == null && t["code"] == null) return null
        val kind = if (t["cell"] == null) "near" else "cell"; val key = key(t) ?: near(db, t, lat, lon)
        val was = db.all("SELECT first, last, n, lat, lon, data FROM seen WHERE kind = ? AND key = ?", kind, key).firstOrNull()
        val old = (was?.get("data") as String?)?.let { runCatching { JSONObject(it) }.getOrNull() }
        val level = (t["level"] as Number).toInt().takeIf { it > NONE }
        val best = listOfNotNull(level, old?.opt("best") as? Int).maxOrNull()
        // One that comes late, from an older result, adds to the record without replacing what is newer.
        val late = was != null && now < was["last"] as Long
        val data = if (late && old != null) old.put("best", best ?: JSONObject.NULL).put("level", old.opt("level") as? Int ?: level ?: JSONObject.NULL)
            else Tools.json(t - setOf("own", "id", "key", "signs", "odd", "sim") + mapOf("level" to (level ?: old?.opt("level") as? Int), "best" to best))
        val a = lat.takeIf { lon != null }; val o = lon.takeIf { lat != null }
        db.run(
            "INSERT OR REPLACE INTO seen(kind, key, first, last, n, lat, lon, data) VALUES(?, ?, ?, ?, ?, ?, ?, ?)", kind, key,
            minOf(now, was?.get("first") as Long? ?: now), maxOf(now, was?.get("last") as Long? ?: 0), (was?.get("n") as Long? ?: 0) + if (again && was != null) 0 else 1,
            if (late) was?.get("lat") ?: a else a ?: was?.get("lat"), if (late) was?.get("lon") ?: o else o ?: was?.get("lon"), data.toString(),
        )
        place(db, kind, key, t, now, lat, lon)
        return key to (was == null)
    }

    /** Adds where it was heard, as [Tools.place] does for networks, with the timing advance that belongs to this place. */
    fun place(db: Db, kind: String, key: String, t: Map<String, Any?>, now: Long, lat: Double?, lon: Double?) {
        if (lat == null || lon == null) return
        val last = db.all("SELECT at, lat, lon FROM place WHERE kind = ? AND key = ? ORDER BY at DESC LIMIT 1", kind, key).firstOrNull()
        if (last == null || now - (last["at"] as Long) > 600_000 || metres(last["lat"] as Double, last["lon"] as Double, lat, lon) > 100)
            db.run("INSERT INTO place(kind, key, at, lat, lon, level, ta) VALUES(?, ?, ?, ?, ?, ?, ?)", kind, key, now, lat, lon, t["level"], t["ta"] ?: t["nta"])
    }

    /** The places something was heard at, one for each spot of about 30 metres, with the strongest reading there. */
    fun places(db: Db, kind: String) = db.all("SELECT key, at, lat, lon, ta, MAX(level) AS level FROM place WHERE kind = ? AND lat IS NOT NULL GROUP BY key, ROUND(lat * 4000), ROUND(lon * 4000) ORDER BY at DESC LIMIT 8000", kind)

    /**
     * Earlier versions kept neighbours without a number only inside the results of each run, and no strength beside a
     * tower. This reads them out of those results, once, so that the history starts with what was heard before.
     */
    @Synchronized fun refill(db: Db) {
        if (db.all("SELECT key FROM seen WHERE kind = 'nearfill'").isNotEmpty()) return
        val ids = db.all("SELECT id FROM run WHERE tool = 'cell' ORDER BY at DESC LIMIT 1500").map { it["id"] }.reversed()
        db.transact {
            for (id in ids) {
                val r = db.all("SELECT at, data FROM run WHERE id = ?", id).firstOrNull() ?: continue
                runCatching { old(db, r["at"] as Long, JSONObject(r["data"] as String)) }
            }
            db.run("INSERT OR REPLACE INTO seen(kind, key, first, last, n, data) VALUES('nearfill', '', 0, ?, 0, '{}')", Long.MAX_VALUE)
        }
    }

    private fun old(db: Db, at: Long, d: JSONObject) {
        val l = d.optJSONArray("towers") ?: return
        val lat = (d.opt("lat") as? Number)?.toDouble(); val lon = (d.opt("lon") as? Number)?.toDouble()
        for (i in 0 until l.length()) {
            val o = l.getJSONObject(i)
            val t = (FIELDS + "level").associateWith { k -> o.opt(k).takeIf { it != JSONObject.NULL } }
            val level = (t["level"] as? Number)?.toInt() ?: continue
            val key = key(t)
            if (key == null) {
                if (t["code"] == null) continue
                // One heard earlier in that run was heard somewhere else than where the run ended.
                val here = o.opt("gone") != true
                saw(db, t, at, lat.takeIf { here }, lon.takeIf { here })
            } else if (level > NONE) {
                val s = db.all("SELECT last, data FROM seen WHERE kind = 'cell' AND key = ?", key).firstOrNull() ?: continue
                val j = runCatching { JSONObject(s["data"] as String) }.getOrNull() ?: continue
                j.put("best", maxOf(level, j.opt("best") as? Int ?: level))
                if (j.opt("level") !is Int || at >= s["last"] as Long) j.put("level", level)
                db.run("UPDATE seen SET data = ? WHERE kind = 'cell' AND key = ?", j.toString(), key)
            }
        }
    }
    private val FIELDS = listOf("gen", "mcc", "mnc", "area", "cell", "code", "channel", "band", "operator", "ta")
}
