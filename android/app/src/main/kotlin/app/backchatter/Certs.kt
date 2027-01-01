package app.backchatter

import android.content.ContentValues
import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.net.http.X509TrustManagerExtensions
import android.os.Environment
import android.provider.MediaStore
import io.flutter.plugin.common.MethodCall
import org.json.JSONArray
import org.xmlpull.v1.XmlPullParser
import java.io.ByteArrayInputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.net.InetSocketAddress
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.net.Socket
import java.security.KeyStore
import java.security.MessageDigest
import java.security.cert.CertificateException
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.security.interfaces.ECPublicKey
import java.security.interfaces.RSAPublicKey
import java.util.Base64
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.zip.ZipFile
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSocket
import javax.net.ssl.TrustManagerFactory
import javax.net.ssl.X509TrustManager

/** One certificate, in the words and numbers a screen shows. */
object X509 {
    private fun sha(b: ByteArray) = MessageDigest.getInstance("SHA-256").digest(b)
    /** The hash of the public key, the way apps write it when they pin one. */
    fun pin(x: X509Certificate): String = "sha256/" + Base64.getEncoder().encodeToString(sha(x.publicKey.encoded))
    fun sha256(x: X509Certificate) = sha(x.encoded).joinToString(":") { "%02X".format(it) }
    fun pem(x: X509Certificate) = "-----BEGIN CERTIFICATE-----\n" + Base64.getMimeEncoder(64, "\n".toByteArray()).encodeToString(x.encoded) + "\n-----END CERTIFICATE-----\n"
    fun of(der: ByteArray) = CertificateFactory.getInstance("X.509").generateCertificate(ByteArrayInputStream(der)) as X509Certificate

    /** The common name if there is one, then the organisation. */
    fun name(dn: String): String = listOf("CN", "O", "OU").firstNotNullOfOrNull { k -> Regex("(?:^|,)\\s*$k=((?:\\\\.|[^,\\\\])+)").find(dn)?.groupValues?.get(1)?.replace(Regex("\\\\(.)"), "$1") }?.take(120) ?: dn.take(120)

    fun names(x: X509Certificate): List<String> = runCatching { x.subjectAlternativeNames.orEmpty().filter { it[0] == 2 || it[0] == 7 }.map { it[1].toString().take(260) } }.getOrDefault(emptyList())

    /** Whether the certificate is made out to this server. A star stands for one part of the name. */
    fun covers(x: X509Certificate, host: String): Boolean = host.trimEnd('.').lowercase().let { h -> names(x).any { n -> val p = n.lowercase(); p == h || p.startsWith("*.") && ':' !in h && h.substringAfter('.', "") == p.drop(2) && '.' in p.drop(2) } }

    private fun key(x: X509Certificate) = when (val k = x.publicKey) { is RSAPublicKey -> "RSA ${k.modulus.bitLength()}"; is ECPublicKey -> "EC ${k.params.order.bitLength()}"; else -> k.algorithm }

    fun show(x: X509Certificate): Map<String, Any?> = mapOf(
        "name" to name(x.subjectX500Principal.name), "by" to name(x.issuerX500Principal.name), "subject" to x.subjectX500Principal.name.take(600), "issuer" to x.issuerX500Principal.name.take(600),
        "from" to x.notBefore.time, "to" to x.notAfter.time, "names" to names(x).take(200), "key" to key(x), "signed" to x.sigAlgName, "serial" to x.serialNumber.toString(16).take(80),
        "sha" to sha256(x), "pin" to pin(x), "ca" to (x.basicConstraints >= 0), "self" to (x.subjectX500Principal == x.issuerX500Principal), "pem" to pem(x),
    )
}

/** What an app says it accepts from a server, read from its network security config. */
class Trust(val given: Boolean, val base: Scope, val domains: List<Scope>) {
    /** [trusts] holds system, user, or the name of a certificate that came with the app. [over] are those that skip the pins. */
    class Scope(val names: List<Pair<String, Boolean>>, val clear: Boolean, val trusts: List<String>, val over: Set<String>, val pins: List<String>, val until: Long?) {
        fun pinned(now: Long = System.currentTimeMillis()) = pins.isNotEmpty() && (until == null || until > now)
        /** Whether a certificate the owner added would be accepted here. */
        val reads get() = "user" in trusts && (!pinned() || "user" in over)
    }

    /** The longest matching name decides, as in Android. */
    fun of(host: String): Scope = domains.flatMap { s -> s.names.map { it to s } }.filter { (n, _) -> host.equals(n.first, true) || n.second && host.endsWith("." + n.first, true) }.maxByOrNull { it.first.first.length }?.second ?: base

    private class Node(val name: String, val of: Map<String, String>) { var text = ""; val kids = ArrayList<Node>() }

