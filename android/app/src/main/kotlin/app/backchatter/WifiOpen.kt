package app.backchatter

import app.backchatter.engine.Names
import app.backchatter.engine.Packet
import app.backchatter.engine.Pcap
import app.backchatter.engine.TCP
import java.io.File
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.zip.CRC32
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

/** The arithmetic behind WEP, WPA and WPA2, as the Wi-Fi standard describes it. */
internal object WifiMath {
    private fun mac(kind: String, key: ByteArray) = Mac.getInstance(kind).apply { init(SecretKeySpec(key, kind)) }
    /** AES in a chain that starts at zero. Every doFinal starts a new chain, so a single block comes out as plain AES. */
    fun chain(key: ByteArray, mode: Int = Cipher.ENCRYPT_MODE): Cipher = Cipher.getInstance("AES/CBC/NoPadding").apply { init(mode, SecretKeySpec(key, "AES"), IvParameterSpec(ByteArray(16))) }

    /** The network's own secret, from its password and name (PBKDF2). 64 hex digits already are that secret. */
    fun secret(password: String, ssid: ByteArray): ByteArray {
        if (password.length == 64) return Finds.bytes(password)
        val m = mac("HmacSHA1", password.toByteArray())
        return (1..2).fold(ByteArray(0)) { out, n ->
            var u = m.doFinal(ssid + byteArrayOf(0, 0, 0, n.toByte())); val t = u.copyOf()
            repeat(4095) { u = m.doFinal(u); for (i in t.indices) t[i] = (t[i].toInt() xor u[i].toInt()).toByte() }
            out + t
        }.copyOf(32)
    }

    /** The keys of one connection: 16 bytes for check values, 16 to open what the network sends along, the rest for traffic. */
    fun keys(secret: ByteArray, net: Long, device: Long, theirs: ByteArray, ours: ByteArray, sha256: Boolean, size: Int): ByteArray {
        fun b(a: Long) = ByteArray(6) { (a shr (40 - 8 * it)).toByte() }
        val less = (0 until 32).firstOrNull { theirs[it] != ours[it] }?.let { theirs[it].toInt() and 255 < (ours[it].toInt() and 255) } ?: true
        val seed = b(minOf(net, device)) + b(maxOf(net, device)) + (if (less) theirs + ours else ours + theirs)
        val name = "Pairwise key expansion".toByteArray(); var out = ByteArray(0); var i = 0
        val m = mac(if (sha256) "HmacSHA256" else "HmacSHA1", secret)
        fun le(n: Int) = byteArrayOf(n.toByte(), (n shr 8).toByte())
        while (out.size < size) { out += if (sha256) m.doFinal(le(i + 1) + name + seed + le(size * 8)) else m.doFinal(name + 0 + seed + i.toByte()); i++ }
        return out.copyOf(size)
    }

    /** The check value a key message must have. Null for version 1 (WPA with TKIP), which is checked by what its keys open instead. */
    fun check(m: KeyMessage, key: ByteArray): ByteArray? {
        val b = m.all.copyOf().also { it.fill(0, 81, 97) }
        return when (m.version) { 2 -> mac("HmacSHA1", key).doFinal(b).copyOf(16); 3 -> cmac(key, b); else -> null }
    }

    fun cmac(key: ByteArray, b: ByteArray): ByteArray {
        val c = chain(key)
        fun twice(x: ByteArray) = ByteArray(16) { i -> ((x[i].toInt() shl 1) xor (if (i < 15) x[i + 1].toInt() and 255 shr 7 else if (x[0] < 0) 0x87 else 0)).toByte() }
        val one = twice(c.doFinal(ByteArray(16))); val n = maxOf(1, (b.size + 15) / 16); val whole = b.isNotEmpty() && b.size % 16 == 0
        val p = b.copyOf(n * 16); if (!whole) p[b.size] = -128
        val k = if (whole) one else twice(one)
        for (i in 0..15) { val at = p.size - 16 + i; p[at] = (p[at].toInt() xor k[i].toInt()).toByte() }
        return c.doFinal(p).copyOfRange(p.size - 16, p.size)
    }

