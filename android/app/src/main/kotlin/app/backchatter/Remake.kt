package app.backchatter

import com.android.apksig.ApkSigner
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.EOFException
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.channels.FileChannel
import java.security.PrivateKey
import java.security.cert.X509Certificate
import java.util.zip.CRC32
import java.util.zip.Deflater
import java.util.zip.DeflaterOutputStream
import java.util.zip.InflaterInputStream

/**
 * Makes a test copy of an app: the same files, with other network settings and another signature. Its code stays as it is.
 * APKs are copied piece by piece, so their size doesn't matter for memory.
 */
object Remake {
    private const val SETTING = 0x01010527 // android:networkSecurityConfig
    private const val ANDROID = "http://schemas.android.com/apk/res/android"
    private const val FILE = "res/xml/backchatter_test_copy.xml"
    private const val REF = 1; private const val TEXT = 3; private const val BOOL = 0x12
    private const val NONE = -1

    /**
     * Writes the changed main APK to [out], unsigned. [splits] are only read. [own] are the app's own certificates, by
     * resource number. [rename], when given, also rewrites the manifest to install beside the original: a new package,
     * and every authority, permission and relative component name renamed so it doesn't clash. The code stays as it is.
     */
    fun base(from: File, splits: List<File>, out: File, clear: Boolean, own: List<Int>, scratch: File, going: () -> Boolean = { true }, rename: Rename? = null) {
        val used = (splits + from).flatMapTo(HashSet()) { f -> Zip(f).use { z -> z.find("resources.arsc")?.let { z.open(it).use(::packages) }.orEmpty() } }
        // A number of its own, so nothing the app has is touched.
        val id = (0x7e downTo 0x20).firstOrNull { it !in used } ?: throw Cant("This app uses every resource number")
        Zip(from).use { z ->
            val manifest = z.find("AndroidManifest.xml")?.let { e -> if (e.size > 20_000_000) null else z.open(e).use { it.readNBytesMax(20_000_000) } } ?: throw Cant("The app has no readable manifest")
            val edited = manifest(manifest, id shl 24 or 0x010000); val changed = rename?.apply(edited) ?: edited
            try {
                scratch.outputStream().buffered(1 shl 16).use { o -> val e = z.find("resources.arsc"); if (e == null) table(null, o, id) else z.open(e).use { table(it, o, id) } }
                z.copy(out, mapOf("AndroidManifest.xml" to Zip.New(bytes = changed), FILE to Zip.New(bytes = settings(clear, own)), "resources.arsc" to Zip.New(file = scratch)), going)
            } finally { scratch.delete() }
        }
    }

    /** Copies a split without its old signature files. [rename], when given, renames the split's package to match the clone's. */
    fun split(from: File, out: File, going: () -> Boolean = { true }, rename: Rename? = null) = Zip(from).use { z ->
        val extra = if (rename == null) emptyMap() else z.find("AndroidManifest.xml")?.let { e -> if (e.size > 20_000_000) null else z.open(e).use { it.readNBytesMax(20_000_000) } }
            ?.let { mapOf("AndroidManifest.xml" to Zip.New(bytes = rename.apply(it))) } ?: emptyMap()
        z.copy(out, extra, going)
    }

    /** Signs for Android 12 and later, which is all Backchatter runs on. */
    fun sign(from: File, out: File, key: PrivateKey, cert: X509Certificate) = ApkSigner.Builder(listOf(ApkSigner.SignerConfig.Builder("TEST", key, listOf(cert)).build()))
        .setInputApk(from).setOutputApk(out).setMinSdkVersion(31).setV1SigningEnabled(false).setV2SigningEnabled(true).setV3SigningEnabled(true).setV4SigningEnabled(false).build().sign()

    // ---- network settings ----