    companion object {
        /** What Android does when the app says nothing. */
        fun plain(target: Int, clear: Boolean) = Scope(emptyList(), clear, if (target < 24) listOf("system", "user") else listOf("system"), emptySet(), emptyList(), null)
        fun none(target: Int, clear: Boolean) = Trust(false, plain(target, clear), emptyList())

        /** [name] turns a reference such as @2130 into the name of the app's own file. Testing builds also use debug-overrides. */
        fun read(x: XmlPullParser, target: Int, debug: Boolean = false, name: (String) -> String = { it }): Trust {
            val top = Node("", emptyMap()); val open = ArrayList<Node>().apply { add(top) }; var n = 0
            while (x.next() != XmlPullParser.END_DOCUMENT) when (x.eventType) {
                XmlPullParser.START_TAG -> { if (++n > 20_000 || open.size > 30) break; Node(x.name, (0 until x.attributeCount).associate { x.getAttributeName(it) to x.getAttributeValue(it).orEmpty() }).let { open.last().kids += it; open += it } }
                XmlPullParser.TEXT -> open.last().text += x.text.orEmpty().trim().take(400)
                XmlPullParser.END_TAG -> if (open.size > 1) open.removeAt(open.size - 1)
            }
            val root = top.kids.firstOrNull { it.name == "network-security-config" } ?: top
            val extra = if (debug) root.kids.firstOrNull { it.name == "debug-overrides" }?.kids?.firstOrNull { it.name == "trust-anchors" } else null
            fun scope(k: Node, up: Scope, names: List<Pair<String, Boolean>>): Scope {
                val a = k.kids.firstOrNull { it.name == "trust-anchors" }; val p = k.kids.firstOrNull { it.name == "pin-set" }
                fun src(l: Node?) = l?.kids.orEmpty().filter { it.name == "certificates" }.map { (it.of["src"].orEmpty().let { s -> if (s.startsWith("@")) name(s) else s }) to (it.of["overridePins"] == "true") }
                val mine = src(a)
                return Scope(
                    names, k.of["cleartextTrafficPermitted"]?.let { it == "true" } ?: up.clear,
                    if (a == null) up.trusts else mine.map { it.first }, if (a == null) up.over else mine.filter { it.second }.map { it.first }.toSet(),
                    if (p == null) up.pins else p.kids.filter { it.name == "pin" }.map { "sha256/" + it.text }, if (p == null) up.until else p.of["expiration"]?.let { runCatching { java.time.LocalDate.parse(it).atStartOfDay(java.time.ZoneOffset.UTC).toInstant().toEpochMilli() }.getOrNull() },
                )
            }
            val first = plain(target, target < 28)
            val base = root.kids.firstOrNull { it.name == "base-config" }?.let { scope(it, first, emptyList()) } ?: first
            val all = ArrayList<Scope>()
            fun walk(k: Node, up: Scope) { scope(k, up, k.kids.filter { it.name == "domain" }.map { it.text to (it.of["includeSubdomains"] == "true") }).let { s -> all += s; k.kids.filter { it.name == "domain-config" }.forEach { walk(it, s) } } }
            root.kids.filter { it.name == "domain-config" }.forEach { walk(it, base) }
            val add = extra?.kids.orEmpty().filter { it.name == "certificates" }.map { it.of["src"].orEmpty().let { s -> if (s.startsWith("@")) name(s) else s } }
            // In a testing build these count everywhere, and skip the pins unless they say otherwise.
            fun more(s: Scope) = if (add.isEmpty()) s else Scope(s.names, s.clear, (s.trusts + add).distinct(), s.over + add, s.pins, s.until)
            return Trust(true, more(base), all.map(::more))
        }

        // android:networkSecurityConfig, the attribute whose resource id this holds in any manifest.
        private const val NSC = 0x01010527

        /**
         * The network security config resource id the app names, read from its BASE apk alone. A split apk has no
         * such setting, so reading one would wrongly judge an app to trust only Android’s certificates.
         */
        fun configId(a: ApplicationInfo): Int = configId(a.sourceDir)
        internal fun configId(base: String): Int = runCatching {
            ZipFile(base).use { z -> z.getEntry("AndroidManifest.xml")?.let { e -> z.getInputStream(e).use { it.readNBytesMax(8_000_000) } } }
        }.getOrNull()?.let(::networkSecurityConfigId) ?: 0

        /** Pulls the networkSecurityConfig resource id out of a binary manifest, or 0. Bounded and crash-proof. Pure, for testing. */
        internal fun networkSecurityConfigId(b: ByteArray): Int = runCatching {
            val i = ByteBuffer.wrap(b).order(ByteOrder.LITTLE_ENDIAN)
            fun short(p: Int) = i.getShort(p).toInt() and 0xffff
            val end = minOf(i.getInt(4), b.size)
            val parts = ArrayList<Pair<Int, Int>>(); var p = short(2)
            while (p + 8 <= end) { val n = i.getInt(p + 4); if (n < 8 || n > end - p) break; parts += p to n; p += n; if (parts.size > 100_000) break }
            val map = parts.firstOrNull { short(it.first) == 0x0180 } ?: return@runCatching 0
            val ids = (0 until (map.second - short(map.first + 2)) / 4).map { i.getInt(map.first + short(map.first + 2) + it * 4) }
            for ((q, n) in parts) if (short(q) == 0x0102) {
                val ext = q + short(q + 2); val first = ext + short(ext + 8); val each = short(ext + 10); val count = short(ext + 12)
                if (each < 20) continue
                for (k in 0 until count) { val at = first + k * each; if (at + 20 > q + n) break; if (ids.getOrNull(i.getInt(at + 4)) == NSC) return@runCatching i.getInt(at + 16) }
            }
            0
        }.getOrDefault(0)

        /** The rules of an installed app, and the certificates it brought for them. */
        fun of(c: Context, a: ApplicationInfo, files: MutableMap<String, ByteArray> = HashMap(), own: MutableSet<Int> = HashSet()): Trust {
            val clear = a.flags and ApplicationInfo.FLAG_USES_CLEARTEXT_TRAFFIC != 0
            return runCatching {
                val id = configId(a)
                if (id == 0) return none(a.targetSdkVersion, clear)
                val r = c.packageManager.getResourcesForApplication(a)
                r.getXml(id).use { x -> read(x, a.targetSdkVersion, a.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0) { ref ->
                    val n = ref.drop(1).toIntOrNull() ?: return@read ref
                    own += n
                    val called = runCatching { r.getResourceEntryName(n) }.getOrDefault("own certificate")
                    runCatching { r.openRawResource(n).use { files[called] = it.readNBytesMax(400_000) } }
                    called
                } }
            }.getOrDefault(none(a.targetSdkVersion, clear))
        }
    }
}

