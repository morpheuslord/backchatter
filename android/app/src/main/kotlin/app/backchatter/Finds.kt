package app.backchatter

import org.json.JSONArray
import org.json.JSONObject
import java.util.TreeMap
import kotlin.math.hypot

/** Part of a spectrum or of a recording of the air, as the board sends it. The format is in firmware/PROTOCOL.md. */
class Samples(val source: Int, val raw: Boolean, val loud: Boolean, val skipped: Boolean, val shot: Long, val center: Long, val rate: Long, val total: Int, val first: Int, val count: Int, val data: ByteArray, /** The radio's own clock, in microseconds. */ val us: Long = 0) {
    companion object {
        const val HEAD = 40
        /** More than any source has today. A broken board must not make the phone hold more. */
        const val MOST = 1 shl 17
        fun of(p: ByteArray): Samples? {
            if (p.size < HEAD) return null
            fun n(at: Int, size: Int) = (0 until size).fold(0L) { a, i -> a or ((p[at + i].toLong() and 255) shl (8 * i)) }
            val format = n(1, 1).toInt(); val flags = n(2, 2).toInt()
            val total = n(28, 4); val first = n(32, 4); val count = n(36, 4)
            if (format !in 1..2 || total !in 1..MOST || count !in 1..total || first + count > total || n(24, 4) == 0L) return null
            if (count * (if (format == 2) 4 else 1) != (p.size - HEAD).toLong()) return null
            return Samples(n(0, 1).toInt(), format == 2, flags and 1 != 0, flags and 2 != 0, n(4, 4), n(16, 8), n(24, 4), total.toInt(), first.toInt(), count.toInt(), p.copyOfRange(HEAD, p.size), n(8, 8))
        }
    }
}

/** What the board's jobs found, put together from its messages. Every list has an end, because a broken board could talk forever. */
class Finds {
    private val nets = LinkedHashMap<String, Map<String, Any?>>()
    private val devices = LinkedHashMap<String, Map<String, Any?>>()
    private val ble = LinkedHashMap<String, Map<String, Any?>>()
    private val gatt = ArrayList<Map<String, Any?>>()
    private val tags = LinkedHashMap<String, Map<String, Any?>>()
    private val blocks = TreeMap<Int, Map<String, Any?>>()
    private val wrote = TreeMap<Int, String>()
    private var stranger: String? = null
    private var spectrum: Map<String, Any?>? = null
    private var shot: Map<String, Any?>? = null
    var shots = 0; private set
    private var part: Samples? = null
    private var buf = ByteArray(0)
    private var have = 0

    /** Key messages of the network that is being captured. */
    val shakes = Shakes()

    fun clear() { shakes.clear(); nets.clear(); devices.clear(); ble.clear(); gatt.clear(); tags.clear(); blocks.clear(); wrote.clear(); stranger = null; spectrum = null; shot = null; shots = 0; part = null; buf = ByteArray(0); have = 0 }