    /** Accepts Android's certificates, the owner's, and the app's own, everywhere, and pins nothing. */
    internal fun settings(clear: Boolean, own: List<Int>): ByteArray {
        val words = listOf("network-security-config", "base-config", "trust-anchors", "certificates", "cleartextTrafficPermitted", "src", "overridePins", "system", "user")
        val w = Out()
        fun start(name: String, vararg of: Triple<String, Int, Any>) = w.chunk(0x0102, 16) {
            u32(1); u32(NONE); u32(NONE); u32(words.indexOf(name)); u16(20); u16(20); u16(of.size); u16(0); u16(0); u16(0)
            for ((k, type, v) in of) { val d = if (v is String) words.indexOf(v) else v as Int; u32(NONE); u32(words.indexOf(k)); u32(if (type == TEXT) d else NONE); u16(8); u8(0); u8(type); u32(d) }
        }
        fun end(name: String) = w.chunk(0x0103, 16) { u32(1); u32(NONE); u32(NONE); u32(words.indexOf(name)) }
        fun cert(type: Int, v: Any) { start("certificates", Triple("src", type, v), Triple("overridePins", BOOL, NONE)); end("certificates") }
        start(words[0]); start("base-config", Triple("cleartextTrafficPermitted", BOOL, if (clear) NONE else 0)); start("trust-anchors")
        cert(TEXT, "system"); cert(TEXT, "user"); own.distinct().forEach { cert(REF, it) }
        end("trust-anchors"); end("base-config"); end(words[0])
        return Out().apply { chunk(0x0003, 8) { raw(pool(words)); raw(w.bytes()) } }.bytes()
    }

    // ---- manifest ----

    private class Odd(what: String) : IOException(what)

    /** Points the app's network settings at [to]. Everything else in the manifest stays. */
    internal fun manifest(b: ByteArray, to: Int): ByteArray = try { manifestOf(b, to) } catch (_: Odd) { throw Cant("This app’s manifest is built in a way that can’t be changed") } catch (_: RuntimeException) { throw Cant("This app’s manifest is damaged") }