    /** Opens a wrapped key (AES key wrap). Null when it doesn't fit. */
    fun unwrap(key: ByteArray, b: ByteArray): ByteArray? {
        if (b.size < 24 || b.size % 8 != 0) return null
        val c = chain(key, Cipher.DECRYPT_MODE); val n = b.size / 8 - 1; val a = b.copyOf(8); val r = b.copyOfRange(8, b.size)
        for (j in 5 downTo 0) for (i in n downTo 1) {
            var t = n * j + i; var at = 7
            while (t > 0) { a[at] = (a[at].toInt() xor t).toByte(); t = t shr 8; at-- }
            val o = c.doFinal(a + r.copyOfRange(i * 8 - 8, i * 8)); o.copyInto(a, 0, 0, 8); o.copyInto(r, i * 8 - 8, 8, 16)
        }
        return r.takeIf { a.all { it == 0xA6.toByte() } }
    }

    fun rc4(key: ByteArray, b: ByteArray, from: Int = 0, to: Int = b.size, skip: Int = 0): ByteArray {
        val s = IntArray(256) { it }; var j = 0
        for (i in 0..255) { j = (j + s[i] + (key[i % key.size].toInt() and 255)) and 255; val t = s[i]; s[i] = s[j]; s[j] = t }
        var x = 0; var y = 0
        fun next(): Int { x = (x + 1) and 255; y = (y + s[x]) and 255; val t = s[x]; s[x] = s[y]; s[y] = t; return s[(s[x] + s[y]) and 255] }
        repeat(skip) { next() }
        return ByteArray(to - from) { (b[from + it].toInt() xor next()).toByte() }
    }

    /** What WEP and TKIP end with: a checksum inside. Null when it is wrong, so the key is too. */
    fun summed(b: ByteArray): ByteArray? {
        val n = b.size - 4; if (n < 1) return null
        val sum = CRC32().apply { update(b, 0, n) }.value
        return if ((0..3).all { b[n + it] == (sum shr (8 * it)).toByte() }) b.copyOf(n) else null
    }

    /** TKIP's table: twice and three times each value of the AES one, which is worked out here. */
    private val box = IntArray(256).also { t ->
        var p = 1; var q = 1
        fun put(i: Int, s: Int) { val two = (s shl 1) xor (if (s > 127) 0x11b else 0); t[i] = (two shl 8) or (two xor s) }
        do {
            p = (p xor (p shl 1) xor (if (p > 127) 0x11b else 0)) and 255
            q = q xor (q shl 1); q = q xor (q shl 2); q = (q xor (q shl 4)) and 255; if (q > 127) q = q xor 9
            fun turn(n: Int) = ((q shl n) or (q shr (8 - n))) and 255
            put(p, q xor turn(1) xor turn(2) xor turn(3) xor turn(4) xor 0x63)
        } while (p != 1)
        put(0, 0x63)
    }
    private fun sub(v: Int) = box[v and 255].let { x -> val y = box[v shr 8 and 255]; x xor ((y shl 8 or (y shr 8)) and 0xffff) }

    /** The RC4 key of one TKIP frame, from the connection's key, who sends it, and its number. */
    fun mix(key: ByteArray, sender: Long, high: Long, low: Int): ByteArray {
        fun k(i: Int) = (key[i].toInt() and 255) or ((key[i + 1].toInt() and 255) shl 8)
        fun a(i: Int) = (sender shr (40 - 8 * i) and 255).toInt()
        val t = intArrayOf((high and 0xffff).toInt(), (high shr 16 and 0xffff).toInt(), a(0) or (a(1) shl 8), a(2) or (a(3) shl 8), a(4) or (a(5) shl 8))
        for (i in 0..7) { val j = 2 * (i and 1); for (n in 0..4) t[n] = (t[n] + sub(t[(n + 4) % 5] xor k(if (n == 4) j else 4 * n + j)) + (if (n == 4) i else 0)) and 0xffff }
        val p = t + ((t[4] + low) and 0xffff)
        for (n in 0..5) p[n] = (p[n] + sub(p[(n + 5) % 6] xor k(2 * n))) and 0xffff
        fun turn(v: Int) = (v shr 1) or ((v and 1) shl 15)
        for (n in 0..5) p[n] = (p[n] + turn(p[(n + 5) % 6] xor (if (n < 2) k(12 + 2 * n) else 0))) and 0xffff
        val h = low shr 8
        return byteArrayOf(h.toByte(), ((h or 0x20) and 0x7f).toByte(), low.toByte(), ((p[5] xor k(0)) shr 1).toByte()) + ByteArray(12) { (p[it / 2] shr (8 * (it % 2))).toByte() }
    }
}