/** What lies inside an app's files: certificates, keystores, pinned keys, and code that has its own idea about trust. */
class Inside(val certificates: List<Pair<String, X509Certificate>>, val stores: List<String>, val pins: Set<String>, val marks: Set<String>) {
    companion object {
        private val PIN = Regex("sha256/[A-Za-z0-9+/]{43}=")
        private val CODE = mapOf("Lcom/datatheorem/android/trustkit/" to "trustkit", "Lcom/appmattus/certificatetransparency/" to "transparency", "Lcom/google/android/play/core/integrity/" to "integrity", "Lcom/pairip/" to "pairip")
        private val LIBS = mapOf("libflutter.so" to "flutter", "libpairipcore.so" to "pairip")
        /** Marks that come from an app’s own native code (its .so files). Native pinning here won’t yield to a test copy. */
        val NATIVE_PIN = setOf("flutter", "pairip")
        // The Play store's tamper and licence guard (PairIP) leaves these names behind, even in the licence-check-only
        // form that ships no libpairipcore.so and keeps its real code out of classes.dex: the wrapper is still named in
        // the manifest (and sometimes resources). That form opens Play's "get this from Play" licence page, not the app.
        private val GUARD = listOf("com.pairip")

        /** Whether a [GUARD] name is in these bytes read as text. A binary manifest keeps ASCII as UTF-16, so it also looks with the null bytes dropped. Bounded and pure. */
        internal fun guarded(b: ByteArray): Boolean {
            val raw = String(b, Charsets.ISO_8859_1)
            if (GUARD.any { raw.contains(it) }) return true
            var j = 0; val c = ByteArray(b.size); for (x in b) if (x.toInt() != 0) c[j++] = x
            val packed = String(c, 0, j, Charsets.ISO_8859_1)
            return GUARD.any { packed.contains(it) }
        }

        /** Reads in small pieces, so the size of an app doesn't matter. */
        internal fun scan(i: InputStream, pins: MutableSet<String>, marks: MutableSet<String>) {
            val b = ByteArray(65536); var kept = 0
            while (true) {
                val n = i.read(b, kept, b.size - kept); if (n < 0) break
                val s = String(b, 0, kept + n, Charsets.ISO_8859_1)
                if (pins.size < 500) PIN.findAll(s).forEach { pins += it.value }
                CODE.forEach { (k, v) -> if (k in s) marks += v }
                // The end comes again with the next piece, in case something lies across.
                val tail = minOf(64, kept + n); System.arraycopy(b, kept + n - tail, b, 0, tail); kept = tail
            }
        }

        fun look(files: List<File>, going: () -> Boolean = { true }): Inside {
            val certs = ArrayList<Pair<String, X509Certificate>>(); val stores = ArrayList<String>(); val pins = HashSet<String>(); val marks = HashSet<String>()
            for (f in files) try { ZipFile(f) } catch (_: IOException) { continue }.use { z ->
                for (e in z.entries()) {
                    if (!going()) throw Cant("Stopped before it finished")
                    LIBS[e.name.substringAfterLast('/')]?.let { marks += it }
                    val end = e.name.substringAfterLast('.', "").lowercase()
                    try {
                        if (end == "dex") z.getInputStream(e).use { scan(it, pins, marks) }
                        else if (e.name == "AndroidManifest.xml" || end == "arsc") { if ("pairip" !in marks && guarded(z.getInputStream(e).use { it.readNBytesMax(8_000_000) })) marks += "pairip" }
                        else if (end in setOf("bks", "jks", "p12", "pfx", "keystore", "bcfks") && stores.size < 200) stores += e.name.take(300)
                        else if (end in setOf("pem", "der", "cer", "crt") && certs.size < 300) parse(z.getInputStream(e).use { it.readNBytesMax(400_000) }).forEach { certs += e.name.take(300) to it }
                    } catch (_: IOException) {} catch (_: RuntimeException) {}
                }
            }
            return Inside(certs, stores, pins, marks)
        }

        /** One certificate, or several in one file. Anything else gives nothing. */
        fun parse(b: ByteArray): List<X509Certificate> = runCatching { CertificateFactory.getInstance("X.509").generateCertificates(ByteArrayInputStream(b)).filterIsInstance<X509Certificate>() }.getOrDefault(emptyList()).take(300)
    }
}