    /** Takes one event. Returns what to call it when it's something new, and null when it isn't or doesn't belong here. */
    fun event(e: JSONObject): String? {
        fun s(k: String) = if (e.isNull(k)) null else Claims.clean(e.optString(k))
        fun n(k: String) = if (e.isNull(k)) null else e.optInt(k)
        fun hex(k: String, most: Int) = s(k)?.takeIf { it.length <= most && HEX.matches(it) }
        when (val ev = e.optString("ev")) {
            "wifi.ap", "zigbee.pan" -> {
                val key = s(if (ev == "wifi.ap") "bssid" else "pan")?.takeIf(KEY::matches) ?: return null
                return put(nets, key, MANY, ev) { mapOf("key" to key, "wifi" to (ev == "wifi.ap"), "name" to s("ssid"), "hidden" to e.optBoolean("hidden"), "channel" to e.optInt("channel"), "level" to e.optInt("rssi"), "security" to s("security"), "tkip" to e.optBoolean("tkip"), "wps" to e.optBoolean("wps"), "pmf" to s("pmf"), "frames" to e.optLong("frames")) }
            }
            "wifi.device" -> {
                val key = s("address")?.takeIf(KEY::matches) ?: return null
                return put(devices, key, MANY, ev) { was ->
                    val asks = was?.get("asks") as? List<*> ?: emptyList<String>()
                    val ask = s("asks_for")
                    mapOf("key" to key, "net" to (s("bssid")?.takeIf(KEY::matches) ?: was?.get("net")), "channel" to e.optInt("channel"), "level" to (n("rssi") ?: was?.get("level")), "random" to e.optBoolean("random"), "asks" to if (ask == null || ask in asks || asks.size >= 12) asks else asks + ask, "frames" to e.optLong("frames"))
                }
            }
            "ble.device" -> {
                val key = s("address")?.takeIf(KEY::matches) ?: return null
                return put(ble, key, MANY, ev) { was ->
                    val answer = e.optBoolean("response"); val data = hex("data", 510)
                    val first = if (answer) was?.get("data") as String? else data ?: was?.get("data") as String?
                    val second = if (answer) data ?: was?.get("answer") as String? else was?.get("answer") as String?
                    val d = Advert.read(listOfNotNull(first, second).map(::bytes))
                    val services = e.optJSONArray("services").strings(24, 36) + (was?.get("services") as? List<*>).orEmpty().filterIsInstance<String>()
                    mapOf(
                        "key" to key, "type" to (if (s("addr_type") == "public") "public" else "random"), "level" to e.optInt("rssi"), "reads" to (e.optBoolean("connectable") || was?.get("reads") == true),
                        "name" to (s("name") ?: was?.get("name")), "company" to (s("company") ?: was?.get("company")), "services" to services.distinct().take(24), "tx" to (n("tx_power") ?: was?.get("tx")),
                        "data" to first, "answer" to second, "frames" to e.optLong("frames"), "maker" to d.maker, "tag" to d.tag, "fields" to d.fields,
                    )
                }
            }
            "ble.gatt" -> {
                if (gatt.size >= 600) return null
                val what = s("what") ?: return null
                gatt += mapOf("what" to what, "handle" to e.optInt("handle"), "uuid" to s("uuid")?.take(36), "can" to e.optJSONArray("can").strings(12, 20), "data" to hex("data", 1100))
                return if (what == "value") null else "$ev $what"
            }
            "rfid.tag" -> {
                val uid = s("uid")?.takeIf(UID::matches) ?: return null
                val come = e.optBoolean("here")
                // Not the card this job is for. The board leaves it alone and goes on waiting, so it isn't a find.
                if (e.optBoolean("other")) { stranger = if (come) uid else null; return "$ev other" }
                stranger = null
                if (!come && uid !in tags) return null
                put(tags, uid, 60, ev) { was -> if (!come) was!! + ("here" to false) else mapOf("uid" to uid, "type" to s("type"), "blocks" to e.optInt("blocks").coerceIn(0, 256), "size" to e.optInt("block_bytes").coerceIn(0, 16), "atqa" to s("atqa"), "sak" to s("sak"), "here" to true) }
                return "$ev ${if (come) uid else "left"}"
            }
            "rfid.block" -> {
                val b = e.optInt("block", -1).takeIf { it in 0..255 } ?: return null
                blocks[b] = mapOf("block" to b, "data" to hex("data", 32), "key" to hex("key", 12), "type" to s("key_type")?.takeIf { it == "a" || it == "b" })
            }
            "rfid.wrote" -> { val b = e.optInt("block", -1).takeIf { it in 0..255 } ?: return null; wrote[b] = hex("data", 32).orEmpty(); return "$ev $b" }
        }
        return null
    }

    private fun put(l: LinkedHashMap<String, Map<String, Any?>>, key: String, most: Int, ev: String, make: (Map<String, Any?>?) -> Map<String, Any?>): String? {
        val was = l[key]
        if (was == null && l.size >= most) return null
        l[key] = make(was)
        return if (was == null) "$ev $key" else null
    }

