package app.backchatter

/** One Wi-Fi data frame, taken apart. [whole] is how long it was in the air, which is more than [d] holds if it was cut short. */
class WifiFrame private constructor(val d: ByteArray, val whole: Int, /** Where its contents start. */ val head: Int) {
    fun u(i: Int) = d[i].toInt() and 255
    private fun address(at: Int) = (at until at + 6).fold(0L) { a, i -> (a shl 8) or u(i).toLong() }
    val cut get() = d.size < whole
    /** To the network, and from it. Both are set between two access points. */
    val up get() = u(1) and 1 != 0
    val down get() = u(1) and 2 != 0
    val more get() = u(1) and 4 != 0
    val again get() = u(1) and 8 != 0
    val closed get() = u(1) and 0x40 != 0
    val one get() = address(4)
    val two get() = address(10)
    val three get() = address(16)
    val four get() = if (up && down) address(24) else 0L
    val number get() = u(22) or (u(23) shl 8)
    private val qos get() = if (u(0) and 0x80 == 0) -1 else if (up && down) 30 else 24
    val tid get() = if (qos < 0) 0 else u(qos) and 15
    /** Several packets in one frame. */
    val bunch get() = qos >= 0 && u(qos) and 0x80 != 0
    /** Who counts its frames with [number]. */
    val line get() = (two shl 5) or if (qos < 0) 16L else tid.toLong()
    /** The device at the other end from [net]. */
    fun peer(net: Long) = if (one == net) two else one
    fun has(net: Long) = one == net || two == net || !up && !down && three == net

    companion object {
        /** Null for everything that carries no data. */
        fun of(d: ByteArray, whole: Int = d.size): WifiFrame? {
            if (d.size < 24) return null
            val a = d[0].toInt() and 255; val b = d[1].toInt() and 255
            if (a and 0x0f != 8 || a and 0x40 != 0) return null
            val qos = a and 0x80 != 0
            val head = 24 + (if (b and 3 == 3) 6 else 0) + (if (qos) 2 else 0) + (if (qos && b and 0x80 != 0) 4 else 0)
            return if (d.size <= head) null else WifiFrame(d, maxOf(whole, d.size), head)
        }
        fun everyone(a: Long) = a shr 40 and 1L == 1L
        fun say(a: Long) = (5 downTo 0).joinToString(":") { "%02x".format(a shr (8 * it) and 255) }
        fun address(s: String) = s.split(':').fold(0L) { a, x -> (a shl 8) or x.toLong(16) }
        /** What comes before the kind of packet in most frames. */
        fun snap(d: ByteArray, at: Int) = at + 8 <= d.size && d[at].toInt() == -86 && d[at + 1].toInt() == -86 && d[at + 2].toInt() == 3
    }
}

/** What a network or a device says about how it protects things, from the list in its frames. Numbers as in the Wi-Fi standard. */
class Suites(val group: Int, val pair: List<Int>, val akm: List<Int>) {
    companion object {
        /** Starts after the version. Null when it makes no sense. */
        fun of(b: ByteArray, from: Int, to: Int): Suites? = runCatching {
            var i = from
            fun n() = (b[i].toInt() and 255 or (b[i + 1].toInt() and 255 shl 8)).also { i += 2 }
            fun one() = (b[i + 3].toInt() and 255).also { i += 4; require(i <= to) }
            val group = one(); val pair = List(n().coerceAtMost(16)) { one() }; val akm = List(n().coerceAtMost(16)) { one() }
            Suites(group, pair, akm)
        }.getOrNull()
        val SAE = setOf(8, 9, 24, 25); val PSK = setOf(2, 4, 6, 19, 20); val OWE = 18

        /** Finds it among the elements of a frame. WPA's older one only when there is no newer one. */
        fun find(b: ByteArray, from: Int): Suites? {
            var at = from; var old: Suites? = null
            while (at + 2 <= b.size) {
                val n = b[at + 1].toInt() and 255; val to = at + 2 + n
                if (to > b.size) break
                if (b[at].toInt() == 48 && n >= 8) of(b, at + 4, to)?.let { return it }
                if (b[at].toInt() == -35 && n >= 12 && b[at + 2].toInt() == 0 && b[at + 3].toInt() == 0x50 && b[at + 4].toInt() == -14 && b[at + 5].toInt() == 1) old = of(b, at + 8, to)
                at = to
            }
            return old
        }
    }
}