/** Certificates of other apps: what they bring, what they accept, and what their servers show. */
object Certs {
    private val looked = ConcurrentHashMap<String, Inside>()
    private fun system() = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm()).run { init(null as KeyStore?); trustManagers.first { it is X509TrustManager } as X509TrustManager }

    fun answer(c: Context, store: Store, call: MethodCall): Any? = when (call.method) {
        "certs.app" -> app(c, store, call.arguments as String)
        "certs.inside" -> inside(c, call.arguments as String)
        "certs.server" -> server(c, store, call.argument("pkg")!!, call.argument("host")!!)
        "certs.fetch" -> fetch(c, store, call.argument("pkg")!!, call.argument("host"))
        "certs.save" -> save(c, call.argument("name")!!, call.argument("pem")!!)
        "certs.hunt" -> hunt(c, store, call.arguments as String)
        "certs.huntStop" -> { huntStop(); null }
        "certs.huntSave" -> huntSave(c, call.argument("id")!!, call.argument("name")!!)
        "certs.export" -> export(c, call.arguments as String)
        else -> throw Cant("Unknown question")
    }

    // ---- deep byte search ----

    private val dug = ConcurrentHashMap<String, ByteArray>()
    @Volatile private var hunting: Hunt? = null

    /** Stops the deep search the owner started. The search checks this between files and inside a large one. */
    private fun huntStop() { hunting?.stopped = true }

    /**
     * Searches the app's files by content, logs each file opened and its verdict, and returns the certificates, keys,
     * stores and pinned keys found. A server certificate or a pin is public and decrypts nothing on its own; a client
     * certificate with its private key is the valuable find.
     */
    private fun hunt(c: Context, store: Store, pkg: String): Map<String, Any?> {
        val i = info(c, pkg); val a = i.applicationInfo!!; val files = files(a)
        val label = runCatching { c.packageManager.getApplicationLabel(a).toString() }.getOrDefault(pkg)
        val run = Steps.begin(); Steps.trim(store, "search", pkg)
        Steps.log(store, "search", pkg, run, "ok", "Started", "Searching $label’s files by content, not by name.")
        if (dug.size > 30) dug.clear()
        val finds = ArrayList<Find>()
        val h = Hunt(out = { finds += it }); h.abi = android.os.Build.SUPPORTED_ABIS.firstOrNull()
        hunting = h
        var opened = 0; var skipped = 0
        try { for (f in files) { if (h.over()) break; runCatching {
            java.util.zip.ZipInputStream(java.io.BufferedInputStream(f.inputStream(), 1 shl 16)).use { z ->
                while (true) {
                    if (h.over()) break
                    val e = z.nextEntry ?: break
                    if (e.isDirectory) continue
                    val name = e.name.take(300)
                    val end = name.substringAfterLast('.', "").lowercase()
                    if (name.startsWith("META-INF/") && (end == "sf" || end == "mf")) { skipped++; continue }
                    if (name.startsWith("lib/") && h.abi != null && !name.startsWith("lib/${h.abi}/")) { skipped++; continue }
                    val before = finds.size
                    runCatching { h.blob(name, readEntry(z)) }
                    opened++
                    verdictOf(finds.subList(before, finds.size))?.let { (job, word, detail) -> Steps.log(store, "search", pkg, run, job, word, "$name — $detail") }
                }
            }
        } } } finally { hunting = null }
        // Confirm pins: a pinned key that matches a certificate we found is a real pin for that certificate.
        val spki = h.seenCerts.values.associate { Hunt.sha(it.publicKey.encoded) to X509.name(it.subjectX500Principal.name) }
        val certs = finds.filter { it.kind == "cert" }.distinctBy { it.id }.mapNotNull { f -> f.bytes?.let { b -> runCatching { X509.show(X509.of(b)) + mapOf("where" to f.where, "how" to f.how, "id" to keep(f)) }.getOrNull() } }
        val keys = finds.filter { it.kind == "key" }.distinctBy { it.id + it.where }.map { f -> mapOf("title" to f.title, "where" to f.where, "how" to f.how, "id" to keep(f)) }
        val stores = finds.filter { it.kind == "store" }.distinctBy { it.id + it.where }.map { f -> mapOf("title" to f.title, "where" to f.where, "id" to keep(f)) }
        val pins = (finds.filter { it.kind == "pin" } + finds.filter { it.kind == "pin?" })
            .distinctBy { it.id.ifEmpty { it.title } }.take(400)
            .map { f -> mapOf("value" to f.title.take(80), "where" to f.where, "confirmed" to (f.id in spki), "name" to spki[f.id]) }
        val damaged = finds.count { it.kind == "key?" }
        if (keys.isNotEmpty()) {
            Steps.log(store, "search", pkg, run, "ok", "Key found", "${keys.size} private key${if (keys.size == 1) "" else "s"} found. A private key is the valuable find.")
            // A client certificate with its private key is the valuable find, so each is raised on its own, apart from public certs and pins.
            store.transact { keys.forEach { k -> Tools.find(store, "search", Finding("key:$pkg:${k["id"]}", "wait", "A private key in $label’s files", "${k["where"]}. A private key can read or stand in for this app’s traffic, unlike a public certificate or pinned key.", "Keep it safe, and save it only if you have a reason to."), System.currentTimeMillis()) } }
        }
        val note = if (h.limited) when (h.why) {
            "stopped" -> "You stopped the search, so it didn’t finish. What’s below is only the part it had reached."
            "time", "bytes" -> "The app was too large to search all the way, so this stopped at a safe limit. What’s below may be incomplete."
            else -> "There was too much to keep, so some finds were left out. What’s below may be incomplete."
        } else null
        note?.let { Steps.log(store, "search", pkg, run, if (h.why == "stopped") "stop" else "wait", "Stopped early", it) }
        Steps.log(store, "search", pkg, run, "ok", "Done", "$opened file${if (opened == 1) "" else "s"} searched, $skipped skipped. Found ${certs.size} certificate${if (certs.size == 1) "" else "s"}, ${keys.size} key${if (keys.size == 1) "" else "s"}, ${stores.size} store${if (stores.size == 1) "" else "s"}, ${pins.size} pinned key${if (pins.size == 1) "" else "s"}.")
        return mapOf("certs" to certs, "keys" to keys, "stores" to stores, "pins" to pins, "opened" to opened, "skipped" to skipped, "damaged" to damaged, "limited" to h.limited, "note" to note)
    }

    private fun readEntry(z: InputStream, max: Int = 48 shl 20): ByteArray {
        val o = java.io.ByteArrayOutputStream(); val b = ByteArray(1 shl 16)
        while (o.size() < max) { val n = z.read(b); if (n < 0) break; o.write(b, 0, n) }
        return o.toByteArray()
    }

    /** A short verdict for one file, from what was found in it. Null when nothing was. */
    private fun verdictOf(fs: List<Find>): Triple<String, String, String>? {
        if (fs.isEmpty()) return null
        fs.firstOrNull { it.kind == "key" }?.let { return Triple("ok", "Key", "holds a private key (${it.title}).") }
        fs.firstOrNull { it.kind == "store" }?.let { return Triple("wait", "Key store", "holds a ${it.title} key store.") }
        val certs = fs.count { it.kind == "cert" }
        if (certs > 0) return Triple("read", "Certificate", "holds $certs certificate${if (certs == 1) "" else "s"}.")
        val pins = fs.count { it.kind == "pin" || it.kind == "pin?" }
        if (pins > 0) return Triple("read", "Pinned key", "names $pins pinned key${if (pins == 1) "" else "s"}.")
        fs.firstOrNull { it.kind == "key?" }?.let { return Triple("wait", "Locked", "holds a ${it.title}.") }
        return null
    }

    private fun keep(f: Find): String { val id = (f.id.ifEmpty { Hunt.sha(f.bytes ?: ByteArray(0)) }) + ":" + f.where.hashCode(); f.bytes?.let { dug[id] = it }; return id }

    /** Saves one found certificate, key or store, by itself. Certificates go out as text; keys and stores as the bytes found. */
    private fun huntSave(c: Context, id: String, name: String): String {
        val b = dug[id] ?: throw Cant("That find is no longer held. Search again.")
        val cert = runCatching { X509.of(b) }.getOrNull()
        return if (cert != null) save(c, name, X509.pem(cert)) else saveBytes(c, name, b)
    }

    private fun saveBytes(c: Context, name: String, b: ByteArray): String {
        val file = name.replace(Regex("[^\\p{L}\\p{N} ._-]"), "_").trim('.', ' ').take(80).ifEmpty { "key" }
        val v = ContentValues().apply { put(MediaStore.Downloads.DISPLAY_NAME, file); put(MediaStore.Downloads.MIME_TYPE, "application/octet-stream"); put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS) }
        val uri = c.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, v) ?: throw Cant("Android didn’t allow the file")
        c.contentResolver.openOutputStream(uri)!!.use { it.write(b) }
        return file
    }

    /** Gathers the app's APK and any split APKs into one file the owner can keep or share. */
    private fun export(c: Context, pkg: String): String {
        val i = info(c, pkg); val a = i.applicationInfo!!; val files = files(a)
        val label = runCatching { c.packageManager.getApplicationLabel(a).toString() }.getOrDefault(pkg)
        val one = files.size == 1
        val file = (label.replace(Regex("[^\\p{L}\\p{N} ._-]"), "").trim().take(50).ifEmpty { pkg }) + (if (one) ".apk" else ".apks")
        val mime = if (one) "application/vnd.android.package-archive" else "application/zip"
        val v = ContentValues().apply { put(MediaStore.Downloads.DISPLAY_NAME, file); put(MediaStore.Downloads.MIME_TYPE, mime); put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS) }
        val uri = c.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, v) ?: throw Cant("Android didn’t allow the file")
        try {
            c.contentResolver.openOutputStream(uri)!!.use { o ->
                if (one) files[0].inputStream().use { it.copyTo(o, 1 shl 18) }
                else java.util.zip.ZipOutputStream(o).use { z -> files.forEachIndexed { k, f -> z.putNextEntry(java.util.zip.ZipEntry(if (k == 0) "base.apk" else "split${k}_${f.name}")); f.inputStream().use { it.copyTo(z, 1 shl 18) }; z.closeEntry() } }
            }
        } catch (_: java.io.IOException) { c.contentResolver.delete(uri, null, null); throw Cant("The file didn’t fit in Downloads") }
        return file
    }

    private fun info(c: Context, pkg: String) = runCatching { @Suppress("DEPRECATION") c.packageManager.getPackageInfo(pkg, PackageManager.GET_SIGNING_CERTIFICATES) }.getOrNull() ?: throw Cant("That app isn’t installed")
    private fun key(c: Context, pkg: String) = info(c, pkg).let { "$pkg ${it.longVersionCode} ${it.lastUpdateTime}" }

    fun files(a: ApplicationInfo) = (listOf(a.sourceDir) + a.splitSourceDirs.orEmpty()).map(::File)
    fun look(c: Context, pkg: String): Inside = looked.getOrPut(key(c, pkg)) { if (looked.size > 40) looked.clear(); Inside.look(files(info(c, pkg).applicationInfo!!)) }

    /**
     * Whether the Play store's tamper and licence guard (PairIP) is in this app, in any of its forms: the
     * libpairipcore.so, the pairip classes in dex, or the wrapper named in the manifest or resources. A copy or clone
     * of such an app opens Play's licence page instead of running, and there is no way round that. Cached, never crashes.
     */
    fun playProtected(c: Context, pkg: String): Boolean = runCatching { "pairip" in look(c, pkg).marks }.getOrDefault(false)

    private fun app(c: Context, store: Store, pkg: String): Map<String, Any?> {
        val i = info(c, pkg); val trust = Trust.of(c, i.applicationInfo!!); val seen = looked[key(c, pkg)]
        val kept = store.all("SELECT * FROM cert WHERE host IN (SELECT host FROM server WHERE pkg = ?)", pkg).associateBy { it["host"] }
        fun scope(s: Trust.Scope) = mapOf("names" to s.names.map { mapOf("name" to it.first, "sub" to it.second) }, "clear" to s.clear, "trusts" to s.trusts, "pins" to s.pins, "until" to s.until, "reads" to s.reads)
        return mapOf(
            "says" to says(c, pkg, trust, seen), "given" to trust.given, "base" to scope(trust.base), "domains" to trust.domains.take(300).map(::scope),
            "servers" to store.all("SELECT host, n, last FROM server WHERE pkg = ? ORDER BY last DESC LIMIT 300", pkg).map { s ->
                val k = kept[s["host"]]
                s + mapOf("cert" to k?.let { chain(it["chain"]).firstOrNull() }?.let { x -> X509.show(x).filterKeys { it != "pem" && it != "names" } }, "trusted" to k?.get("trusted"), "why" to k?.get("why"), "changed" to k?.get("changed"), "moved" to k?.let(::moved))
            },
        )
    }

    private fun inside(c: Context, pkg: String): Map<String, Any?> {
        val i = info(c, pkg); val own = HashMap<String, ByteArray>(); Trust.of(c, i.applicationInfo!!, own)
        val seen = look(c, pkg)
        val s = i.signingInfo
        val nowSha = runCatching { Certificate.current(c)?.let { X509.sha256(it) } }.getOrNull()
        fun mine(x: X509Certificate) = x.subjectX500Principal == x.issuerX500Principal && X509.name(x.subjectX500Principal.name) == "Backchatter on this phone"
        return mapOf(
            "signer" to s?.apkContentsSigners.orEmpty().mapNotNull { x -> runCatching { X509.show(X509.of(x.toByteArray())) }.getOrNull() },
            "older" to (if (s?.hasPastSigningCertificates() == true) s.signingCertificateHistory.orEmpty().dropLast(1).mapNotNull { x -> runCatching { X509.show(X509.of(x.toByteArray())) }.getOrNull() } else emptyList()),
            // "mine" marks Backchatter’s own certificate; "replaced" marks an older one of ours whose key the phone no longer uses.
            "files" to (own.flatMap { (n, b) -> Inside.parse(b).map { n to it } } + seen.certificates).distinctBy { X509.sha256(it.second) }.map { (n, x) -> X509.show(x) + ("file" to n) + ("mine" to mine(x)) + ("replaced" to (mine(x) && X509.sha256(x) != nowSha)) },
            "stores" to seen.stores, "pins" to seen.pins.sorted(), "marks" to seen.marks.toList(),
        )
    }

    /** Whether decrypting will work for this app, and what stands in the way. */
    private fun says(c: Context, pkg: String, t: Trust, seen: Inside?): Map<String, Any?> {
        val (can, why) = Readable.of(c, pkg)
        val no = ArrayList<String>()
        if (can != "never") {
            val closed = if (can == "yes") t.domains.filter { it.pinned() && !it.reads }.flatMap { s -> s.names.map { it.first } } else emptyList()
            if (closed.isNotEmpty()) no += "It pins ${closed.take(3).joinToString(", ")}${if (closed.size > 3) " and ${closed.size - 3} more" else ""}, so those stay closed."
            if (seen != null) no += seen.obstacles()
        }
        return mapOf(
            "can" to can, "why" to why, "but" to no, "copy" to (if (TestCopy.isOne(c, pkg)) "on" else if (TestCopy.cant(c, pkg) == null) "can" else null),
            "title" to when { can == "never" -> "Never decrypted"; can == "no" -> "Decrypting won’t work as it is"; "flutter" in seen?.marks.orEmpty() -> "Decrypting will show little"; no.isNotEmpty() -> "Decrypting works in part"; else -> "Decrypting works" },
        )
    }

    /** Things in an app's code that refuse an added certificate whatever its settings say. */
    fun Inside.obstacles(): List<String> = buildList {
        if (pins.isNotEmpty()) add("Its code names ${pins.size} pinned key${if (pins.size == 1) "" else "s"}. Servers checked that way stay closed.")
        if ("trustkit" in marks) add("It includes TrustKit, which checks pinned keys.")
        if ("transparency" in marks) add("It includes a check for public certificate logs, which yours isn’t in.")
        if ("flutter" in marks) add("It’s built with Flutter, which ignores certificates you add. Most of its traffic stays closed.")
    }

    // ---- what servers present ----

    private fun chain(json: Any?): List<X509Certificate> = runCatching { JSONArray(json as String).let { a -> (0 until a.length()).map { X509.of(Base64.getDecoder().decode(a.getString(it))) } } }.getOrDefault(emptyList())
    /** How the certificate before this one differs: another issuer says more than a renewal. */
    private fun moved(k: Map<String, Any?>): String? { val was = chain(k["was"]).firstOrNull() ?: return null; val now = chain(k["chain"]).firstOrNull() ?: return null; return if (was.issuerX500Principal == now.issuerX500Principal || X509.name(was.issuerX500Principal.name) == X509.name(now.issuerX500Principal.name)) "renewed" else "issuer" }

    private fun server(c: Context, store: Store, pkg: String, host: String): Map<String, Any?> {
        val k = store.one("SELECT * FROM cert WHERE host = ?", host) ?: return emptyMap()
        val trust = Trust.of(c, info(c, pkg).applicationInfo!!).of(host); val l = chain(k["chain"]); val mine = l.map(X509::pin)
        val code = looked[key(c, pkg)]?.pins
        return mapOf(
            "at" to k["at"], "port" to k["port"], "trusted" to k["trusted"], "why" to k["why"], "changed" to k["changed"], "moved" to moved(k), "was" to chain(k["was"]).firstOrNull()?.let(X509::show), "sent" to k["sent"], "chain" to l.map(X509::show),
            "pinned" to trust.pinned(), "pin" to (if (!trust.pinned()) null else mine.any { it in trust.pins }), "code" to (code?.let { p -> mine.any { it in p } }), "reads" to (Readable.of(c, pkg).let { it.first == "yes" && (trust.reads || pkg in Readable.browsers(c.packageManager)) }),
        )
    }

    /** One server when [host] is given, otherwise all of the app's. Answers how many worked. */
    private fun fetch(c: Context, store: Store, pkg: String, host: String?): Map<String, Any?> {
        val l = store.all("SELECT host FROM server WHERE pkg = ? ORDER BY last DESC LIMIT 300", pkg).map { it["host"] as String }.filter { host == null || it == host }
        if (l.isEmpty()) throw Cant("This app didn’t contact that server")
        Net.pick(c, true) ?: throw Cant("This phone is offline")
        if (host != null) { try { get(c, store, host) } catch (e: IOException) { throw Cant(why(e)) }; return mapOf("ok" to 1, "of" to 1) }
        val pool = Executors.newFixedThreadPool(6); val done = java.util.concurrent.atomic.AtomicInteger(); val ok = java.util.concurrent.atomic.AtomicInteger()
        l.forEach { h -> pool.execute { runCatching { get(c, store, h) }.onSuccess { ok.incrementAndGet() }; Live.tell("certs", mapOf("pkg" to pkg, "done" to done.incrementAndGet(), "of" to l.size)) } }
        pool.shutdown(); pool.awaitTermination(10, TimeUnit.MINUTES)
        return mapOf("ok" to ok.get(), "of" to l.size)
    }

    private fun why(e: IOException) = when (e) {
        is java.net.UnknownHostException -> "The server’s name can’t be found"
        is java.net.SocketTimeoutException, is java.net.ConnectException, is java.net.NoRouteToHostException -> "The server doesn’t answer"
        else -> "The server showed no certificate. It may not use TLS."
    }

    private fun get(c: Context, store: Store, host: String) {
        val port = store.one("SELECT port FROM flow WHERE (host = ? OR ip = ?) AND proto = 6 AND port IN (443, 8443, 853, 993, 995, 465, 5223, 5228, 8883) ORDER BY id DESC LIMIT 1", host, host)?.get("port") as Long? ?: 443L
        val net = Net.pick(c, true) ?: throw java.net.NoRouteToHostException()
        var last: IOException = java.net.UnknownHostException(host)
        for (ip in net.getAllByName(host).take(3)) {
            val (sent, type) = try { ask({ net.socketFactory.createSocket().apply { connect(InetSocketAddress(ip, port.toInt()), 8_000) } }, host, port.toInt()) } catch (e: IOException) { last = e; continue }
            val leaf = sent[0]; val now = System.currentTimeMillis()
            val full = runCatching { X509TrustManagerExtensions(system()).checkServerTrusted(sent.toTypedArray(), type, host) }.getOrNull()
            val bad = when {
                leaf.notAfter.time < now -> "It has expired"
                leaf.notBefore.time > now -> "It isn’t valid yet"
                !X509.covers(leaf, host) -> "It’s made out to another name"
                full == null && leaf.subjectX500Principal == leaf.issuerX500Principal -> "The server signed it itself"
                full == null -> "Android doesn’t know who issued it"
                else -> null
            }
            val all = sent + full.orEmpty().filter { x -> sent.none { it == x } }
            keep(store, host, port, all.take(12), sent.size, bad, now)
            return
        }
        throw last
    }

    private fun json(l: List<X509Certificate>) = JSONArray(l.map { Base64.getEncoder().encodeToString(it.encoded) }).toString()
    private fun keep(store: Store, host: String, port: Long, l: List<X509Certificate>, sent: Int, bad: String?, now: Long) = store.transact {
        val old = store.one("SELECT * FROM cert WHERE host = ?", host); val before = chain(old?.get("chain"))
        val other = before.isNotEmpty() && before[0] != l[0]
        store.put("cert", "host" to host, "port" to port, "first" to (old?.get("first") ?: now), "at" to now, "sent" to sent, "chain" to json(l), "trusted" to (bad == null), "why" to bad, "was" to (if (other) json(before.take(1)) else old?.get("was")), "changed" to (if (other) now else old?.get("changed")))
    }

    private class Seen : CertificateException("Seen")

    /** Starts a TLS handshake and notes the certificates the server sends. It always ends there, so nothing is ever sent over this connection. */
    internal fun ask(dial: () -> Socket, host: String, port: Int): Pair<List<X509Certificate>, String> {
        var got: Pair<List<X509Certificate>, String>? = null
        val look = object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<X509Certificate>, type: String) = throw Seen()
            override fun checkServerTrusted(chain: Array<X509Certificate>, type: String) { got = chain.take(12) to type; throw Seen() }
            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        }
        dial().use { raw ->
            raw.soTimeout = 10_000
            val s = SSLContext.getInstance("TLS").apply { init(null, arrayOf(look), null) }.socketFactory.createSocket(raw, host, port, true) as SSLSocket
            try { s.startHandshake() } catch (e: IOException) { if (got == null) throw e }
        }
        return got?.takeIf { it.first.isNotEmpty() } ?: throw IOException("No certificate")
    }

    /** Saves one or more certificates as text to Downloads. */
    private fun save(c: Context, name: String, pem: String): String {
        if (Inside.parse(pem.toByteArray()).isEmpty()) throw Cant("That isn’t a certificate")
        val file = name.replace(Regex("[^\\p{L}\\p{N} ._-]"), "_").trim('.', ' ').take(80).ifEmpty { "certificate" } + ".pem"
        val v = ContentValues().apply { put(MediaStore.Downloads.DISPLAY_NAME, file); put(MediaStore.Downloads.MIME_TYPE, "application/octet-stream"); put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS) }
        val uri = c.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, v) ?: throw Cant("Android didn’t allow the file")
        c.contentResolver.openOutputStream(uri)!!.use { it.write(pem.toByteArray()) }
        return file
    }
}