/** A key that opens traffic. WPA2 uses CCMP, WPA mostly TKIP. */
internal class WifiKey(val key: ByteArray, val tkip: Boolean) {
    private val chain by lazy { WifiMath.chain(key) }
    private val count by lazy { Cipher.getInstance("AES/CTR/NoPadding") }

    /** What is inside, or null when this isn't the key. */
    fun open(f: WifiFrame): ByteArray? = if (tkip) tkip(f) else ccmp(f)

    private fun tkip(f: WifiFrame): ByteArray? {
        val h = f.head; if (f.d.size < h + 8 + 5) return null
        val high = (0..3).fold(0L) { a, i -> a or (f.u(h + 4 + i).toLong() shl (8 * i)) }
        return WifiMath.summed(WifiMath.rc4(WifiMath.mix(key, f.two, high, f.u(h) shl 8 or f.u(h + 2)), f.d, h + 8))
    }

    private fun ccmp(f: WifiFrame): ByteArray? {
        val d = f.d; val h = f.head; val n = d.size - h - 16; if (n < 1) return null
        val once = byteArrayOf(f.tid.toByte()) + d.copyOfRange(10, 16) + byteArrayOf(d[h + 7], d[h + 6], d[h + 5], d[h + 4], d[h + 1], d[h])
        val qos = f.u(0) and 0x80 != 0
        // The parts of the header that stay the same when a frame is sent again.
        var head = byteArrayOf((f.u(0) and 0x8f).toByte(), ((f.u(1) and if (qos) 0x47 else 0xc7) or 0x40).toByte()) + d.copyOfRange(4, 22) + byteArrayOf((f.u(22) and 15).toByte(), 0)
        if (f.up && f.down) head += d.copyOfRange(24, 30)
        if (qos) head += byteArrayOf(f.tid.toByte(), 0)
        val blocks = (n + 15) / 16
        // Counting starts at the block that closes the check value, so 16 zero bytes in front bring that one out.
        val start = ByteArray(16); start[0] = 1; once.copyInto(start, 1)
        count.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), IvParameterSpec(start))
        val all = count.doFinal(ByteArray(16) + d.copyOfRange(h + 8, h + 8 + n)); val out = all.copyOfRange(16, 16 + n)
        val front = (2 + head.size + 15) / 16 * 16
        val b = ByteArray(16 + front + blocks * 16)
        b[0] = 0x59; once.copyInto(b, 1); b[14] = (n shr 8).toByte(); b[15] = n.toByte()
        b[17] = head.size.toByte(); head.copyInto(b, 18); out.copyInto(b, 16 + front)
        val sum = chain.doFinal(b); val at = sum.size - 16
        return out.takeIf { (0..7).all { (sum[at + it].toInt() xor all[it].toInt()).toByte() == d[h + 8 + n + it] } }
    }
}

/** What opened traffic is about: names that were looked up, servers, plain web requests. The list has an end. */
internal class Heads {
    private class Row(val kind: String, val text: String, var more: String?, val who: String?, val closed: Boolean, val at: Long) { var n = 0 }
    private val rows = LinkedHashMap<String, Row>()
    var over = false; private set

    private fun put(kind: String, text: String, who: String?, closed: Boolean, at: Long, more: String? = null) {
        val key = "$kind $text $who"
        val r = rows[key] ?: if (rows.size >= MOST) { over = true; return } else Row(kind, text, more, who, closed, at).also { rows[key] = it }
        r.n++; if (more != null) r.more = more
    }

