package app.backchatter

import android.content.ContentValues
import android.content.Context
import android.os.Environment
import android.provider.MediaStore
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import app.backchatter.engine.Ca
import app.backchatter.engine.Exchange
import app.backchatter.engine.Http
import app.backchatter.engine.Interceptor
import app.backchatter.engine.Secrets
import app.backchatter.engine.Sink
import java.io.ByteArrayInputStream
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.security.spec.ECGenParameterSpec

/** The phone's own certificate. It lasts 7 days, and its key can't leave the secure hardware. */
object Certificate {
    private const val ALIAS = "backchatter.ca"
    private fun prefs(c: Context) = c.getSharedPreferences("ca", Context.MODE_PRIVATE)

    /** The stored authority, even past its end, so a screen can show that it expired. */
    private fun stored(c: Context): X509Certificate? = prefs(c).getString("cert", null)
        ?.let { CertificateFactory.getInstance("X.509").generateCertificate(ByteArrayInputStream(Base64.decode(it, Base64.NO_WRAP))) as X509Certificate }

    fun current(c: Context): X509Certificate? = stored(c)?.takeIf { it.notAfter.time > System.currentTimeMillis() }

    private fun store() = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }

    fun ca(c: Context): Ca {
        val cert = current(c)
        val key = store().getKey(ALIAS, null) as? java.security.PrivateKey
        if (cert != null && key != null) return Ca(key, cert)
        val pair: KeyPair = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, "AndroidKeyStore").run {
            initialize(KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_SIGN).setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1")).setDigests(KeyProperties.DIGEST_SHA256).build())
            generateKeyPair()
        }
        val made = Ca.create(pair)
        prefs(c).edit().putString("cert", Base64.encodeToString(made.encoded, Base64.NO_WRAP)).apply()
        return Ca(pair.private, made)
    }

    /** True when the owner has added it in Android's settings. */
    fun installed(c: Context): Boolean {
        val mine = current(c) ?: return false
        return others().any { it == mine }
    }

    /** Every certificate someone added to this phone by hand. */
    fun others(): List<X509Certificate> = KeyStore.getInstance("AndroidCAStore").run { load(null); aliases().toList().filter { it.startsWith("user:") }.mapNotNull { getCertificate(it) as? X509Certificate } }

    fun status(c: Context): Map<String, Any?> = stored(c).let { mapOf("made" to (it != null), "until" to it?.notAfter?.time, "sha" to it?.let { c -> java.security.MessageDigest.getInstance("SHA-256").digest(c.encoded).joinToString(":") { b -> "%02X".format(b) } }, "installed" to installed(c)) }

    /** Saves the public part to Downloads, where Android's settings can pick it. */
    fun save(c: Context): String {
        val cert = ca(c).certificate
        val name = "Backchatter certificate ${java.text.SimpleDateFormat("yyyy-MM-dd HHmm", java.util.Locale.US).format(java.util.Date())}.crt"
        val v = ContentValues().apply { put(MediaStore.Downloads.DISPLAY_NAME, name); put(MediaStore.Downloads.MIME_TYPE, "application/x-x509-ca-cert"); put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS) }
        val uri = c.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, v) ?: error("Android didn’t allow the file")
        val pem = "-----BEGIN CERTIFICATE-----\n" + Base64.encodeToString(cert.encoded, Base64.DEFAULT) + "-----END CERTIFICATE-----\n"
        c.contentResolver.openOutputStream(uri)!!.use { it.write(pem.toByteArray()) }
        return name
    }

    /** Makes the installed copy useless at once, also before it is removed from the settings. */
    fun destroy(c: Context) { Decrypt.stop(c, "certificate deleted"); runCatching { store().deleteEntry(ALIAS) }; prefs(c).edit().clear().apply() }

    /** Throws the old authority away and makes a new one, saved to Downloads. The owner installs the new one. */
    fun renew(c: Context): String { destroy(c); return save(c) }
}

/** Reads one chosen app for at most 15 minutes, or until the screen locks. */
object Decrypt : Sink {
    const val MINUTES = 15
    class Session(val pkg: String, val uid: Int, val until: Long, val proxy: Interceptor) { val start = System.currentTimeMillis(); val run = start }