/** One EAPOL key message: how a device and a network agree on keys. [all] is the whole message, for its check value. */
class KeyMessage private constructor(val all: ByteArray, val cut: Boolean) {
    private fun u(i: Int) = all[i].toInt() and 255
    val info = u(5) shl 8 or u(6)
    val version get() = info and 7
    /** WPA, before WPA2. */
    val old = u(4) == 254
    val size = u(7) shl 8 or u(8)
    val replay = (9..16).fold(0L) { a, i -> (a shl 8) or u(i).toLong() }
    val nonce: ByteArray = all.copyOfRange(17, 49)
    val iv: ByteArray get() = all.copyOfRange(49, 65)
    val mic: ByteArray get() = all.copyOfRange(81, 97)
    val data: ByteArray = (u(97) shl 8 or u(98)).let { n -> if (99 + n > all.size) ByteArray(0) else all.copyOfRange(99, 99 + n) }
    val sealed get() = info and 0x1000 != 0
    private val long = u(97) or u(98) != 0
    /** 1 to 4 of the handshake. 5 and 6 renew the key for broadcasts. */
    val n = if (info and 8 == 0) { if (info and 0x80 != 0) 5 else 6 } else if (info and 0x80 != 0) { if (info and 0x100 == 0) 1 else 3 } else if (long) 2 else 4
    /** What the device asked for. Only message 2 says it. */
    val suites by lazy { if (n == 2) Suites.find(data, 0) else null }

    companion object {
        /** From the kind of packet on. Null if it isn't a key message, or if too little of it arrived. */
        fun of(b: ByteArray, at: Int, whole: Int = b.size): KeyMessage? {
            if (at + 99 > b.size || b[at + 1].toInt() != 3 || b[at + 4].toInt() and 255 !in setOf(2, 254)) return null
            val n = 4 + ((b[at + 2].toInt() and 255) shl 8 or (b[at + 3].toInt() and 255))
            if (n < 99 || at + n > whole) return null
            return KeyMessage(b.copyOfRange(at, minOf(at + n, b.size)), at + n > b.size)
        }
    }
}

/** The handshake of one device. Says when two messages belong together and give everything a password needs to open its traffic. */
class Shake {
    /** The number each side made up, and message 2, whose check value shows if a password is right. */
    class Pair(val theirs: ByteArray, val two: KeyMessage)
    private var ones = emptyList<KeyMessage>()
    private var twos = emptyList<KeyMessage>()
    private var last: Pair? = null

    fun add(m: KeyMessage): Pair? {
        if (m.cut) return null
        val p = when (m.n) {
            1 -> { ones = (ones + m).takeLast(8); null }
            2 -> { twos = (twos + m).takeLast(8); ones.lastOrNull { it.replay == m.replay }?.let { Pair(it.nonce, m) } }
            // Message 1 was missed. Message 3 repeats its number, and counts one further than message 2.
            3 -> twos.lastOrNull { it.replay == m.replay - 1 }?.let { two -> if (ones.any { it.replay == two.replay && !it.nonce.contentEquals(m.nonce) }) null else Pair(m.nonce, two) }
            else -> null
        } ?: return null
        last?.let { if (it.theirs.contentEquals(p.theirs) && it.two.nonce.contentEquals(p.two.nonce)) return null }
        return p.also { last = it }
    }
}

/** The handshakes of one network as they come in, for the screen. The lists have an end. */
class Shakes {
    private class Row { val shake = Shake(); val got = sortedSetOf<Int>(); var nonce: ByteArray? = null; var ready = 0; var at = 0L; var cut = false; var akm: Int? = null }
    private val rows = LinkedHashMap<Long, Row>()
    private val news = ArrayDeque<Map<String, Any?>>()
    private var short = 0
    private var last: KeyMessage? = null

    fun clear() { rows.clear(); news.clear(); short = 0; last = null }

    /** [at] in milliseconds since 1970. */
    fun heard(d: ByteArray, whole: Int, at: Long) {
        val f = WifiFrame.of(d, whole) ?: return
        if (f.closed || !WifiFrame.snap(d, f.head) || d[f.head + 6].toInt() != -120 || d[f.head + 7].toInt() != -114) return
        val key = if (f.up) f.two else f.one
        val m = KeyMessage.of(d, f.head + 8, whole) ?: run { if (f.cut) short++; return }
        // The same one again, because nobody confirmed it.
        if (last?.all.contentEquals(m.all)) return
        last = m
        val r = rows[key] ?: if (rows.size >= 60) return else Row().also { rows[key] = it }
        if (m.n == 1 && !m.nonce.contentEquals(r.nonce)) { r.got.clear(); r.nonce = m.nonce; r.cut = false }
        r.got += m.n; r.at = at; r.cut = r.cut || m.cut
        m.suites?.akm?.firstOrNull()?.let { r.akm = it }
        if (r.shake.add(m) != null) r.ready++
        news += mapOf("n" to m.n, "address" to WifiFrame.say(key), "at" to at, "cut" to m.cut, "up" to f.up); while (news.size > 24) news.removeFirst()
    }

    fun state(): Map<String, Any?> = mapOf(
        "devices" to rows.entries.sortedByDescending { it.value.at }.map { (k, r) -> mapOf("address" to WifiFrame.say(k), "got" to r.got.toList(), "ready" to (r.ready > 0), "cut" to r.cut, "how" to how(r.akm)) },
        "news" to news.reversed(), "short" to short,
    )

    companion object {
        /** Why a device's own way of joining keeps its traffic closed even with the password. Null when it doesn't. */
        fun how(akm: Int?) = when (akm) { null, 2, 6 -> null; 4 -> "fast"; 19, 20 -> "cipher"; in Suites.SAE -> "wpa3"; Suites.OWE -> "owe"; else -> "enterprise" }
    }
}