    /** Joins the parts of a snapshot. Gives the samples of a whole recording back, for its file. A snapshot with a part missing is left out. */
    fun samples(s: Samples): ByteArray? {
        val each = if (s.raw) 4 else 1; val p = part
        if (s.first == 0) { part = s; have = 0; buf = ByteArray(s.total * each) }
        else if (p == null || p.shot != s.shot || p.raw != s.raw || p.total != s.total || have != s.first) { part = null; return null }
        s.data.copyInto(buf, have * each); have += s.count
        if (have < s.total) return null
        part = null; shots++
        val head = mapOf("n" to s.shot, "source" to s.source, "center" to s.center, "rate" to s.rate, "total" to s.total, "loud" to s.loud, "skipped" to s.skipped)
        if (!s.raw) { spectrum = head + ("values" to buf); return null }
        val top = Spectrum.full(s.source); val b = buf
        // The board sends no spectra while it records, so they are worked out here.
        spectrum = head + mapOf("values" to Spectrum.of(b, top), "loud" to (0 until b.size step 2).any { i -> val v = (b[i].toInt() and 255) or (b[i + 1].toInt() shl 8); v >= top - 1 || v <= -top })
        shot = head + ("wave" to wave(b))
        return buf
    }

    fun nets() = nets.values.toList()
    fun state(): Map<String, Any?> = mapOf(
        "shakes" to shakes.state(),
        "found" to nets.values.sortedByDescending { it["level"] as Int }, "devices" to devices.values.sortedByDescending { it["level"] as Int? ?: -200 }, "ble" to ble.values.sortedByDescending { it["level"] as Int },
        "gatt" to gatt.toList(), "tags" to tags.values.sortedByDescending { it["here"] == true }, "blocks" to blocks.values.toList(), "wrote" to wrote.keys.toList(), "stranger" to stranger, "spectrum" to spectrum, "shot" to shot, "shots" to shots,
    )

    /** What is kept of a run. What was on a card stays in its own file on the phone. */
    fun kept(): Map<String, Any?> = mapOf("found" to nets()) + mapOf("devices" to devices.values.toList(), "ble" to ble.values.toList(), "gatt" to gatt.toList(), "tags" to tags.values.toList(), "blocks" to blocks.size, "wrote" to wrote.keys.toList(), "shots" to shots).filterValues { it != 0 && it != emptyList<Any>() }

    /** The card that was read, for its file. Null when nothing of it could be read. */
    fun card(): JSONObject? {
        val t = tags.values.lastOrNull() ?: return null
        if (blocks.values.none { it["data"] != null }) return null
        return JSONObject().put("uid", t["uid"]).put("type", t["type"]).put("blocks", t["blocks"]).put("block_bytes", t["size"]).put("atqa", t["atqa"]).put("sak", t["sak"])
            .put("read", JSONArray().apply { blocks.values.forEach { b -> put(JSONObject().put("block", b["block"]).put("data", b["data"] ?: JSONObject.NULL).put("key", b["key"] ?: JSONObject.NULL).put("key_type", b["type"] ?: JSONObject.NULL)) } })
    }