    @Volatile var session: Session? = null
        private set
    private lateinit var store: Store

    @Synchronized fun start(c: Context, pkg: String) {
        val can = Readable.of(c, pkg)
        check(can.first != "never") { can.second }
        ToBurp.stop(c, "decryption started")
        stop(c, "replaced")
        Readable.forget()
        c.getSharedPreferences("app", Context.MODE_PRIVATE).edit().remove("decryptVerdict").remove("decryptEnd").apply()
        store = Store.of(c)
        val uid = c.packageManager.getPackageUid(pkg, 0)
        val s = Session(pkg, uid, System.currentTimeMillis() + MINUTES * 60_000L, Interceptor(Certificate.ca(c), this, { it == uid && Readable.may(c, uid) }, never = Readable::closed))
        session = s
        store.running()?.let { store.put("mark", "capture" to it["id"], "at" to System.currentTimeMillis(), "label" to "Decryption on") }
        Steps.trim(store, "decrypt", pkg)
        Steps.log(store, "decrypt", pkg, s.run, "ok", "Started", "Decryption is on. Open and use the app so it makes connections.")
        if (!Certificate.installed(c)) Steps.log(store, "decrypt", pkg, s.run, "wait", "Certificate not installed", "The Backchatter certificate isn’t installed on this phone, so apps can’t accept it and little will be read. Install it first.")
    }

    @Synchronized fun stop(c: Context, why: String) {
        val s = session ?: return
        session = null
        s.proxy.close()
        val prefs = c.getSharedPreferences("app", Context.MODE_PRIVATE)
        prefs.edit().putString("decryptEnd", why).putString("decryptPkg", s.pkg).apply()
        runCatching {
            val v = verdict(c, store, s.pkg, s.run, s.start)
            Steps.log(store, "decrypt", s.pkg, s.run, v["job"] as String, "Verdict", "${v["title"]} ${v["detail"]}")
            prefs.edit().putString("decryptVerdict", org.json.JSONObject(v).toString()).apply()
        }
        Live.changed()
    }

    /**
     * One plain answer at the end of an attempt, in the three cases the owner can tell apart: the app refused the
     * certificate (expected, not a fault), Backchatter could not finish a step (a real failure), or a step is still
     * missing (nothing was driven through it). Flutter apps keep their traffic closed even in a copy, and this says so.
     */
    fun verdict(c: Context, store: Store, pkg: String, run: Long, start: Long): Map<String, Any?> {
        val read = (store.one("SELECT COUNT(*) AS n FROM http WHERE pkg = ? AND at >= ? AND method != ''", pkg, start)?.get("n") as Long? ?: 0)
        val leak = (store.one("SELECT COUNT(*) AS n FROM personal WHERE pkg = ? AND at >= ?", pkg, start)?.get("n") as Long? ?: 0)
        val refusedApp = (store.one("SELECT COUNT(*) AS n FROM http WHERE pkg = ? AND at >= ? AND method = '' AND note LIKE '%accept the certificate%'", pkg, start)?.get("n") as Long? ?: 0)
        val refusedOther = (store.one("SELECT COUNT(*) AS n FROM http WHERE pkg = ? AND at >= ? AND method = '' AND note NOT LIKE '%accept the certificate%'", pkg, start)?.get("n") as Long? ?: 0)
        val marks = runCatching { Certs.look(c, pkg).marks }.getOrDefault(emptySet())
        val flutter = "flutter" in marks
        val native = marks.any { it in Inside.NATIVE_PIN }
        val copy = TestCopy.isOne(c, pkg)
        return verdictOf(read, leak, refusedApp, refusedOther, flutter, native, copy)
    }

