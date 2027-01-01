package app.backchatter

import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.ConcurrentHashMap

/**
 * The live view of a running scan, as lines for the live copy. While a tool runs it calls [saw] about four times a
 * second with what it has; the newest replaces the waiting one, so nothing piles up. [lines] turns the newest state of
 * each running tool into one scan line, newest only. A scan line has no id and the server never stores it.
 *
 * The items match the stored sat.seen, tower.seen and wifi.seen records. Bluetooth is never a scan line. The owner's
 * switches still say which kinds go, and whether places are rounded.
 */
object Scans {
    private val state = ConcurrentHashMap<String, MutableMap<String, Any?>>()
    private val ending = ConcurrentHashMap.newKeySet<String>()

    private val NETS = mapOf("2G" to "GSM", "3G" to "WCDMA", "4G" to "LTE", "5G" to "NR")
    private val SKY = setOf("GPS", "GLONASS", "Galileo", "BeiDou", "QZSS", "SBAS")
    private const val CAP = 64 * 1024

    /** Which switch a running tool belongs to, or null when it is never sent live (Bluetooth). */
    fun group(tool: String): String? = when (tool) { "ble" -> null; "sat", "cell", "wifi" -> tool; else -> "runs" }

    /** A running tool reported newer results. Merges them over what it had, dropping nothing but the oldest of a key. */
    fun saw(tool: String, more: Map<String, Any?>) {
        if (group(tool) == null) return
        ending.remove(tool)
        val m = state.getOrPut(tool) { HashMap() }
        synchronized(m) { for ((k, v) in more) if (v == null) m.remove(k) else m[k] = v }
    }

    /** The tool stopped; its next line carries ended, then it is forgotten. */
    fun ended(tool: String) { if (state.containsKey(tool)) ending += tool }

    /** Whether any tool that can be sent live is running. */
    fun active(): Boolean = state.keys.any { group(it) != null }

    fun clear() { state.clear(); ending.clear() }

    /**
     * One line per running tool whose group [on] allows, newest only, each at most 64 KB. [round] rounds places. A
     * tool that has ended gets its line with "ended" and is then forgotten.
     */
    fun lines(on: (String) -> Boolean, round: Boolean, at: Long = System.currentTimeMillis()): List<String> {
        val out = ArrayList<String>()
        for (tool in state.keys.toList()) {
            val m = state[tool]?.let { synchronized(it) { HashMap(it) } } ?: continue
            val g = group(tool) ?: continue
            val done = tool in ending
            if (on(g)) body(tool, m, round)?.let { (body, place) ->
                val o = JSONObject().put("kind", "scan").put("tool", tool).put("at", at)
                place?.let { o.put("place", it) }
                o.put("body", fit(body))
                if (done) o.put("ended", true)
                out += o.toString()
            }
            if (done) { state.remove(tool); ending.remove(tool) }
        }
        return out
    }

    /** The body and place of one tool's current state, or null when there is nothing to show yet. */
    private fun body(tool: String, m: Map<String, Any?>, round: Boolean): Pair<JSONObject, JSONObject?>? {
        fun list(k: String) = m[k] as? List<*>
        fun num(v: Any?) = v as? Number
        fun d(v: Any?) = num(v)?.toDouble()
        val place = place(m["lat"], m["lon"], round)
        return when (tool) {
            "sat" -> {
                val l = list("sats") ?: return null
                val sats = JSONArray()
                for (s in l) { val x = s as? Map<*, *> ?: continue
                    if (x["sys"] !in SKY || (d(x["db"]) ?: 0.0) <= 0) continue
                    sats.put(JSONObject().put("system", x["sys"]).put("svid", x["id"]).put("cn0", d(x["db"])).put("az", d(x["az"])).put("el", d(x["el"])).put("used", x["used"] == true))
                }
                JSONObject().put("sats", sats) to place
            }
            "cell" -> {
                val l = list("towers") ?: return null
                val cells = JSONArray()
                for (c in l) { val x = c as? Map<*, *> ?: continue
                    if (x["gone"] == true) continue
                    cells.put(JSONObject().put("radio", NETS[x["gen"]] ?: x["gen"]).put("mcc", x["mcc"]).put("mnc", x["mnc"]).put("tac", x["area"]).put("cid", x["cell"]).put("dbm", x["level"]).put("operator", x["operator"]))
                }
                JSONObject().put("cells", cells) to place
            }
            "wifi" -> {
                val l = list("nets") ?: return null
                val nets = JSONArray()
                for (n in l) { val x = n as? Map<*, *> ?: continue
                    if (x["gone"] == true) continue
                    nets.put(JSONObject().put("ssid", x["ssid"]).put("bssid", x["bssid"]).put("channel", x["channel"]).put("dbm", x["level"]).put("security", x["security"]))
                }
                JSONObject().put("networks", nets) to place
            }
            else -> JSONObject().put("title", m["title"] ?: tool).put("detail", m["now"] ?: m["detail"]) to place
        }
    }

    private fun place(lat: Any?, lon: Any?, round: Boolean): JSONObject? {
        val a = (lat as? Number)?.toDouble() ?: return null
        val b = (lon as? Number)?.toDouble() ?: return null
        return if (round) JSONObject().put("lat", Math.round(a * 100) / 100.0).put("lon", Math.round(b * 100) / 100.0).put("rounded_m", 1000)
        else JSONObject().put("lat", a).put("lon", b)
    }

    /** Cuts a list body down until the line fits 64 KB, dropping the tail of whichever list it holds. */
    private fun fit(body: JSONObject): JSONObject {
        val key = listOf("sats", "cells", "networks").firstOrNull { body.has(it) } ?: return body
        var arr = body.getJSONArray(key)
        while (body.toString().length > CAP && arr.length() > 0) {
            val cut = JSONArray(); for (i in 0 until arr.length() / 2) cut.put(arr.get(i))
            arr = cut; body.put(key, arr)
        }
        return body
    }
}