    /** [p] is a bare IP packet. [up] when the device sent it, null when nobody knows. */
    fun saw(p: ByteArray, up: Boolean?, who: String?, closed: Boolean, at: Long) {
        val k = runCatching { Packet.parse(p, p.size) }.getOrNull() ?: return
        val to = up ?: (k.srcPort > k.dstPort)
        val body = k.data.copyOfRange(k.payload, k.length); val port = if (to) k.dstPort else k.srcPort
        if (k.protocol == TCP) {
            ((Names.tls(body, body.size) as? Names.Hello.Found)?.host)?.let { put("tls", it, who, closed, at) }
            line(body)?.let { put("http", it, who, closed, at) }
        } else if (k.srcPort in DNS || k.dstPort in DNS) asked(body)?.let { q -> put("dns", q, who, closed, at, Names.dns(body, 0, body.size).map { it.first.hostAddress }.distinct().take(3).joinToString(", ").ifEmpty { null }); return }
        val s = if (to) k.dst else k.src; if (s.isMulticastAddress || s.isAnyLocalAddress || s.address.all { it.toInt() == -1 }) return
        val a = s.hostAddress ?: return
        put("server", "${if (':' in a) "[${a.replaceFirst(ZEROS, "::")}]" else a}:$port", who, closed, at, if (k.protocol == TCP) "TCP" else "UDP")
    }

    private fun line(b: ByteArray): String? {
        val s = String(b, 0, minOf(b.size, 4096), Charsets.ISO_8859_1).substringBefore("\r\n")
        if (s.startsWith("HTTP/1.")) return plain(s)
        val (how, path) = WEB.find(s)?.destructured ?: return null
        return plain("$how ${Names.http(b, b.size).orEmpty()}$path")
    }
    private fun plain(s: String) = s.take(300).filter { it in ' '..'~' }

    /** The name a DNS message is about. */
    private fun asked(b: ByteArray): String? = runCatching {
        if (b[4].toInt() != 0 || b[5].toInt() < 1) return null
        val out = ArrayList<String>(); var i = 12
        while (true) { val n = b[i].toInt() and 255; if (n == 0) break; if (n > 63 || out.size > 40) return null; out += String(b, i + 1, n, Charsets.ISO_8859_1); i += n + 1 }
        plain(out.joinToString(".")).takeIf { it.isNotEmpty() }
    }.getOrNull()

    fun rows() = rows.values.map { mapOf("kind" to it.kind, "text" to it.text, "more" to it.more, "who" to it.who, "closed" to it.closed, "at" to it.at / 1000, "n" to it.n) }

    private companion object { const val MOST = 400; val DNS = setOf(53, 5353); val ZEROS = Regex("(^|:)0(:0)+(:|$)"); val WEB = Regex("^(GET|POST|PUT|HEAD|DELETE|OPTIONS|PATCH|CONNECT) (\\S+) HTTP/1\\.") }
}

/** Opens a saved capture of one network with the password its owner typed. Nothing typed here is kept. */
object WifiOpen {
    /** Hands every packet of a file made by [Pcap] to [each], with its time in microseconds. Returns what kind of packets they are. */
    internal fun read(f: File, each: (d: ByteArray, whole: Int, at: Long) -> Unit): Int = f.inputStream().buffered(65536).use { s ->
        fun le(n: Int) = some(s, n)?.let { ByteBuffer.wrap(it).order(ByteOrder.LITTLE_ENDIAN) }
        val head = le(24)?.takeIf { it.getInt(0) == 0xa1b2c3d4.toInt() } ?: throw Cant("This file can’t be read. It may be damaged")
        while (true) {
            val h = le(16) ?: break; val n = h.getInt(8)
            if (n !in 0..Pcap.SNAP) break
            each(some(s, n) ?: break, h.getInt(12), (h.getInt(0).toLong() and 0xffffffffL) * 1_000_000 + h.getInt(4))
        }
        head.getInt(20)
    }
    private fun some(s: InputStream, n: Int): ByteArray? { val b = ByteArray(n); var at = 0; while (at < n) { val got = s.read(b, at, n - at); if (got < 0) return null; at += got }; return b }