    private fun manifestOf(b: ByteArray, to: Int): ByteArray {
        val i = ByteBuffer.wrap(b).order(ByteOrder.LITTLE_ENDIAN)
        fun short(p: Int) = i.getShort(p).toInt() and 0xffff
        // Each part: where it starts and how long it is.
        val parts = ArrayList<Pair<Int, Int>>(); var p = short(2)
        val end = minOf(i.getInt(4), b.size)
        while (p + 8 <= end) { val n = i.getInt(p + 4); if (n < 8 || n > end - p) throw Odd("size"); parts += p to n; p += n }
        val pool = parts.firstOrNull { short(it.first) == 0x0001 } ?: throw Odd("strings")
        val map = parts.firstOrNull { short(it.first) == 0x0180 } ?: throw Odd("names")
        val words = Words(b, pool.first, pool.second)
        val ids = (0 until (map.second - short(map.first + 2)) / 4).map { i.getInt(map.first + short(map.first + 2) + it * 4) }
        val app = parts.firstOrNull { (q, _) -> short(q) == 0x0102 && words[i.getInt(q + short(q + 2) + 4)] == "application" }?.first ?: throw Odd("application")
        val ext = app + short(app + 2); val first = ext + short(ext + 8); val each = short(ext + 10); val count = short(ext + 12)
        if (each < 20) throw Odd("attributes")
        fun name(k: Int) = i.getInt(first + k * each + 4)
        // Already there: only its value changes.
        (0 until count).firstOrNull { ids.getOrNull(name(it)) == SETTING }?.let { k ->
            val at = first + k * each
            return b.copyOf().also { o -> ByteBuffer.wrap(o).order(ByteOrder.LITTLE_ENDIAN).run { putInt(at + 8, NONE); putShort(at + 12, 8); put(at + 14, 0); put(at + 15, REF.toByte()); putInt(at + 16, to) } }
        }
        val have = ids.indexOf(SETTING)
        if (have < 0 && words.styles > 0) throw Odd("styles")
        // Names of Android's own settings come first in the list, so the new one goes behind them and the rest moves up by one.
        val spot = if (have >= 0) have else ids.size
        fun moved(s: Int) = if (have >= 0 || s == NONE || s < spot) s else s + 1
        val space = parts.firstOrNull { (q, _) -> short(q) == 0x0100 && words[i.getInt(q + short(q + 2) + 4)] == ANDROID }?.let { (q, _) -> i.getInt(q + short(q + 2) + 4) }
            ?: (0 until count).firstOrNull { name(it) in ids.indices }?.let { i.getInt(first + it * each) } ?: throw Odd("namespace")
        val place = (0 until count).firstOrNull { k -> ids.getOrNull(name(k)).let { it == null || it.toUInt() > SETTING.toUInt() } } ?: count

        val o = Out()
        o.chunk(short(0), 8) {
            for ((q, n) in parts) when {
                q == pool.first && have < 0 -> raw(words.with("networkSecurityConfig", spot))
                q == map.first && have < 0 -> chunk(0x0180, 8) { ids.forEach { u32(it) }; u32(SETTING) }
                short(q) !in 0x0100..0x0104 -> raw(b, q, n)
                else -> {
                    val c = b.copyOfRange(q, q + n); val y = ByteBuffer.wrap(c).order(ByteOrder.LITTLE_ENDIAN); val h = short(q + 2)
                    fun fix(x: Int) { y.putInt(x, moved(y.getInt(x))) }
                    if (h >= 16) fix(12)
                    when (short(q)) {
                        0x0100, 0x0101, 0x0103 -> { fix(h); fix(h + 4) }
                        0x0104 -> { fix(h); if (y.get(h + 7).toInt() == TEXT) fix(h + 8) }
                        0x0102 -> { fix(h); fix(h + 4); val s = h + short(q + h + 8); val e = short(q + h + 10); for (k in 0 until short(q + h + 12)) { val x = s + k * e; fix(x); fix(x + 4); fix(x + 8); if (y.get(x + 15).toInt() == TEXT) fix(x + 16) } }
                    }
                    if (q != app) raw(c) else {
                        y.putInt(4, n + each); y.putShort(h + 12, (count + 1).toShort())
                        // These three name an attribute by its place, counted from 1.
                        for (x in listOf(h + 14, h + 16, h + 18)) { val v = y.getShort(x).toInt() and 0xffff; if (v > place) y.putShort(x, (v + 1).toShort()) }
                        val cut = first - q + place * each
                        raw(c, 0, cut)
                        u32(moved(space)); u32(spot); u32(NONE); u16(8); u8(0); u8(REF); u32(to); raw(ByteArray(each - 20))
                        raw(c, cut, n - cut)
                    }
                }
            }
        }
        return o.bytes()
    }

    /** A list of texts as Android stores it. */
    private class Words(private val b: ByteArray, private val at: Int, private val size: Int) {
        private val i = ByteBuffer.wrap(b).order(ByteOrder.LITTLE_ENDIAN)
        private val n = i.getInt(at + 8); val styles = i.getInt(at + 12); private val flags = i.getInt(at + 16); private val start = i.getInt(at + 20)
        val count get() = n
        private val utf8 = flags and 0x100 != 0; private val head = i.getShort(at + 2).toInt()
        init { if (n < 0 || n > size / 4 || start !in 0..size) throw Odd("strings") }

        operator fun get(k: Int): String? {
            if (k !in 0 until n) return null
            var p = at + start + i.getInt(at + head + k * 4)
            fun u8() = b[p++].toInt() and 0xff
            fun u16() = (i.getShort(p).toInt() and 0xffff).also { p += 2 }
            return if (utf8) { if (u8() and 0x80 != 0) p++; var l = u8(); if (l and 0x80 != 0) l = (l and 0x7f shl 8) or u8(); String(b, p, l, Charsets.UTF_8) }
            else { var l = u16(); if (l and 0x8000 != 0) l = (l and 0x7fff shl 16) or u16(); String(b, p, l * 2, Charsets.UTF_16LE) }
        }

        /** The same list with one more text at place [k]. */
        fun with(s: String, k: Int): ByteArray = Out().apply { chunk(0x0001, 28) {
            val data = size - start
            u32(n + 1); u32(0); u32(flags and 1.inv()); u32(28 + (n + 1) * 4); u32(0)
            for (x in 0..n) u32(if (x == k) data else i.getInt(at + head + (if (x < k) x else x - 1) * 4))
            raw(b, at + start, data); raw(text(s, utf8)); pad()
        } }.bytes()
    }

