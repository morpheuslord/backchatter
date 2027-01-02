package app.backchatter

/**
 * Reads what a Bluetooth advertisement says, from published formats only. Everything in the air is hostile, so every
 * decoder bounds its reads and never throws. What a format doesn't explain is listed in [Decoded.unknown] as "from..to:
 * label", never guessed. A rotating or encrypted id is kept under its own name and marked as rotating, not invented.
 *
 * Specs checked against:
 *  - Bluetooth SIG Assigned Numbers: 16-bit member UUIDs and company ids (0x004c Apple, 0xfeaa Google/Eddystone,
 *    0xfeed/0xfeec Tile, 0xfd5a Samsung, 0xfe2c Google).
 *  - Apple iBeacon (type 0x02, len 0x15): 16-byte UUID, major, minor (both big-endian), 1-byte measured power.
 *  - Apple Find My offline finding (type 0x12, 25 bytes): status byte, 22 key bytes, key-bit byte, hint. Battery in the
 *    two high bits of status, separated state from the type. Layout from Heinrich et al. "Who Can Find My Devices?"
 *    (USENIX Security 2021) and the OpenHaystack project.
 *  - Google Eddystone (github.com/google/eddystone): UID, URL, TLM, EID, eTLM frames.
 */
object Advert {
    class Decoded(val maker: String?, val fields: Map<String, Any?>, val unknown: List<String>, val tag: Boolean)

    private const val HEX = "0123456789abcdef"
    fun hex(b: ByteArray, from: Int = 0, to: Int = b.size): String {
        val s = StringBuilder()
        for (i in from until to.coerceAtMost(b.size)) { val v = b[i].toInt() and 255; s.append(HEX[v shr 4]).append(HEX[v and 15]) }
        return s.toString()
    }

    private fun u(b: ByteArray, i: Int) = b[i].toInt() and 255
    private fun be16(b: ByteArray, i: Int) = (u(b, i) shl 8) or u(b, i + 1)
    private fun be32(b: ByteArray, i: Int) = (u(b, i).toLong() shl 24) or (u(b, i + 1).toLong() shl 16) or (u(b, i + 2).toLong() shl 8) or u(b, i + 3).toLong()

    /** Reads whole broadcasts: length, kind and contents, one after the other. */
    fun read(broadcasts: List<ByteArray>): Decoded {
        val makers = HashMap<Int, ByteArray>(); val data = HashMap<String, ByteArray>(); val ids = ArrayList<String>()
        for (b in broadcasts) {
            var i = 0
            while (i + 1 < b.size) {
                val n = u(b, i); if (n == 0 || i + 1 + n > b.size) break
                val v = b.copyOfRange(i + 2, i + 1 + n)
                when (u(b, i + 1)) {
                    0x02, 0x03 -> for (k in 0 until v.size / 2) ids += "%02x%02x".format(u(v, k * 2 + 1), u(v, k * 2))
                    0x16 -> if (v.size >= 2) data["%02x%02x".format(u(v, 1), u(v, 0))] = v.copyOfRange(2, v.size)
                    0xff -> if (v.size >= 2) makers[u(v, 0) or (u(v, 1) shl 8)] = v.copyOfRange(2, v.size)
                }
                i += 1 + n
            }
        }
        return read(makers, data, ids)
    }

    /**
     * [manufacturer] maps a company id to its bytes, [serviceData] maps a 16-bit service UUID (4 lowercase hex chars)
     * to its bytes, [serviceUuids] lists the 16-bit UUIDs advertised without data.
     */
    fun read(manufacturer: Map<Int, ByteArray>, serviceData: Map<String, ByteArray>, serviceUuids: List<String>): Decoded {
        val fields = LinkedHashMap<String, Any?>()
        val unknown = ArrayList<String>()
        var maker: String? = null
        var tag = false

        manufacturer[0x004c]?.let { apple(it, fields, unknown).let { t -> maker = "Apple"; if (t) tag = true } }

        val sd = serviceData.mapValues { it.value }
        val ids = sd.keys + serviceUuids
        when {
            "feaa" in sd -> { maker = maker ?: "Google"; eddystone(sd["feaa"]!!, fields, unknown) }
            "feed" in ids || "feec" in ids -> { maker = "Tile"; tag = true; fields["tile"] = true; sd["feed"]?.let { unknown += "0..${it.size}: Tile id (rotating, format not public)" } ?: sd["feec"]?.let { unknown += "0..${it.size}: Tile id (rotating, format not public)" } }
            "fd5a" in ids -> { maker = "Samsung"; tag = true; fields["samsung_smarttag"] = true; sd["fd5a"]?.let { samsung(it, fields, unknown) } }
            "fe2c" in ids -> { maker = "Google"; sd["fe2c"]?.let { d -> fields["google_fastpair"] = true; if (d.isNotEmpty()) unknown += "0..${d.size}: Fast Pair model or account id (rotating)" } }
        }

        // Any manufacturer block we didn't read gets listed so nothing silently disappears.
        for ((co, b) in manufacturer) if (co != 0x004c && b.isNotEmpty()) unknown += "company %04x: %d bytes not read".format(co, b.size)
        return Decoded(maker, fields, unknown, tag)
    }

    // ---- Apple ----