    /** What the file is, before anyone types anything. [net] is the address of the network its owner confirmed. */
    fun look(f: File, net: String?): Map<String, Any?> {
        var n = 0; var cut = 0; val inside = Heads()
        // The link type stands in the head, so this can go by what each packet looks like only afterwards.
        val link = f.inputStream().use { s -> some(s, 24)?.let { ByteBuffer.wrap(it).order(ByteOrder.LITTLE_ENDIAN).getInt(20) } }
        val about = if (link == Pcap.WIFI && net != null) About(WifiFrame.address(net)) else null
        read(f) { d, whole, at ->
            n++; if (whole > d.size) cut++
            about?.saw(d, whole, at / 1000)
            if (link == Pcap.ETHERNET && ip(d)) inside.saw(d.copyOfRange(14, d.size), null, null, true, at)
        }
        return mapOf("link" to when (link) { Pcap.WIFI -> "wifi"; Pcap.ETHERNET -> "opened"; else -> "other" }, "frames" to n, "cut" to cut, "confirmed" to (net != null), "net" to net, "inside" to inside.rows(), "over" to inside.over) + about?.state().orEmpty()
    }
    private fun ip(d: ByteArray) = d.size > 14 && (d[12].toInt() == 8 && d[13].toInt() == 0 || d[12].toInt() == -122 && d[13].toInt() == -35)

    /** What the network says about itself in a capture. */
    internal class About(private val net: Long) {
        var ssid: ByteArray? = null
        private var suites: Suites? = null
        private var known = false; private var private = false; private var short = false
        private val shakes = Shakes()
        var data = 0; var closed = 0

        fun saw(d: ByteArray, whole: Int, at: Long) {
            if (d.size < 24) return
            WifiFrame.of(d, whole)?.let { f ->
                if (!f.has(net)) return
                data++; if (f.closed) { closed++; if (d.size > f.head + 3 && f.u(f.head + 3) and 0x20 == 0) short = true }
                shakes.heard(d, whole, at); return
            }
            if (d[0].toInt() and 12 != 0) return
            fun a(i: Int) = (i until i + 6).fold(0L) { x, j -> (x shl 8) or (d[j].toLong() and 255) }
            val sub = d[0].toInt() and 255 shr 4
            // Beacons and answers come from the network. Joining devices repeat its name.
            val from = when { (sub == 8 || sub == 5) && a(10) == net -> 36; sub == 0 && a(4) == net -> 28; sub == 2 && a(4) == net -> 34; else -> return }
            if (from > d.size) return
            var i = from
            while (ssid == null && i + 2 <= d.size) { val n = d[i + 1].toInt() and 255; if (i + 2 + n > d.size) break; if (d[i].toInt() == 0 && n in 1..32 && (i + 2 until i + 2 + n).any { d[it].toInt() != 0 }) ssid = d.copyOfRange(i + 2, i + 2 + n); i += 2 + n }
            if (from == 36) { known = true; private = d[34].toInt() and 16 != 0; Suites.find(d, 36)?.let { suites = it } }
        }

        /** open, wep, psk, mixed (WPA2 and WPA3), wpa3, owe, enterprise */
        val kind: String get() {
            val a = suites?.akm?.toSet()
            return when {
                a != null -> if (a.any { it in Suites.PSK }) { if (a.any { it in Suites.SAE }) "mixed" else "psk" } else if (a.any { it in Suites.SAE }) "wpa3" else if (Suites.OWE in a) "owe" else "enterprise"
                short || known && private -> "wep"
                known && closed == 0 -> "open"
                closed == 0 && data > 0 -> "open"
                else -> "psk"
            }
        }
        fun state() = mapOf("ssid" to ssid?.let { Claims.clean(String(it)) }, "kind" to kind, "data" to data, "closed" to closed, "shakes" to shakes.state())
    }

    /** One device of the network, or everyone for broadcasts. */
    private class Peer { val shake = Shake(); var keys = emptyList<Keys>(); var sealed = 0; var opened = 0; var early = 0; var cut = 0; var bad = 0; var wrong = 0; var sets = 0; var how: String? = null; var got = sortedSetOf<Int>()
        val fits get() = keys.any { it.fits }
        /** Its handshake was made with another password. */
        val missed get() = !fits && (wrong > 0 || keys.isNotEmpty() && bad > 0)
    }
    private class Keys(val check: ByteArray, val wrap: ByteArray, val traffic: WifiKey, val theirs: ByteArray, /** False until something proves the password. */ var fits: Boolean)
    private class Parts(val line: Long, val number: Int, var next: Int, var b: ByteArray)