    private fun text(s: String, utf8: Boolean): ByteArray = Out().apply { if (utf8) { u8(s.length); u8(s.length); raw(s.toByteArray()); u8(0) } else { u16(s.length); raw(s.toByteArray(Charsets.UTF_16LE)); u16(0) } }.bytes()
    private fun pool(l: List<String>): ByteArray = Out().apply { chunk(0x0001, 28) {
        u32(l.size); u32(0); u32(0x100); u32(28 + l.size * 4); u32(0)
        var at = 0; val all = l.map { text(it, true) }
        all.forEach { u32(at); at += it.size }; all.forEach { raw(it) }; pad()
    } }.bytes()

    // ---- rename for a copy that installs beside the original ----

    /** A change to a binary manifest. [apply] turns the old bytes into the new ones. */
    fun interface Rename { fun apply(manifest: ByteArray): ByteArray }

    /** What's added to a package name to name its clone. Short, valid, and unlikely to clash with anything the app has. */
    const val CLONE = ".bcclone"
    /** The clone's package name, which installs beside the original. */
    fun clonePackage(pkg: String) = pkg + CLONE

    private val COMPONENT = setOf("activity", "activity-alias", "service", "receiver", "provider", "application", "instrumentation")

    /** Turns a relative component name into one that still points at the app's own code, whose package doesn't change. */
    internal fun absolute(value: String, old: String): String? = when {
        value.startsWith(".") -> old + value
        '.' !in value -> "$old.$value"
        else -> null // already absolute, and the code stays under the old package
    }

    /** Swaps the old package prefix for the new one. Leaves Android's own names (android.permission.*) alone. */
    internal fun prefixed(value: String, old: String, new: String): String? = when {
        value == old -> new
        value.startsWith("$old.") -> new + value.substring(old.length)
        else -> null
    }

    /** Every authority made unique, so the clone's providers never clash with the original's. */
    internal fun authorities(value: String, old: String, new: String): String =
        value.split(';').joinToString(";") { a -> if (a.startsWith(old)) new + a.substring(old.length) else if (a.isEmpty()) a else a + CLONE }

    /** The new value for one manifest attribute, or null to leave it as it is. Pure, so it can be checked on its own. */
    internal fun newValue(tag: String, android: Boolean, attr: String, value: String, old: String, new: String): String? {
        if (!android) return if (tag == "manifest" && attr == "package") new else null
        return when (attr) {
            "authorities" -> authorities(value, old, new)
            "name" -> if (tag in COMPONENT) absolute(value, old) else prefixed(value, old, new)
            "targetActivity" -> absolute(value, old) ?: prefixed(value, old, new)
            "permission", "readPermission", "writePermission", "targetPackage", "taskAffinity" -> prefixed(value, old, new)
            else -> null
        }
    }

    /**
     * Rewrites a binary manifest so the copy installs beside the original: the package becomes [new], and every
     * authority, custom permission and relative component name is renamed to match. Only string values change; the
     * element layout stays. New strings go at the end of the pool, so nothing already referenced has to move.
     */
    fun rename(manifest: ByteArray, old: String, new: String): ByteArray = try { renameOf(manifest, old, new) } catch (_: Odd) { throw Cant("This app’s manifest is built in a way that can’t be cloned") } catch (_: RuntimeException) { throw Cant("This app’s manifest is damaged") }