    /**
     * The pure decision, so it can be checked on its own: which case this attempt fell into, and whether to suggest a
     * test copy. [native] means the app pins its certificates in its own native code (Flutter, or another .so), where a
     * test copy is unlikely to help; [flutter] is the Flutter kind of that, which has its own plain explanation. Only
     * apps that are not native-pinned get the test-copy suggestion, since for them a copy (a user cert) can accept it.
     */
    internal fun verdictOf(read: Long, leak: Long, refusedApp: Long, refusedOther: Long, flutter: Boolean, native: Boolean, copy: Boolean): Map<String, Any?> = when {
        read > 0 -> mapOf("job" to "read", "title" to "Decryption worked.", "detail" to "$read request${if (read == 1L) " was" else "s were"} read${if (leak > 0) ", $leak with personal data" else ""}.")
        refusedApp == 0L && refusedOther == 0L -> mapOf(
            "job" to "wait", "title" to "No traffic was seen.",
            "detail" to when {
                native -> "Nothing was driven through. Open and use the app while decryption is on, though it pins its certificates in its own code and may keep its traffic closed."
                !copy -> "Nothing was driven through. Install the test copy, then open and use it while decryption is on."
                else -> "Nothing was driven through. Open the test copy and use it while decryption is on."
            },
        )
        flutter -> mapOf("job" to "wait", "title" to "The app kept its traffic closed.", "detail" to "It is built with Flutter, which ignores added certificates, so even a test copy stays closed here. This is expected, not a fault in Backchatter.")
        native -> mapOf("job" to "wait", "title" to "The app refused your certificate.", "detail" to "It closed $refusedApp connection${if (refusedApp == 1L) "" else "s"} rather than accept it. It pins its certificates in its own code, so a test copy is unlikely to help, and re-signing it may stop it from running. This is the app’s doing, not a fault in Backchatter.")
        refusedApp > 0 -> mapOf("job" to "wait", "title" to "The app refused your certificate.", "detail" to "It closed $refusedApp connection${if (refusedApp == 1L) "" else "s"} rather than accept it${if (!copy) ". A test copy accepts it unless the app pins its keys." else ", likely because it pins its keys. This is the app’s doing, not a fault in Backchatter."}")
        else -> mapOf("job" to "stop", "title" to "Connections could not be read.", "detail" to "$refusedOther connection${if (refusedOther == 1L) "" else "s"} could not be set up. Check that the server answers and the copy is installed.")
    }

    private val owners = HashMap<Int, String>()
    private fun pkg(uid: Int) = session?.takeIf { it.uid == uid }?.pkg?.also { owners[uid] = it } ?: owners[uid] ?: ""

    override fun started(e: Exchange) { Live.tell("held") }

    override fun finished(e: Exchange) {
        val r = e.response
        val type = r?.get("Content-Type")?.substringBefore(';')?.trim()
        val asked = text(e.request["Content-Type"], e.request["Content-Encoding"], e.requestBody)
        val app = pkg(e.uid)
        store.transact {
            store.put(
                "http", "id" to e.id, "at" to e.at, "pkg" to app, "host" to e.host, "port" to e.port, "secure" to e.secure, "method" to e.request.method, "path" to e.request.path,
                "status" to (r?.status ?: 0), "type" to type, "up" to e.requestSize, "down" to e.responseSize, "ms" to e.ms, "note" to e.note,
                "qh" to e.request.toString(), "qb" to e.requestBody, "rh" to r?.toString(), "rb" to e.responseBody,
            )
            // Only what leaves the phone counts as given away.
            var leaked = 0
            for (f in Secrets.personal(java.net.URLDecoder.decode(e.request.path.replace("%(?![0-9a-fA-F]{2})".toRegex(), "%25"), "UTF-8"), "address") + Secrets.personal(asked, "contents") + Secrets.personal(e.request.toString().substringAfter("\r\n"), "headers")) {
                store.put("personal", "http" to e.id, "at" to e.at, "pkg" to app, "host" to e.host, "kind" to f.kind, "value" to f.value, "place" to f.where); leaked++
            }
            session?.takeIf { it.uid == e.uid }?.let { s ->
                if (leaked > 0) Steps.log(store, "decrypt", app, s.run, "leak", "Personal data", "${e.request.method} ${e.host} sent $leaked piece${if (leaked == 1) "" else "s"} of personal data.")
                else Steps.log(store, "decrypt", app, s.run, "read", "Read", "${e.request.method} ${e.host} read, ${r?.status ?: 0}.")
            }
        }
        Live.tell("http")
    }