    private class Run(val net: Long, val secret: ByteArray?, val wep: ByteArray?, val all: HashMap<Int, List<WifiKey>>, val dry: Boolean, val inside: Heads, val out: Pcap?) {
        val peers = LinkedHashMap<Long, Peer>()
        private val last = HashMap<Long, Int>()
        private val parts = HashMap<Long, Parts>()
        var opened = 0; var sealed = 0; var plain = 0; var cut = 0; var twice = 0; var short = 0
        fun peer(a: Long) = peers.getOrPut(a) { Peer() }

        fun frame(d: ByteArray, whole: Int, at: Long) {
            val f = WifiFrame.of(d, whole)?.takeIf { it.has(net) } ?: return
            // Only key messages matter the first time, and they are small.
            if (dry && d.size > 800) return
            if (f.again && last[f.line] == f.number) { twice++; return }
            if (last.size > 4000) last.clear()
            last[f.line] = f.number
            val who = f.peer(net); val p = peer(if (WifiFrame.everyone(who)) ALL else who)
            if (!f.closed) { plain++; pack(f, d.copyOfRange(f.head, d.size), who, at, false); return }
            sealed++; p.sealed++
            if (f.cut) { cut++; p.cut++; return }
            if (d.size < f.head + 8) { p.bad++; return }
            val b = if (f.u(f.head + 3) and 0x20 == 0) {
                if (wep == null) { p.bad++; return }
                WifiMath.summed(WifiMath.rc4(d.copyOfRange(f.head, f.head + 3) + wep, d, f.head + 4))
            } else {
                val mine = if (WifiFrame.everyone(who)) emptyList() else p.keys
                val l = if (WifiFrame.everyone(who)) all[f.u(f.head + 3) shr 6].orEmpty() else mine.map { it.traffic }
                if (l.isEmpty()) { p.early++; return }
                l.firstNotNullOfOrNull { k -> k.open(f)?.let { x -> mine.firstOrNull { it.traffic === k }?.fits = true; whole(f, x, k.tkip) } }
            }
            if (b == null) { p.bad++; return }
            opened++; p.opened++
            val x = if (wep != null) whole(f, b, false) else b
            if (x !== WAIT) pack(f, x, who, at, true)
        }

        /** Puts the pieces of a split packet together. TKIP adds 8 bytes after the last one. */
        private fun whole(f: WifiFrame, b: ByteArray, tkip: Boolean): ByteArray {
            val part = f.number and 15; var x = b
            if (part > 0 || f.more) {
                val p = parts[f.line]
                if (part == 0) { if (parts.size > 200) parts.clear(); parts[f.line] = Parts(f.line, f.number shr 4, 1, b) }
                else if (p != null && p.number == f.number shr 4 && p.next == part && p.b.size < 65536) { p.b += b; p.next++ } else { parts.remove(f.line); return WAIT }
                if (f.more) return WAIT
                x = parts.remove(f.line)!!.b
            }
            return if (tkip) x.copyOf(maxOf(0, x.size - 8)) else x
        }

        private fun pack(f: WifiFrame, b: ByteArray, who: Long, at: Long, closed: Boolean) {
            val to = if (f.up) f.three else f.one; val from = if (f.down) (if (f.up) f.four else f.three) else f.two
            if (!f.bunch) return packet(b, 0, b.size, if (closed) b.size else b.size + f.whole - f.d.size, to, from, f.up, who, at, closed)
            var i = 0
            fun a(at: Int) = (at until at + 6).fold(0L) { x, j -> (x shl 8) or (b[j].toLong() and 255) }
            while (i + 14 <= b.size) { val n = (b[i + 12].toInt() and 255 shl 8) or (b[i + 13].toInt() and 255); if (n == 0) break; packet(b, i + 14, minOf(b.size, i + 14 + n), n, a(i), a(i + 6), f.up, who, at, closed); i = (i + 14 + n + 3) / 4 * 4 }
        }