    /** How a run ended, in one line. */
    fun line(op: String, name: String, frames: Long, progress: Map<String, Any?>): String {
        fun many(n: Number, one: String) = "$n $one${if (n.toLong() == 1L) "" else "s"}"
        val tag = tags.values.lastOrNull()?.get("uid")
        return when (op) {
            "wifi.survey", "zigbee.survey" -> "${many(nets.size, "network")} found"
            "wifi.devices" -> "${many(devices.size, "device")} found, ${many(nets.size, "network")}"
            "wifi.monitor" -> "${many(frames, "frame")} heard"
            "wifi.send" -> { val bad = progress["unsent"] as? Long ?: 0; "${many(progress["sent"] as? Long ?: 0, "frame")} sent" + if (bad > 0) ", $bad didn’t go out" else "" }
            "ble.scan" -> "${many(ble.size, "Bluetooth device")} found"
            "ble.read" -> if (gatt.none { it["what"] == "connected" }) "${name.ifEmpty { "The device" }} didn’t let the board connect" else "${many(gatt.count { it["what"] == "value" }, "value")} read from ${name.ifEmpty { "a Bluetooth device" }}"
            "ble.advertise" -> "Broadcast ${name.ifEmpty { "over Bluetooth" }}"
            "rfid.scan" -> "${many(tags.size, "card")} seen"
            "rfid.read" -> if (tag == null) "No card was read" else "${blocks.values.count { it["data"] != null }} of ${blocks.size} blocks read from card $tag"
            "rfid.write" -> if (wrote.isEmpty()) "Nothing was written" else "${many(wrote.size, "block")} written to card ${name.ifEmpty { "$tag" }}"
            "sdr.spectrum" -> "Watched the air, ${many(shots, "spectrum").replace("spectrums", "spectra")}"
            "sdr.capture" -> "${many(shots, "recording")} of the air"
            else -> "${many(frames, "frame")} from ${name.ifEmpty { "one network" }}"
        }
    }

    companion object {
        private const val MANY = 300
        private val KEY = Regex("([0-9a-f]{2}:){5}[0-9a-f]{2}|0x[0-9a-f]{4}")
        private val UID = Regex("([0-9a-f]{2}){4,10}")
        private val HEX = Regex("([0-9a-f]{2})*")
        /** What a run's ending means. The board's own word for it is the key. */
        val ENDS = mapOf(
            "no_reader" to "The RC522 reader doesn’t answer. Check its wires.", "no_tag" to "No card came near the reader in 30 seconds.", "wrong_tag" to "Another card was on the reader, so nothing was written.",
            "no_key" to "None of the keys opens this card.", "not_supported" to "The board leaves this card or block alone.",
        )
        fun bytes(s: String) = ByteArray(s.length / 2) { s.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
        private fun JSONArray?.strings(most: Int, long: Int): List<String> = if (this == null) emptyList() else (0 until minOf(length(), most)).mapNotNull { Claims.clean(optString(it))?.take(long) }

        /** How strong the signal was over the time of a recording, as up to 240 steps from 0 to 1000. */
        fun wave(cs16: ByteArray): List<Int> {
            val n = cs16.size / 4; val steps = minOf(240, n)
            fun v(i: Int) = ((cs16[i].toInt() and 255) or (cs16[i + 1].toInt() shl 8)).toDouble()
            val peak = DoubleArray(steps)
            for (i in 0 until n) { val s = (i.toLong() * steps / n).toInt(); peak[s] = maxOf(peak[s], hypot(v(i * 4), v(i * 4 + 2))) }
            val top = peak.maxOrNull()?.takeIf { it > 0 } ?: 1.0
            return peak.map { (it / top * 1000).toInt() }
        }

        /**
         * A card's file as the plain image other tools take (.mfd, .bin). Key A is never given away by a card, so it is put back
         * where it's known. Null when a block or a key is missing, because the image would then say something untrue.
         */
        fun image(card: JSONObject): ByteArray? {
            val size = card.optInt("block_bytes"); val n = card.optInt("blocks"); val read = card.optJSONArray("read") ?: return null
            if (size !in setOf(4, 16) || n !in 1..256) return null
            val out = ByteArray(size * n); val done = BooleanArray(n)
            for (i in 0 until read.length()) {
                val b = read.getJSONObject(i); val at = b.optInt("block", -1)
                if (at !in 0 until n || b.isNull("data")) return null
                val data = bytes(b.getString("data")); if (data.size != size) return null
                if (size == 16 && trailer(at)) { if (b.isNull("key") || b.optString("key_type") != "a") return null; bytes(b.getString("key")).copyInto(data) }
                data.copyInto(out, at * size); done[at] = true
            }
            return out.takeIf { done.all { it } }
        }
        /** The last block of each sector holds its keys. The first 32 sectors have 4 blocks, the rest 16. */
        fun trailer(block: Int) = if (block < 128) block % 4 == 3 else block % 16 == 15
    }
}