    override fun refused(uid: Int, host: String, why: String) {
        val app = pkg(uid)
        store.put("http", "id" to System.nanoTime(), "at" to System.currentTimeMillis(), "pkg" to app, "host" to host, "port" to 443, "secure" to 1, "method" to "", "path" to "", "status" to 0, "note" to why, "qh" to "", "up" to 0, "down" to 0, "ms" to 0)
        session?.takeIf { it.uid == uid }?.let { s -> Steps.log(store, "decrypt", app, s.run, "stop", "Refused", "$host — $why.") }
        Live.tell("http")
    }

    fun text(type: String?, encoding: String?, b: ByteArray, most: Int = 2_000_000): String {
        val p = Http.plain(b, encoding, most)
        return if (Http.texty(type, p)) String(p, Charsets.UTF_8) else ""
    }

    /** Everything about one request, with passwords and session tokens hidden. */
    fun show(store: Store, id: Long): Map<String, Any?>? {
        val r = store.one("SELECT * FROM http WHERE id = ?", id) ?: return null
        fun body(head: String?, b: Any?): Map<String, Any?> {
            val bytes = b as? ByteArray ?: ByteArray(0)
            val h = app.backchatter.engine.Head.parse(head.orEmpty())
            val plain = Http.plain(bytes, h["Content-Encoding"])
            val ok = Http.texty(h["Content-Type"], plain)
            return mapOf("text" to if (ok) Secrets.hide(String(plain, Charsets.UTF_8)).first else null, "bytes" to if (ok) null else plain.copyOf(minOf(plain.size, 400_000)), "size" to plain.size)
        }
        return (r - listOf("qb", "rb", "qh", "rh")) + mapOf(
            "qh" to Secrets.hide(r["qh"] as String? ?: "").first, "rh" to Secrets.hide(r["rh"] as String? ?: "").first,
            "q" to body(r["qh"] as String?, r["qb"]), "r" to body(r["rh"] as String?, r["rb"]),
            "personal" to store.all("SELECT kind, value, place FROM personal WHERE http = ?", id),
        )
    }

    private fun raw(r: Map<String, Any?>) = (r["qh"] as String + "\r\n").toByteArray(Charsets.ISO_8859_1) + (r["qb"] as? ByteArray ?: ByteArray(0))

    /** The request as text that can be edited. */
    fun editable(store: Store, id: Long): String? = store.one("SELECT qh, qb FROM http WHERE id = ?", id)?.let { Secrets.hide(String(raw(it), Charsets.ISO_8859_1)).first }

    fun resend(c: Context, store: Store, id: Long, text: String): Long {
        val r = store.one("SELECT * FROM http WHERE id = ?", id) ?: error("That request is gone")
        val kept = Secrets.hide(String(raw(r), Charsets.ISO_8859_1)).second
        this.store = store
        val p = session?.proxy ?: Interceptor(Certificate.ca(c), this, { false }).also { it.close() }
        val uid = runCatching { c.packageManager.getPackageUid(r["pkg"] as String, 0) }.getOrDefault(-1)
        owners[uid] = r["pkg"] as String
        return p.send(Secrets.restore(text, kept).toByteArray(Charsets.ISO_8859_1), r["secure"] == 1L, r["host"] as String, (r["port"] as Long).toInt(), uid).id
    }

    fun waiting() = session?.proxy?.held?.values.orEmpty().sortedBy { it.id }.map {
        mapOf("id" to it.id, "at" to it.exchange.at, "response" to it.response, "host" to it.exchange.host, "first" to it.text.substringBefore("\r\n"), "text" to Secrets.hide(it.text).first)
    }

    /** Lets a held message go: as it was, as [text], or not at all. */
    fun release(id: Long, text: String?, drop: Boolean) {
        val h = session?.proxy?.held?.get(id) ?: return
        h.answer.complete(if (drop) null else if (text == null) h.text.toByteArray(Charsets.ISO_8859_1) else Secrets.restore(text, Secrets.hide(h.text).second).toByteArray(Charsets.ISO_8859_1))
    }
}