        private fun packet(b: ByteArray, from: Int, to: Int, whole: Int, dst: Long, src: Long, up: Boolean, who: Long, at: Long, closed: Boolean) {
            val snap = WifiFrame.snap(b, from) && to - from >= 8; val n = to - from
            if (n < 1) return
            val kind = if (snap) (b[from + 6].toInt() and 255 shl 8) or (b[from + 7].toInt() and 255) else 0
            if (kind == 0x888e) KeyMessage.of(b.copyOf(to), from + 8, from + whole)?.let { key(if (up) src else dst, it) } ?: run { if (n < whole) short++ }
            if (dry) return
            val rest = b.copyOfRange(if (snap) from + 8 else from, to)
            if (kind == 0x800 || kind == 0x86dd) inside.saw(rest, up, WifiFrame.say(who).takeUnless { WifiFrame.everyone(who) }, closed, at)
            val o = out ?: return
            val front = ByteArray(14); for (i in 0..5) { front[i] = (dst shr (40 - 8 * i)).toByte(); front[6 + i] = (src shr (40 - 8 * i)).toByte() }
            val t = if (snap) kind else whole; front[12] = (t shr 8).toByte(); front[13] = t.toByte()
            val e = front + rest; o.packet(e, e.size, at, e.size + whole - n)
        }

        private fun key(device: Long, m: KeyMessage) {
            if (WifiFrame.everyone(device)) return
            val p = peer(device); if (m.n == 1) p.got.clear(); p.got += m.n
            p.shake.add(m)?.let { s -> made(p, device, s) }
            val k = p.keys.firstOrNull { (m.n != 3 || it.theirs.contentEquals(m.nonce)) && m.n in setOf(3, 5) && (m.version == 1 && (m.n == 3 || it.fits) || WifiMath.check(m, it.check)?.contentEquals(m.mic) == true) } ?: return
            if (m.data.isEmpty() || !m.sealed && !m.old) return
            val d = (if (m.version == 1) WifiMath.rc4(m.iv + k.wrap, m.data, skip = 256) else WifiMath.unwrap(k.wrap, m.data)) ?: return
            if (m.old) return keep(m.info shr 4 and 3, d.copyOf(minOf(d.size, m.size)))
            var i = 0
            while (i + 6 <= d.size) {
                val n = d[i + 1].toInt() and 255; if (n == 0 || i + 2 + n > d.size) break
                if (n > 6 && d[i].toInt() == -35 && d[i + 2].toInt() == 0 && d[i + 3].toInt() == 15 && d[i + 4].toInt() == -84 && d[i + 5].toInt() == 1) { k.fits = true; keep(d[i + 6].toInt() and 3, d.copyOfRange(i + 8, i + 2 + n)) }
                i += 2 + n
            }
        }

        private fun keep(id: Int, key: ByteArray) {
            val was = all[id].orEmpty()
            if (key.size !in setOf(16, 32) || was.any { it.key.contentEquals(key.copyOf(16)) }) return
            all[id] = (listOf(WifiKey(key.copyOf(16), key.size == 32)) + was).take(8)
        }

        private fun made(p: Peer, device: Long, s: Shake.Pair) {
            val su = s.two.suites; val v = s.two.version
            p.how = Shakes.how(su?.akm?.firstOrNull()) ?: if (v !in 1..3) "wpa3" else null
            if (p.how != null || secret == null) return
            val cipher = su?.pair?.firstOrNull() ?: if (v == 1) 2 else 4
            if (cipher != 2 && cipher != 4) { p.how = "cipher"; return }
            p.sets++
            val k = WifiMath.keys(secret, net, device, s.theirs, s.two.nonce, v == 3, if (cipher == 2) 64 else 48)
            val sure = WifiMath.check(s.two, k.copyOf(16))
            if (sure != null && !sure.contentEquals(s.two.mic)) { p.wrong++; return }
            p.keys = (listOf(Keys(k.copyOf(16), k.copyOfRange(16, 32), WifiKey(k.copyOfRange(32, 48), cipher == 2), s.theirs, sure != null)) + p.keys).take(4)
        }
    }