    private fun renameOf(b: ByteArray, old: String, new: String): ByteArray {
        val i = ByteBuffer.wrap(b).order(ByteOrder.LITTLE_ENDIAN)
        fun short(p: Int) = i.getShort(p).toInt() and 0xffff
        val parts = ArrayList<Pair<Int, Int>>(); var p = short(2)
        val end = minOf(i.getInt(4), b.size)
        while (p + 8 <= end) { val n = i.getInt(p + 4); if (n < 8 || n > end - p) throw Odd("size"); parts += p to n; p += n }
        val pool = parts.firstOrNull { short(it.first) == 0x0001 } ?: throw Odd("strings")
        val words = Words(b, pool.first, pool.second)
        if (words.styles > 0) throw Odd("styles")
        val strings = ArrayList((0 until words.count).map { words[it] ?: throw Odd("string") })
        val index = HashMap<String, Int>(); strings.forEachIndexed { k, s -> index.putIfAbsent(s, k) }
        fun idx(s: String) = index.getOrPut(s) { strings.add(s); strings.size - 1 }

        // First pass: find every value that changes, so the new strings exist before anything points at them.
        fun eachAttr(q: Int, body: (name: Int, nsUri: String?, tag: String, raw: Int, type: Int, dataAt: Int) -> Unit) {
            val ext = q + short(q + 2); val tag = words[i.getInt(ext + 4)] ?: return
            val first = ext + short(ext + 8); val each = short(ext + 10); val count = short(ext + 12)
            if (each < 20) throw Odd("attributes")
            for (k in 0 until count) { val at = first + k * each; val ns = i.getInt(at); body(i.getInt(at + 4), if (ns < 0) null else words[ns], tag, at + 8, b[at + 15].toInt() and 0xff, at + 16) }
        }
        val ANDROID = "http://schemas.android.com/apk/res/android"
        for ((q, _) in parts) if (short(q) == 0x0102) eachAttr(q) { name, ns, tag, raw, type, dataAt ->
            val attr = words[name] ?: return@eachAttr
            val now = if (raw.let { i.getInt(it) } >= 0) words[i.getInt(raw)] else if (type == TEXT) words[i.getInt(dataAt)] else null
            now?.let { newValue(tag, ns == ANDROID, attr, it, old, new) }?.let { idx(it) }
        }

        val o = Out()
        o.chunk(short(0), 8) {
            for ((q, n) in parts) when {
                q == pool.first -> raw(renamePool(strings))
                short(q) != 0x0102 -> raw(b, q, n)
                else -> {
                    val c = b.copyOfRange(q, q + n); val y = ByteBuffer.wrap(c).order(ByteOrder.LITTLE_ENDIAN)
                    eachAttr(q) { name, ns, tag, raw, type, dataAt ->
                        val attr = words[name] ?: return@eachAttr
                        val now = if (i.getInt(raw) >= 0) words[i.getInt(raw)] else if (type == TEXT) words[i.getInt(dataAt)] else null
                        now?.let { newValue(tag, ns == ANDROID, attr, it, old, new) }?.let { to ->
                            val ni = idx(to); y.putInt(raw - q, ni); if (type == TEXT) y.putInt(dataAt - q, ni)
                        }
                    }
                    raw(c)
                }
            }
        }
        return o.bytes()
    }

    /** A fresh UTF-8 string pool, with lengths encoded the way Android reads them, so long names survive. */
    private fun renamePool(strings: List<String>): ByteArray = Out().apply {
        val data = Out()
        val offsets = IntArray(strings.size)
        strings.forEachIndexed { k, s -> offsets[k] = data.size(); val by = s.toByteArray(Charsets.UTF_8); data.len(s.length); data.len(by.size); data.raw(by); data.u8(0) }
        val body = data.bytes()
        val start = 28 + strings.size * 4
        chunk(0x0001, 28) {
            u32(strings.size); u32(0); u32(0x100); u32(start); u32(0)
            offsets.forEach { u32(it) }; raw(body); pad()
        }
    }.bytes()

    // ---- resource table ----

    /** The numbers of the resource packages in a table. */
    internal fun packages(s: InputStream): Set<Int> {
        val i = In(s); val out = HashSet<Int>()
        if (i.u16() != 0x0002) return out
        i.skip(i.u16() - 4L)
        while (true) {
            val type = try { i.u16() } catch (_: EOFException) { return out }
            val head = i.u16(); val n = i.u32().toLong() and 0xffffffffL
            if (n < 8 || head < 8) return out
            if (type == 0x0200) { out += i.u32(); i.skip(n - 12) } else i.skip(n - 8)
        }
    }

