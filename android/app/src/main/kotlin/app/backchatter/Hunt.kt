package app.backchatter

import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.security.KeyFactory
import java.security.MessageDigest
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.security.spec.PKCS8EncodedKeySpec
import java.util.Base64
import java.util.zip.GZIPInputStream
import java.util.zip.ZipInputStream

/**
 * Finds certificates, keys, key stores and pinned keys in an app's files by their content, not their names, because
 * shrunk apps rename files. It reads DER that starts anywhere, base64 and hex, simple XOR, and UTF-16 text, skips the
 * signature files, and scans one ABI. No Android classes, so it runs in a plain JVM test. Everything it reads is
 * hostile, so sizes are bound and parse errors are caught. Ported from the proven cert-hunt research.
 */
data class Find(val kind: String, val where: String, val offset: Int, val how: String, val title: String, val id: String, val bytes: ByteArray? = null)

class Hunt(
    private val maxEntry: Int = 48 shl 20,
    private val maxTotal: Long = 512L shl 20,
    private val maxMs: Long = 120_000,
    private val maxFinds: Int = 50_000,
    private val maxPerFile: Int = 5_000,
    private val maxFindBytes: Long = 96L shl 20,
    private val out: (Find) -> Unit,
) {
    private val cf = CertificateFactory.getInstance("X.509")
    val seenCerts = HashMap<String, X509Certificate>()
    private val b64 = Base64.getDecoder()
    var abi: String? = null

    // Everything read is hostile, so the whole search is bound: bytes read, time taken, and how much is kept.
    // The owner can stop it, and a limit or a stop sets [limited] so the result can say it may be incomplete.
    @Volatile var stopped = false
    var limited = false; private set
    var why: String? = null; private set
    private val started = System.nanoTime()
    private var read = 0L
    private var finds = 0
    private var findBytes = 0L
    private var perFile = 0

    /** True when the search must end now: the owner stopped it, or it passed the time or byte ceiling. */
    fun over(): Boolean = when {
        stopped -> mark("stopped")
        System.nanoTime() - started > maxMs * 1_000_000L -> mark("time")
        read >= maxTotal -> mark("bytes")
        else -> false
    }
    private fun mark(r: String): Boolean { limited = true; if (why == null) why = r; return true }
    private fun capped() = if (finds >= maxFinds || perFile >= maxPerFile) mark("finds") else false

    /** Every find goes through here so their number and kept bytes stay bound. */
    private fun emit(f: Find) {
        if (capped()) return
        finds++; perFile++
        val extra = f.bytes?.size?.toLong() ?: 0L
        if (extra > 0 && findBytes + extra > maxFindBytes) { mark("findBytes"); out(f.copy(bytes = null)) }
        else { findBytes += extra; out(f) }
    }

    fun apk(name: String, s: InputStream, depth: Int = 0) {
        ZipInputStream(java.io.BufferedInputStream(s, 1 shl 16)).use { z ->
            while (true) {
                if (over()) break
                val e = z.nextEntry ?: break
                if (e.isDirectory || skip(e.name)) continue
                blob("$name!/${e.name}", read(z), depth)
            }
        }
    }

    private fun skip(n: String) = n.startsWith("META-INF/") && (n.endsWith(".SF") || n.endsWith(".MF")) || (n.startsWith("lib/") && abi != null && !n.startsWith("lib/$abi/"))

    private fun read(s: InputStream): ByteArray {
        val o = ByteArrayOutputStream(); val b = ByteArray(1 shl 16)
        while (o.size() < maxEntry && read < maxTotal && !stopped) { val n = s.read(b); if (n < 0) break; o.write(b, 0, n); read += n }
        return o.toByteArray()
    }

    fun blob(path: String, d: ByteArray, depth: Int = 0) {
        if (depth == 0) { perFile = 0; read += d.size }
        if (d.size < 32 || over()) return
        if (depth < 3) {
            if (u(d, 0) == 0x50 && u(d, 1) == 0x4b && u(d, 2) == 3) runCatching { apk(path, d.inputStream(), depth + 1) }
            if (u(d, 0) == 0x1f && u(d, 1) == 0x8b) runCatching { blob("$path(gunzip)", read(GZIPInputStream(d.inputStream())), depth + 1) }
        }
        stores(path, d)
        der(path, d, "raw")
        text(path, d, "text")
        wide(d)?.let { text(path, it, "utf-16") }
    }

    private fun u(d: ByteArray, i: Int) = d[i].toInt() and 255

    private fun stores(path: String, d: ByteArray) {
        val head = (u(d, 0) shl 24) or (u(d, 1) shl 16) or (u(d, 2) shl 8) or u(d, 3)
        val type = when {
            head == 0xFEEDFEED.toInt() -> "JKS"
            head == 0xCECECECE.toInt() -> "JCEKS"
            (head == 1 || head == 2) && d.size > 32 && u(d, 4) == 0 && u(d, 5) == 0 && u(d, 6) == 0 && u(d, 7) == 20 -> "BKS"
            else -> null
        } ?: return
        emit(Find("store", path, 0, "header", type, sha(d), d))
    }

    /** DER that starts anywhere, also when every byte was XORed with one value. Structure is checked before the slow parser. */
    private fun der(path: String, d: ByteArray, how: String) {
        var i = 0
        val end = d.size - 40
        while (i < end) {
            if ((i and 0x3ff) == 0 && (over() || capped())) return // stop promptly inside a very large entry
            val x = u(d, i) xor 0x30
            val l = u(d, i + 1) xor x
            if (l != 0x82 && l != 0x81 && !(x == 0 && l in 0x28..0x7f)) { i++; continue }
            val len = when (l) { 0x82 -> (((u(d, i + 2) xor x) shl 8) or (u(d, i + 3) xor x)) + 4; 0x81 -> (u(d, i + 2) xor x) + 3; else -> l + 2 }
            if (len < 40 || i + len > d.size) { i++; continue }
            val p = i + when (l) { 0x82 -> 4; 0x81 -> 3; else -> 2 }
            val t = u(d, p) xor x
            if (t != 0x30 && !(t == 2 && (u(d, p + 1) xor x) == 1)) { i++; continue }
            if (x != 0 && !plausible(d, p, x)) { i++; continue }
            val b = d.copyOfRange(i, i + len)
            if (x != 0) for (j in b.indices) b[j] = (b[j].toInt() xor x).toByte()
            i += if (one(path, b, i, if (x == 0) how else "xor 0x%02x".format(x))) len else 1
        }
    }

    private fun plausible(d: ByteArray, p: Int, x: Int): Boolean {
        fun g(k: Int) = u(d, p + k) xor x
        if (g(0) == 0x30) { val t = when (g(1)) { 0x82 -> 4; 0x81 -> 3; else -> return false }; return g(t) == 0xA0 && g(t + 1) == 3 && g(t + 2) == 2 && g(t + 3) == 1 }
        return g(1) == 1 && ((g(2) == 3 && g(3) == 0x30) || (g(2) == 0 && g(3) == 0x30 && g(4) == 0x0d))
    }

    private fun one(path: String, b: ByteArray, at: Int, how: String): Boolean {
        val p = when (u(b, 1)) { 0x82 -> 4; 0x81 -> 3; else -> 2 }
        if (u(b, p) == 2 && u(b, p + 1) == 1) {
            val v = u(b, p + 2); val n = u(b, p + 3)
            if (v == 3 && n == 0x30) { emit(Find("store", path, at, how, "PKCS12", sha(b), b)); return true }
            if (v == 0 && n == 0x30) for (a in listOf("RSA", "EC", "Ed25519")) runCatching { KeyFactory.getInstance(a).generatePrivate(PKCS8EncodedKeySpec(b)) }.onSuccess {
                emit(Find("key", path, at, how, "PKCS8 $a", sha(b), b)); return true
            }
            if (v == 0 && n == 2 && b.size > 300 && u(b, p + 4) in 0x81..0x82) { emit(Find("key", path, at, how, "PKCS1 RSA", sha(b), b)); return true }
            if (v == 1 && n == 4 && u(b, p + 4) in listOf(32, 48, 66) && (p + 5 + u(b, p + 4)).let { it == b.size || (it < b.size && u(b, it) in 0xA0..0xA1) }) { emit(Find("key", path, at, how, "SEC1 EC", sha(b), b)); return true }
            return false
        }
        if (u(b, p) != 0x30) return false
        val t = when (u(b, p + 1)) { 0x82 -> p + 4; 0x81 -> p + 3; else -> return false }
        if (!(u(b, t) == 0xA0 && u(b, t + 1) == 3 && u(b, t + 2) == 2) && u(b, t) != 2) return false
        val c = runCatching { cf.generateCertificate(b.inputStream()) as X509Certificate }.getOrNull() ?: return false
        cert(path, at, how, c); return true
    }

    private fun cert(path: String, at: Int, how: String, c: X509Certificate) {
        val id = sha(c.encoded); seenCerts[id] = c
        emit(Find("cert", path, at, how, c.subjectX500Principal.name, id, c.encoded))
    }

    private val pem = Regex("-----BEGIN ([A-Z0-9 ]{3,40})-----([A-Za-z0-9+/=\\s\\\\:,.-]{40,20000}?)-----END")
    private val mii = Regex("M[IHEFGC][A-Za-z0-9+/][A-Za-z0-9+/\\r\\n]{90,}+={0,2}")
    private val pin = Regex("sha(1|256)[/=: ]{1,2}([A-Za-z0-9+/_-]{27,43}=?)")
    private val bare = Regex("(?<![A-Za-z0-9+/=])[A-Za-z0-9+/]{43}=(?![A-Za-z0-9+/=])")
    private val hex = Regex("(?<![0-9A-Fa-f])(?:[0-9A-Fa-f]{64}|(?:[0-9A-Fa-f]{2}:){31}[0-9A-Fa-f]{2})(?![0-9A-Fa-f:])")
    private val hexDer = Regex("3082[0-9a-fA-F]{200,}")

    private fun text(path: String, d: ByteArray, how: String) {
        val s = String(d, Charsets.ISO_8859_1)
        for (m in pem.findAll(s)) {
            if (capped() || over()) return
            val body = m.groupValues[2].replace("\\n", "").replace("\\r", "").filter { it.isLetterOrDigit() || it in "+/=" }
            val b = runCatching { b64.decode(body) }.getOrNull()
            if (b == null) { emit(Find("key?", path, m.range.first, how, "${m.groupValues[1]} (encrypted or damaged)", "")); continue }
            if (b.size > 64 && u(b, 0) == 0x30) { if (!whole(path, b, "$how PEM", m.range.first)) emit(Find(if ("KEY" in m.groupValues[1]) "key" else "pem", path, m.range.first, "$how PEM", m.groupValues[1], sha(b), b)) }
        }
        for (m in mii.findAll(s)) {
            if (capped() || over()) return
            val v = m.value.filter { it > ' ' && it != '=' && it != '\\' }; val b = runCatching { b64.decode(v.substring(0, v.length - if (v.length % 4 == 1) 1 else 0)) }.getOrNull() ?: continue
            whole(path, b, "$how base64", m.range.first)
        }
        for (m in hexDer.findAll(s)) { if (capped() || over()) return; val h = m.value.let { it.substring(0, it.length and 1.inv()) }; whole(path, ByteArray(h.length / 2) { h.substring(it * 2, it * 2 + 2).toInt(16).toByte() }, "$how hex", m.range.first) }
        for (m in pin.findAll(s)) { if (capped() || over()) return; emit(Find("pin", path, m.range.first, how, m.value, norm(m.groupValues[2]))) }
        for (m in bare.findAll(s)) { if (capped() || over()) return; emit(Find("pin?", path, m.range.first, how, m.value, norm(m.value))) }
        for (m in hex.findAll(s)) { if (capped() || over()) return; emit(Find("pin?", path, m.range.first, "$how hex", m.value, m.value.replace(":", "").lowercase())) }
    }

    private fun whole(path: String, b: ByteArray, how: String, at: Int): Boolean {
        if (b.size < 42 || u(b, 0) != 0x30) return false
        val len = when (u(b, 1)) { 0x82 -> ((u(b, 2) shl 8) or u(b, 3)) + 4; 0x81 -> u(b, 2) + 3; else -> u(b, 1) + 2 }
        return len in 42..b.size && one(path, b.copyOf(len), at, how)
    }

    /** Looks up the key hashes of certificates already found, as base64, hex and raw bytes, to confirm pins including unprefixed ones in packed bundles. */
    fun lookup(path: String, d: ByteArray, known: Map<String, String>) {
        val s = String(d, Charsets.ISO_8859_1)
        for ((hash, name) in known) {
            val raw = hash.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
            val b = Base64.getEncoder().encodeToString(raw)
            for ((how, needle) in listOf("base64" to b.trimEnd('='), "hex" to hash, "HEX" to hash.uppercase(), "raw bytes" to String(raw, Charsets.ISO_8859_1))) {
                val i = s.indexOf(needle); if (i >= 0) emit(Find("match", path, i, how, name, hash))
            }
        }
    }

    private fun norm(p: String) = runCatching { b64.decode(p.replace('-', '+').replace('_', '/').trimEnd('=').let { it + "=".repeat((4 - it.length % 4) % 4) }).joinToString("") { "%02x".format(it) } }.getOrDefault(p)

    private fun wide(d: ByteArray): ByteArray? {
        val o = ByteArrayOutputStream(); var i = 0; var run = 0; val st = ByteArrayOutputStream()
        while (i + 1 < d.size) {
            val c = u(d, i)
            if (d[i + 1] == 0.toByte() && (c in 32..126 || c == 10 || c == 13)) { st.write(c); run++; i += 2 }
            else { if (run >= 27) { o.write(st.toByteArray()); o.write(0) }; if (run > 0) st.reset(); run = 0; i++ }
        }
        if (run >= 27) o.write(st.toByteArray())
        return if (o.size() == 0) null else o.toByteArray()
    }

    companion object { fun sha(b: ByteArray) = MessageDigest.getInstance("SHA-256").digest(b).joinToString("") { "%02x".format(it) } }
}