    /** Opens what it can. [typed] is the password or the WEP key, [name] the network's name if it hides it. */
    fun open(f: File, net: String?, typed: String, name: String? = null, keep: Boolean = false): Map<String, Any?> {
        if (net == null) throw Cant("The app doesn’t know which network you confirmed for this capture")
        val about = About(WifiFrame.address(net))
        if (read(f) { d, whole, at -> about.saw(d, whole, at) } != Pcap.WIFI) throw Cant("This isn’t a capture of Wi-Fi")
        val kind = about.kind; var secret: ByteArray? = null; var wep: ByteArray? = null
        when (kind) {
            "wep" -> wep = when (typed.length) { 5, 13 -> typed.toByteArray(Charsets.ISO_8859_1); 10, 26 -> typed.takeIf(HEX::matches)?.let(Finds::bytes); else -> null } ?: throw Cant("A WEP key has 5 or 13 characters, or 10 or 26 digits from 0 to 9 and a to f")
            "psk", "mixed" -> {
                if (typed.length !in 8..63 && !(typed.length == 64 && HEX.matches(typed))) throw Cant("A Wi-Fi password has 8 to 63 characters")
                secret = WifiMath.secret(typed, about.ssid ?: name?.toByteArray()?.takeIf { it.size in 1..32 } ?: throw Cant("The network hides its name, and the password only works together with it. Type the name too"))
            }
            "wpa3" -> throw Cant("WPA3 makes a new secret for every connection, so the password can’t open it")
            "owe" -> throw Cant("This network makes a new secret for every connection and has no password")
            "enterprise" -> throw Cant("Everyone signs in with an account here, so there is no shared password that opens it")
        }
        val n = WifiFrame.address(net); val all = HashMap<Int, List<WifiKey>>()
        // Broadcast keys can come after the first broadcasts, so they are collected first.
        if (secret != null) Run(n, secret, null, all, true, Heads(), null).let { r -> read(f, r::frame) }
        val inside = Heads(); val to = File(f.parentFile, f.name.removeSuffix(".pcap") + " decrypted.pcap")
        val out = if (keep) Pcap(Pcap.ETHERNET).apply { open(to) } else null
        val r = Run(n, secret, wep, all, false, inside, out)
        try { read(f, r::frame) } catch (e: Exception) { out?.close(); if (keep) to.delete(); throw if (e is java.io.IOException) Cant("The phone couldn’t write the file. Its storage may be full") else e }
        val count = out?.count ?: 0; out?.close(); if (keep && count == 0L) to.delete()
        val fits = r.peers.values.any { it.fits } || wep != null && r.opened > 0; val wrong = !fits && (r.peers.values.any { it.missed } || wep != null && r.sealed > r.cut)
        return mapOf(
            "kind" to kind, "fits" to fits, "wrong" to wrong, "opened" to r.opened, "sealed" to r.sealed, "plain" to r.plain, "cut" to r.cut, "twice" to r.twice, "inside" to inside.rows(), "over" to inside.over,
            "file" to to.name.takeIf { count > 0 }, "full" to (out?.full == true),
            "devices" to r.peers.entries.filter { it.value.sealed > 0 || it.value.got.isNotEmpty() }.sortedByDescending { it.value.sealed }.take(60).map { (a, p) ->
                mapOf("address" to if (a == ALL) null else WifiFrame.say(a), "sealed" to p.sealed, "opened" to p.opened, "cut" to p.cut, "early" to p.early, "bad" to p.bad, "why" to why(a == ALL, p, fits, wep != null))
            },
        )
    }

    /** Why some of a device's frames stayed closed. The worst reason wins, and null means none did. */
    private fun why(all: Boolean, p: Peer, fits: Boolean, wep: Boolean): String? = when {
        p.keys.isNotEmpty() && !p.fits && p.bad == 0 && p.wrong == 0 && p.cut == 0 -> "unsure"
        p.opened + p.cut >= p.sealed && (p.opened > 0 || p.sealed > 0 || p.keys.isNotEmpty()) -> if (p.cut > 0) "cut" else null
        wep -> if (fits) "other" else "wrong"
        all -> if (p.opened > 0) "early" else "group"
        p.fits -> if (p.early > 0) "early" else "bad"
        p.how != null -> p.how
        p.missed -> if (fits) "other" else "wrong"
        p.got.isNotEmpty() -> "half"
        else -> "none"
    }

    private const val ALL = 0xffffffffffffL
    private val WAIT = ByteArray(0)
    private val HEX = Regex("[0-9a-fA-F]+")
}