    /** Copies the table and adds one package holding one entry, the new network settings. Only the head of the text list is changed on the way. */
    internal fun table(s: InputStream?, o: OutputStream, id: Int) {
        if (s == null) { val w = pool(listOf(FILE)); val p = pack(id, 0); o.write(Out().apply { u16(2); u16(12); u32(12 + w.size + p.size); u32(1); raw(w); raw(p) }.bytes()); return }
        val i = In(s); val why = "This app’s resources are built in a way that can’t be changed"
        if (i.u16() != 0x0002 || i.u16() != 12) throw Cant(why)
        val whole = i.u32(); val count = i.u32()
        if (i.u16() != 0x0001 || i.u16() != 28) throw Cant(why)
        val size = i.u32(); val n = i.u32(); val styles = i.u32(); val flags = i.u32(); val start = i.u32(); val styled = i.u32()
        val until = if (styles > 0) styled else size
        if (n < 0 || styles < 0 || start != 28 + (n + styles) * 4 || until < start || size < until || whole < size) throw Cant(why)
        val new = text(FILE, flags and 0x100 != 0); val data = until - start
        val fill = (4 - (data + new.size) % 4) % 4; val more = 4 + new.size + fill
        val pack = pack(id, n)
        o.write(Out().apply { u16(2); u16(12); u32(whole + more + pack.size); u32(count + 1); u16(1); u16(28); u32(size + more); u32(n + 1); u32(styles); u32(flags and 1.inv()); u32(start + 4); u32(if (styles > 0) styled + more else 0) }.bytes())
        i.copy(o, n * 4L); o.write(Out().apply { u32(data) }.bytes()); i.copy(o, styles * 4L)
        i.copy(o, data.toLong()); o.write(new); o.write(ByteArray(fill)); i.copy(o, (size - until).toLong())
        i.copy(o, (whole - 12 - size).toLong()); o.write(pack)
    }

    private fun pack(id: Int, text: Int): ByteArray {
        val types = pool(listOf("xml")); val keys = pool(listOf("backchatter_test_copy")); val name = "app.backchatter.testcopy"
        return Out().apply { chunk(0x0200, 288) {
            u32(id); raw(name.toByteArray(Charsets.UTF_16LE)); raw(ByteArray(256 - name.length * 2))
            u32(288); u32(1); u32(288 + types.size); u32(1); u32(0)
            raw(types); raw(keys)
            chunk(0x0202, 16) { u8(1); u8(0); u16(0); u32(1); u32(0) }
            chunk(0x0201, 84) { u8(1); u8(0); u16(0); u32(1); u32(88); u32(64); raw(ByteArray(60)); u32(0); u16(8); u16(0); u32(0); u16(8); u8(0); u8(TEXT); u32(text) }
        } }.bytes()
    }

    // ---- bytes ----

    private class Out {
        private val o = ByteArrayOutputStream()
        fun u8(v: Int) = o.write(v)
        fun u16(v: Int) { u8(v); u8(v shr 8) }
        fun u32(v: Int) { u16(v); u16(v shr 16) }
        fun raw(b: ByteArray, at: Int = 0, n: Int = b.size) = o.write(b, at, n)
        fun pad() { while (o.size() % 4 != 0) u8(0) }
        fun size() = o.size()
        /** A string pool length the way Android writes it: one byte under 128, two with the high bit set otherwise. */
        fun len(v: Int) { if (v >= 0x80) { u8((v shr 8) or 0x80); u8(v and 0xff) } else u8(v) }
        fun chunk(type: Int, head: Int, fill: Out.() -> Unit) { val b = Out().apply(fill).bytes(); u16(type); u16(head); u32(8 + b.size); raw(b) }
        fun bytes(): ByteArray = o.toByteArray()
    }

