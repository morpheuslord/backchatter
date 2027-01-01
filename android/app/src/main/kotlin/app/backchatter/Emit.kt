package app.backchatter

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

/**
 * How the Bluetooth, NFC and Wi-Fi-link tools hand a record to the owner's server. It goes now if the server can be
 * reached, or it is stored and sent when it can, and removed once the server confirms. It goes only while the owner's
 * switch for the group is on, and for Bluetooth only while the server says it takes Bluetooth. Places are rounded when
 * the owner asked. The tool keeps its own table row (which has its own retention); this is only the copy that leaves.
 *
 * A tool calls, for each reading worth keeping on the server:
 *
 *     Emit.record(ctx, store, group = "ble", kind = "ble.seen", id = <stable uuid>, at = <ms>, body = mapOf(...))
 *
 * Groups: "ble" for ble_seen (kind "ble.seen", gated on the server taking it), "wifi" for wifi_link (kind "wifi.link"),
 * "nfc" for an nfc read (kind "nfc.read"). [id] is a stable UUID; sending the same id again with a higher [rev]
 * replaces the one still waiting, and on the server the newer one wins. [place] is a map with lat and lon, or null.
 * [sealed] is standard-base64 contents sealed to the contents key, or null.
 */
object Emit {
    /** Groups the server must advertise before anything is sent, by the name it lists in `takes`. */
    private val GATED = mapOf("ble" to "ble", "wifi" to "wifi.link")

    /** Returns whether the record was taken for sending. False means the switch is off or the server doesn't take it. */
    fun record(
        c: Context, store: Store, group: String, kind: String, id: String, at: Long, body: Map<String, Any?>,
        place: Map<String, Any?>? = null, labels: List<String>? = null, rev: Long? = null, sealed: String? = null,
    ): Boolean {
        if (!Link.sends(c, group)) return false
        GATED[group]?.let { if (!Link.takes(c, it)) return false }
        val line = JSONObject().put("id", id).put("kind", kind).put("v", 1).put("at", at)
        rev?.let { line.put("rev", it) }
        spot(place, Link.option(c, "round"))?.let { line.put("place", it) }
        labels?.let { line.put("labels", JSONArray(it)) }
        sealed?.let { line.put("sealed", it) }
        line.put("body", Queue.json(body.filterValues { it != null }).let { if (Link.option(c, "round")) Queue.blur(it) else it })
        Link.queue(store).hold(group, id, at, line.toString())
        Sender.wake(c)
        return true
    }

    private fun spot(place: Map<String, Any?>?, round: Boolean): JSONObject? {
        val a = (place?.get("lat") as? Number)?.toDouble() ?: return null
        val b = (place["lon"] as? Number)?.toDouble() ?: return null
        return if (round) JSONObject().put("lat", Math.round(a * 100) / 100.0).put("lon", Math.round(b * 100) / 100.0).put("rounded_m", 1000)
        else JSONObject().put("lat", a).put("lon", b)
    }
}