    /** Apple packs one or more [type][len][value] blocks. Returns true if a tracker (Find My) was among them. */
    private fun apple(b: ByteArray, fields: MutableMap<String, Any?>, unknown: MutableList<String>): Boolean {
        var i = 0; var tag = false
        while (i + 2 <= b.size) {
            val type = u(b, i); val len = u(b, i + 1); val from = i + 2
            if (len == 0 && type == 0) break
            val end = (from + len).coerceAtMost(b.size)
            val v = b.copyOfRange(from, end)
            when (type) {
                0x02 -> ibeacon(v, fields, unknown)
                0x12 -> { findMy(v, fields, unknown); tag = true }
                0x10 -> { fields["apple_nearby"] = true; if (v.isNotEmpty()) unknown += "apple 0x10: ${v.size} bytes (nearby info, encrypted)" }
                else -> if (v.isNotEmpty()) unknown += "apple 0x%02x: %d bytes (not read)".format(type, v.size)
            }
            if (len == 0) break
            i = from + len
        }
        return tag
    }

    private fun ibeacon(v: ByteArray, fields: MutableMap<String, Any?>, unknown: MutableList<String>) {
        if (v.size < 21) { unknown += "ibeacon: ${v.size} bytes, too short"; return }
        fields["beacon"] = "iBeacon"
        fields["uuid"] = hex(v, 0, 16)
        fields["major"] = be16(v, 16)
        fields["minor"] = be16(v, 18)
        if (v.size >= 21) fields["power"] = v[20].toInt()
    }

    private val BATTERY = arrayOf("full", "medium", "low", "critically low")
    private fun findMy(v: ByteArray, fields: MutableMap<String, Any?>, unknown: MutableList<String>) {
        fields["apple"] = "Find My"
        fields["away"] = true
        if (v.isEmpty()) return
        val status = u(v, 0)
        fields["battery"] = BATTERY[status shr 6]
        fields["battery_code"] = status shr 6
        fields["status"] = hex(v, 0, 1)
        // The public key bytes change about every 15 minutes, so they are an id that rotates, not a fixed one.
        if (v.size >= 23) fields["key"] = hex(v, 1, 23).also { fields["key_rotating"] = true }
        if (v.size >= 24) fields["key_bits"] = u(v, 23)
        if (v.size >= 25) fields["hint"] = u(v, 24)
        if (v.size > 25) unknown += "findmy 25..${v.size}: extra bytes (not read)"
    }

    // ---- Eddystone (Google) ----

    private val URL_SCHEME = arrayOf("http://www.", "https://www.", "http://", "https://")
    private val URL_EXT = arrayOf(".com/", ".org/", ".edu/", ".net/", ".info/", ".biz/", ".gov/", ".com", ".org", ".edu", ".net", ".info", ".biz", ".gov")

    private fun eddystone(d: ByteArray, fields: MutableMap<String, Any?>, unknown: MutableList<String>) {
        if (d.isEmpty()) { fields["eddystone"] = true; return }
        when (u(d, 0)) {
            0x00 -> { fields["eddystone"] = "UID"; if (d.size >= 2) fields["tx0m"] = d[1].toInt(); if (d.size >= 18) { fields["namespace"] = hex(d, 2, 12); fields["instance"] = hex(d, 12, 18) } else unknown += "eddystone-uid: ${d.size} bytes, short" }
            0x10 -> { fields["eddystone"] = "URL"; if (d.size >= 2) fields["tx0m"] = d[1].toInt(); fields["url"] = url(d) }
            0x20 -> tlm(d, fields, unknown)
            0x30 -> { fields["eddystone"] = "EID"; if (d.size >= 2) fields["tx0m"] = d[1].toInt(); if (d.size >= 10) fields["eid"] = hex(d, 2, 10).also { fields["eid_rotating"] = true } }
            0x40 -> { fields["eddystone"] = "eTLM"; if (d.size > 1) unknown += "eddystone-etlm 1..${d.size}: encrypted telemetry" }
            else -> { fields["eddystone"] = true; unknown += "eddystone 0x%02x: %d bytes (unknown frame)".format(u(d, 0), d.size) }
        }
    }

    private fun url(d: ByteArray): String {
        val s = StringBuilder()
        if (d.size >= 3) s.append(URL_SCHEME.getOrElse(u(d, 2)) { "" })
        for (i in 3 until d.size) { val c = u(d, i); if (c < URL_EXT.size) s.append(URL_EXT[c]) else if (c in 0x20..0x7e) s.append(c.toChar()) else s.append('?') }
        return s.toString()
    }

    private fun tlm(d: ByteArray, fields: MutableMap<String, Any?>, unknown: MutableList<String>) {
        fields["eddystone"] = "TLM"
        if (d.size < 14) { unknown += "eddystone-tlm: ${d.size} bytes, short"; return }
        fields["battery_mv"] = be16(d, 2)
        // Temperature is 8.8 fixed point, signed.
        fields["temp_c"] = (be16(d, 4).toShort().toInt()) / 256.0
        fields["adv_count"] = be32(d, 6)
        fields["uptime_s"] = be32(d, 10) / 10.0
    }

    // ---- Samsung ----

    private fun samsung(d: ByteArray, fields: MutableMap<String, Any?>, unknown: MutableList<String>) {
        // Only the member UUID is public; the payload is a rotating privacy id.
        if (d.isNotEmpty()) { fields["region"] = hex(d, 0, 1); unknown += "1..${d.size}: SmartTag id (rotating, format not public)" }
    }
}