    private class In(s: InputStream) {
        private val s = DataInputStream(s.buffered(1 shl 16)); private val b = ByteArray(1 shl 16)
        fun u16() = java.lang.Short.toUnsignedInt(java.lang.Short.reverseBytes(s.readShort()))
        fun u32() = Integer.reverseBytes(s.readInt())
        fun skip(n: Long) = copy(null, n)
        fun copy(o: OutputStream?, n: Long) { var left = n; while (left > 0) { val k = s.read(b, 0, minOf(left, b.size.toLong()).toInt()); if (k < 0) throw EOFException(); o?.write(b, 0, k); left -= k } }
    }
}

/** An APK's list of files. Entries move to another APK as they are, without unpacking them. */
class Zip(f: File) : AutoCloseable {
    class Entry(val name: String, val method: Int, val flags: Int, val time: Int, val crc: Int, val packed: Long, val size: Long, val head: Long)
    class New(val bytes: ByteArray? = null, val file: File? = null)

    private val r = RandomAccessFile(f, "r")
    private val ch: FileChannel = r.channel
    val entries: List<Entry>

    init {
        try { entries = list() } catch (e: IOException) { r.close(); throw Cant("The app’s file is damaged") } catch (e: RuntimeException) { r.close(); throw Cant("The app’s file is damaged") }
    }

    private fun read(at: Long, n: Int): ByteBuffer { val b = ByteBuffer.allocate(n).order(ByteOrder.LITTLE_ENDIAN); while (b.hasRemaining()) if (ch.read(b, at + b.position()) < 0) throw EOFException(); b.flip(); return b }

    private fun list(): List<Entry> {
        val n = minOf(ch.size(), 65_557L).toInt(); val from = ch.size() - n; val t = read(from, n)
        val e = (n - 22 downTo 0).first { t.getInt(it) == 0x06054b50 && it + 22 + (t.getShort(it + 20).toInt() and 0xffff) == n }
        val count = t.getShort(e + 10).toInt() and 0xffff; val size = t.getInt(e + 12); val at = t.getInt(e + 16).toLong() and 0xffffffffL
        if (size < 0 || size > 200_000_000) throw IOException("size")
        val d = read(at, size); var p = 0
        return List(count) {
            if (d.getInt(p) != 0x02014b50) throw IOException("entry")
            val k = d.getShort(p + 28).toInt() and 0xffff; val name = ByteArray(k).also { b -> d.position(p + 46); d.get(b) }
            fun long(x: Int) = d.getInt(p + x).toLong() and 0xffffffffL
            Entry(String(name, Charsets.UTF_8), d.getShort(p + 10).toInt(), d.getShort(p + 8).toInt() and 0xffff, d.getInt(p + 12), d.getInt(p + 16), long(20), long(24), long(42))
                .also { p += 46 + k + (d.getShort(p + 30).toInt() and 0xffff) + (d.getShort(p + 32).toInt() and 0xffff) }
        }
    }

    fun find(name: String) = entries.firstOrNull { it.name == name }
    private fun data(e: Entry): Long { val h = read(e.head, 30); if (h.getInt(0) != 0x04034b50) throw Cant("The app’s file is damaged"); return e.head + 30 + (h.getShort(26).toInt() and 0xffff) + (h.getShort(28).toInt() and 0xffff) }

    fun open(e: Entry): InputStream {
        var at = data(e); var left = e.packed
        val raw = object : InputStream() {
            override fun read() = ByteArray(1).let { if (read(it, 0, 1) < 1) -1 else it[0].toInt() and 0xff }
            override fun read(b: ByteArray, o: Int, n: Int): Int { if (left <= 0) return -1; val k = ch.read(ByteBuffer.wrap(b, o, minOf(n.toLong(), left).toInt()), at); if (k > 0) { at += k; left -= k }; return k }
        }
        return if (e.method == 0) raw else InflaterInputStream(raw, java.util.zip.Inflater(true), 1 shl 16)
    }

