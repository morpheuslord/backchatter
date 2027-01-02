package app.backchatter

/** What a Wi-Fi network announces about its protection, from the elements of its beacon. */
object Beacon {
    /** [l] holds each element's number and bytes. Says nothing about what isn't announced. */
    fun read(l: List<Pair<Int, ByteArray>>): Map<String, Any?> {
        var tkip = false; var wps = false; var pmf: String? = null
        for ((id, b) in l) {
            fun is4(at: Int, vararg v: Int) = at + 4 <= b.size && v.indices.all { b[at + it].toInt() and 255 == v[it] }
            fun two(at: Int) = (b[at].toInt() and 255) or ((b[at + 1].toInt() and 255) shl 8)
            val wpa = id == 221 && is4(0, 0, 0x50, 0xf2, 1)
            if (id == 221 && is4(0, 0, 0x50, 0xf2, 4)) wps = true
            if (id != 48 && !wpa) continue
            val own = if (wpa) intArrayOf(0, 0x50, 0xf2, 2) else intArrayOf(0, 0x0f, 0xac, 2)
            var at = if (wpa) 6 else 2
            if (is4(at, *own)) tkip = true
            at += 4
            if (at + 2 > b.size) { if (!wpa) pmf = "none"; continue }
            val n = two(at); at += 2
            for (i in 0 until n) if (is4(at + 4 * i, *own)) tkip = true
            if (wpa) continue
            at += 4 * n
            if (at + 2 <= b.size) at += 2 + 4 * two(at)
            pmf = if (at + 2 > b.size) "none" else two(at).let { if (it and 0x40 != 0) "required" else if (it and 0x80 != 0) "optional" else "none" }
        }
        return mapOf("tkip" to tkip, "wps" to wps, "pmf" to pmf)
    }
}