    /** Writes a new APK with the entries of [new] added or put in place of the old ones. Old signature files are left out. */
    fun copy(out: File, new: Map<String, New>, going: () -> Boolean) = RandomAccessFile(out, "rw").use { w ->
        w.setLength(0); val o = w.channel; val list = ByteArrayOutputStream(); var n = 0
        fun put(b: ByteBuffer) { while (b.hasRemaining()) o.write(b) }
        fun entry(name: String, method: Int, flags: Int, time: Int, crc: Int, packed: Long, size: Long, body: () -> Unit) {
            if (!going()) throw Cant("Stopped before it finished")
            val at = o.position(); val b = name.toByteArray(); if (at + packed > 0xfffffff0L) throw Cant("The app is too large to copy")
            // Android maps stored files straight into memory: libraries need whole pages of 16 KB, the rest 4 bytes.
            val align = if (method != 0) 1 else if (name.endsWith(".so")) 16384 else 4
            val extra = if (align == 1) 0 else 6 + ((align - (at + 30 + b.size + 6) % align) % align).toInt()
            val keep = flags and 0x800
            put(le(30 + b.size + extra) { putInt(0x04034b50); putShort(20); putShort(keep.toShort()); putShort(method.toShort()); putInt(time); putInt(crc); putInt(packed.toInt()); putInt(size.toInt()); putShort(b.size.toShort()); putShort(extra.toShort()); put(b); if (extra > 0) { putShort(0xd935.toShort()); putShort((extra - 4).toShort()); putShort(align.toShort()) } })
            body()
            list.write(le(46 + b.size) { putInt(0x02014b50); putShort(20); putShort(20); putShort(keep.toShort()); putShort(method.toShort()); putInt(time); putInt(crc); putInt(packed.toInt()); putInt(size.toInt()); putShort(b.size.toShort()); position(42); putInt(at.toInt()); put(b) }.array()); n++
        }
        fun add(name: String, x: New, time: Int) {
            if (x.file != null) { val crc = CRC32(); x.file.inputStream().use { i -> val b = ByteArray(1 shl 16); while (true) { val k = i.read(b); if (k < 0) break; crc.update(b, 0, k) } }
                entry(name, 0, 0, time, crc.value.toInt(), x.file.length(), x.file.length()) { x.file.inputStream().channel.use { move(it, 0, it.size(), o) } }
            } else { val b = x.bytes!!; val crc = CRC32().apply { update(b) }.value.toInt(); val d = Deflater(6, true); val z = ByteArrayOutputStream().also { s -> DeflaterOutputStream(s, d).use { it.write(b) } }.toByteArray(); d.end()
                entry(name, 8, 0, time, crc, z.size.toLong(), b.size.toLong()) { put(ByteBuffer.wrap(z)) } }
        }
        val left = LinkedHashMap(new); val seen = HashSet<String>()
        for (e in entries) {
            if (SIGNED.matches(e.name) || e.name == "stamp-cert-sha256" || !seen.add(e.name)) continue
            val x = left.remove(e.name)
            if (x != null) add(e.name, x, e.time) else entry(e.name, e.method, e.flags, e.time, e.crc, e.packed, e.size) { move(ch, data(e), e.packed, o) }
        }
        val day = entries.firstOrNull()?.time ?: 0x00210000
        left.forEach { (k, v) -> add(k, v, day) }
        if (n > 65_535) throw Cant("The app has too many files to copy")
        val at = o.position(); put(ByteBuffer.wrap(list.toByteArray()))
        put(le(22) { putInt(0x06054b50); putInt(0); putShort(n.toShort()); putShort(n.toShort()); putInt(list.size()); putInt(at.toInt()) })
    }

    private fun le(n: Int, fill: ByteBuffer.() -> Unit): ByteBuffer = ByteBuffer.allocate(n).order(ByteOrder.LITTLE_ENDIAN).apply(fill).apply { position(0); limit(n) }
    private fun move(from: FileChannel, at: Long, n: Long, to: FileChannel) { var p = at; val end = at + n; while (p < end) { val k = from.transferTo(p, end - p, to); if (k <= 0) throw Cant("The app’s file is damaged"); p += k } }

    override fun close() = r.close()
    private companion object { val SIGNED = Regex("META-INF/(MANIFEST\\.MF|[^/]+\\.(SF|RSA|DSA|EC))") }
}
