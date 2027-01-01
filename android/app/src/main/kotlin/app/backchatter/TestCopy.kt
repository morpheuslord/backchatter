package app.backchatter

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import app.backchatter.Certs.obstacles
import io.flutter.plugin.common.MethodCall
import java.io.File
import java.math.BigInteger
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.cert.X509Certificate
import java.security.spec.ECGenParameterSpec
import java.util.Date
import java.util.concurrent.atomic.AtomicBoolean
import javax.security.auth.x500.X500Principal

/**
 * A copy of one app that accepts the owner's certificate, for testing an app they may test. The owner starts every step,
 * Android asks before it removes or installs anything, and private apps are refused. Only the network settings and the
 * signature differ from the original, and both can be seen from outside. The files stay in Backchatter's own storage.
 */
object TestCopy {
    private const val ALIAS = "backchatter.test"
    private val busy = AtomicBoolean()
    @Volatile private var doing: String? = null
    @Volatile private var stopped = false
    @Volatile private var mine: String? = null

    private fun keys() = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
    private fun cert(): X509Certificate? = keys().getCertificate(ALIAS) as? X509Certificate

    /** The test key lives in the phone's secure hardware and signs nothing but test copies. */
    private fun key(): Pair<PrivateKey, X509Certificate> {
        if (cert() == null) KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, "AndroidKeyStore").run {
            val now = System.currentTimeMillis()
            initialize(
                KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_SIGN).setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1")).setDigests(KeyProperties.DIGEST_SHA256)
                    .setCertificateSubject(X500Principal("CN=Backchatter test copy")).setCertificateSerialNumber(BigInteger.valueOf(now)).setCertificateNotBefore(Date(now - 86_400_000)).setCertificateNotAfter(Date(now + 10_000L * 86_400_000)).build(),
            )
            generateKeyPair()
        }
        return (keys().getKey(ALIAS, null) as PrivateKey) to cert()!!
    }

    /** The test key and its certificate, shared with the clone flow so both sign with the same on-phone key. */
    internal fun testKey() = key()

    /** What the signer of a test copy looks like in the app record. Null while there never was one. */
    fun signer(): String? = mine ?: runCatching { cert()?.let(X509::sha256) }.getOrNull()?.also { mine = it }

    private fun installed(c: Context, pkg: String): String? = runCatching { @Suppress("DEPRECATION") c.packageManager.getPackageInfo(pkg, PackageManager.GET_SIGNING_CERTIFICATES) }.getOrNull()?.signingInfo?.apkContentsSigners?.firstOrNull()?.let { X509.sha256(X509.of(it.toByteArray())) }
    fun isOne(c: Context, pkg: String) = signer().let { it != null && it == installed(c, pkg) }

    /** Why there can't be a test copy of this app. Null when there can. Nothing skips this. */
    fun cant(c: Context, pkg: String): String? {
        val (can, why) = Readable.of(c, pkg)
        if (can == "never") return why
        if (isOne(c, pkg)) return "This already is a test copy"
        if (can == "yes") return "This app already accepts your certificate, so it needs no copy"
        val a = c.packageManager.getApplicationInfo(pkg, 0)
        if (a.flags and ApplicationInfo.FLAG_SYSTEM != 0) return "It came with the phone, so it can’t be replaced"
        if (c.packageManager.getPackagesForUid(a.uid).orEmpty().size > 1) return "It shares its data with other apps of its maker, and Android refuses a copy beside them"
        return null
    }

    fun answer(c: Activity, store: Store, call: MethodCall): Any? {
        if (call.method == "copy.list") return list(c, store)
        val pkg = call.argument<String>("pkg") ?: throw Cant("Pick an app first")
        return when (call.method) {
            "copy.state" -> state(c, store, pkg)
            "copy.make" -> { if (call.argument<Boolean>("may") != true) throw Cant("Confirm first that you may test this app"); if (Certs.playProtected(c, pkg) && call.argument<Boolean>("force") != true) throw Cant("Play protects this app, a copy won’t run"); make(c, store, pkg); state(c, store, pkg) }
            "copy.stop" -> { stopped = true; null }
            "copy.uninstall" -> { if (row(store, pkg) == null && !isOne(c, pkg)) throw Cant("There is no test copy of this app"); c.startActivity(Intent(Intent.ACTION_DELETE, Uri.fromParts("package", pkg, null))); null }
            "copy.allow" -> { c.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.fromParts("package", c.packageName, null))); null }
            "copy.install" -> { install(c, store, pkg, original = false); null }
            "copy.original" -> { install(c, store, pkg, original = true); null }
            "copy.shop" -> { runCatching { c.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("market://details?id=$pkg"))) }.onFailure { c.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://play.google.com/store/apps/details?id=$pkg"))) }; null }
            "copy.drop" -> { if (busy.get()) throw Cant("Stop it first"); drop(c, store, pkg); state(c, store, pkg) }
            else -> throw Cant("Unknown question")
        }
    }

    private fun home(c: Context) = File(c.noBackupFilesDir, "copies")
    private fun place(c: Context, pkg: String): File { if (!NAME.matches(pkg)) throw Cant("That app’s name isn’t valid"); return File(home(c), pkg) }
    private fun row(store: Store, pkg: String) = store.one("SELECT * FROM testcopy WHERE pkg = ?", pkg)
    private fun drop(c: Context, store: Store, pkg: String) { clearKept(runCatching { place(c, pkg) }.getOrNull()); store.run("DELETE FROM testcopy WHERE pkg = ?", pkg) }
    /** Removes a copy's folder from Backchatter's own storage. Safe when the files are already gone, so it never throws. */
    internal fun clearKept(dir: File?) { runCatching { dir?.deleteRecursively() } }
    /** Free space a copy of this size needs while it's made: the original, a working copy and the signed copy, plus room to spare. */
    internal fun spaceNeeded(whole: Long) = whole * 3 + 50_000_000

    /** Every test copy and kept original on record, so the owner can reach and clear any, even one whose app is gone. */
    private fun list(c: Context, store: Store): List<Map<String, Any?>> = store.all("SELECT * FROM testcopy ORDER BY at DESC").map { r ->
        val pkg = r["pkg"] as String
        mapOf(
            "pkg" to pkg,
            "label" to (r["label"] ?: runCatching { c.packageManager.run { getApplicationLabel(getApplicationInfo(pkg, 0)) }.toString() }.getOrNull() ?: pkg),
            "on" to runCatching { isOne(c, pkg) }.getOrDefault(false),
            "installed" to runCatching { installed(c, pkg) != null }.getOrDefault(false),
            "kept" to runCatching { apks(File(place(c, pkg), "original")).isNotEmpty() }.getOrDefault(false),
            "version" to r["version"],
        )
    }
    /** Every kept part of an app in one folder, base first, in the order they were kept (0.apk, 1.apk, ...). For a split app this is base plus all splits, so a restore installs the whole set, not just the base. */
    internal fun apks(d: File) = d.listFiles().orEmpty().filter { it.name.endsWith(".apk") }.sortedBy { it.name.substringBefore('.').toIntOrNull() ?: 0 }

    /** Where this app stands. It's read from what is installed, so a step done outside Backchatter counts too. */
    private fun state(c: Context, store: Store, pkg: String): Map<String, Any?> = synchronized(this) {
        val now = installed(c, pkg); var r = row(store, pkg); val copy = now != null && now == signer(); var back = false
        if (r != null && !busy.get()) {
            if (copy && r["used"] != 1L) { store.run("UPDATE testcopy SET used = 1 WHERE pkg = ?", pkg); r = row(store, pkg)!! }
            // The copy's own files aren't needed once it's installed. The originals stay.
            if (copy) File(place(c, pkg), "made").deleteRecursively()
            // The original is back, from the store or from here.
            if (now != null && !copy && (r["used"] == 1L || now != r["signer"])) { back = now == r["signer"]; drop(c, store, pkg); r = null }
        }
        val stage = when { copy -> "on"; r == null -> if (now == null) "missing" else "none"; now != null -> "made"; r["used"] == 1L -> "away"; else -> "gone" }
        mapOf(
            "stage" to stage, "back" to back, "label" to (r?.get("label") ?: runCatching { c.packageManager.run { getApplicationLabel(getApplicationInfo(pkg, 0)) } }.getOrNull()?.toString()), "busy" to (busy.get() && doing == pkg),
            "why" to if (stage == "none") cant(c, pkg) else null, "kept" to (r != null && apks(File(place(c, pkg), "original")).isNotEmpty()), "size" to if (r == null) 0L else place(c, pkg).walk().filter { it.isFile }.sumOf { it.length() },
            "version" to r?.get("version"), "at" to r?.get("at"), "allowed" to c.packageManager.canRequestPackageInstalls(),
            "play" to runCatching { Certs.playProtected(c, pkg) }.getOrDefault(false),
            "but" to if (stage == "none" || stage == "made" || stage == "on") runCatching { doubts(c, pkg) }.getOrDefault(emptyList()) else emptyList(),
        )
    }

    /** What will likely not work in the copy, found in the app's own code. */
    private fun doubts(c: Context, pkg: String): List<String> = Certs.look(c, pkg).let { i -> buildList {
        if ("pairip" in i.marks) add("The Play store protects this app against changes, so the copy will most likely not start.")
        if ("integrity" in i.marks) add("It can ask Google whether it was changed (Play Integrity), and may then refuse to work.")
        addAll(i.obstacles())
    } }

    private fun make(c: Context, store: Store, pkg: String) {
        cant(c, pkg)?.let { throw Cant(it) }
        // Several copies may exist at once, each with its own kept original. Free space, checked below, is the only limit.
        if (!busy.compareAndSet(false, true)) throw Cant("A test copy is being made already")
        stopped = false; doing = pkg
        val dir = place(c, pkg); var done = false
        val run = Steps.begin(); Steps.trim(store, "copy", pkg)
        Steps.log(store, "copy", pkg, run, "ok", "Started", "Making a test copy. Only network settings and the signature change; the code stays as it is.")
        try {
            @Suppress("DEPRECATION") val i = c.packageManager.getPackageInfo(pkg, PackageManager.GET_SIGNING_CERTIFICATES); val a = i.applicationInfo!!
            val from = Certs.files(a); val whole = from.sumOf { it.length() }
            home(c).listFiles()?.filter { row(store, it.name) == null }?.forEach { it.deleteRecursively() }
            dir.deleteRecursively()
            val original = File(dir, "original").apply { mkdirs() }; val made = File(dir, "made").apply { mkdirs() }
            val need = spaceNeeded(whole)
            if (dir.usableSpace < need) throw Cant("This needs ${need / 1_000_000} MB of free space while it’s being made")
            var n = 0L
            fun say(what: String) = Live.tell("copy", mapOf("pkg" to pkg, "part" to n.toDouble() / (whole * 3), "now" to what))
            fun go() { if (stopped) throw Cant("Stopped before it finished") }
            val kept = from.mapIndexed { k, f ->
                File(original, "$k.apk").also { o -> say("Keeping the original"); f.inputStream().use { s -> o.outputStream().use { t -> val b = ByteArray(1 shl 18); while (true) { go(); val x = s.read(b); if (x < 0) break; t.write(b, 0, x); n += x; if (n shr 23 != (n - x) shr 23) say("Keeping the original") }; t.fd.sync() } } }
            }
            Steps.log(store, "copy", pkg, run, "read", "Kept", "The original’s ${kept.size} file${if (kept.size == 1) "" else "s"} copied into Backchatter, so it can be put back.")
            val own = HashSet<Int>(); val t = Trust.of(c, a, own = own)
            val clear = t.base.clear || t.domains.any { it.clear }
            val (key, cert) = key()
            kept.forEachIndexed { k, f ->
                go(); say(if (k == 0) "Changing its network settings" else "Part ${k + 1} of ${kept.size}")
                val raw = File(dir, "raw"); val goes = { !stopped }
                try {
                    if (k == 0) {
                        Remake.base(f, kept.drop(1), raw, clear, own.toList(), File(dir, "table"), goes)
                        Steps.log(store, "copy", pkg, run, "ok", "Network settings", "Rewritten to accept Android’s, your added, and the app’s own ${own.size} certificate${if (own.size == 1) "" else "s"}, pinning none${if (clear) ", plain connections kept" else ""}.")
                    } else { Remake.split(f, raw, goes); Steps.log(store, "copy", pkg, run, "read", "Copied", "Part ${k + 1} of ${kept.size} copied without its old signature.") }
                    n += f.length(); go(); say("Signing with your test key")
                    Remake.sign(raw, File(made, f.name), key, cert)
                    n += f.length()
                } finally { raw.delete() }
            }
            Steps.log(store, "copy", pkg, run, "ok", "Signed", "All ${kept.size} part${if (kept.size == 1) "" else "s"} signed with your test key, which stays in this phone.")
            @Suppress("DEPRECATION") if (c.packageManager.getPackageArchiveInfo(File(made, "0.apk").path, 0)?.packageName != pkg) throw Cant("Android can’t read the copy, so nothing was changed")
            go()
            store.put("testcopy", "pkg" to pkg, "label" to c.packageManager.getApplicationLabel(a), "at" to System.currentTimeMillis(), "version" to i.versionName, "signer" to installed(c, pkg), "used" to 0)
            done = true
            Steps.log(store, "copy", pkg, run, "ok", "Ready", "The copy is made. The original is still installed until you uninstall it.")
        } catch (e: java.io.IOException) { Steps.log(store, "copy", pkg, run, "stop", "Failed", "The copy couldn’t be written: ${e.message?.take(120)}"); throw Cant("The copy couldn’t be written: ${e.message?.take(120)}") }
        catch (e: Cant) { Steps.log(store, "copy", pkg, run, "stop", "Stopped", e.message ?: "Stopped before it finished"); throw e }
        finally {
            if (!done) drop(c, store, pkg)
            busy.set(false); Live.tell("copy", mapOf("pkg" to pkg, "done" to true))
        }
    }

    /** Hands all parts to Android in one go. Android then asks the owner. */
    private fun install(c: Activity, store: Store, pkg: String, original: Boolean) {
        val r = row(store, pkg) ?: throw Cant("There is no test copy of this app")
        if (installed(c, pkg) != null) throw Cant(if (original) "Uninstall the test copy first" else "Uninstall the original first")
        if (!c.packageManager.canRequestPackageInstalls()) throw Cant("Allow Backchatter to install apps first")
        val files = apks(File(place(c, pkg), if (original) "original" else "made")).ifEmpty { throw Cant("The files are gone. Get the app from its store.") }
        if (!busy.compareAndSet(false, true)) throw Cant("Wait until it’s finished")
        doing = pkg
        val run = Steps.begin()
        Steps.log(store, "copy", pkg, run, "read", "Installing", "Handing the ${if (original) "original" else "test copy"}’s ${files.size} file${if (files.size == 1) "" else "s"} to Android. Android asks you before it installs.")
        try {
            val app = c.applicationContext; val pi = app.packageManager.packageInstaller
            pi.mySessions.forEach { s -> runCatching { pi.abandonSession(s.sessionId) } }
            val id = pi.createSession(PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
                setAppPackageName(pkg); setSize(files.sumOf { it.length() }); setInstallReason(PackageManager.INSTALL_REASON_USER); setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_REQUIRED)
            })
            var sent = false
            try { pi.openSession(id).use { s ->
                files.forEach { f -> Live.tell("copy", mapOf("pkg" to pkg, "now" to "Handing it to Android")); s.openWrite(f.name, 0, f.length()).use { o -> f.inputStream().use { it.copyTo(o, 1 shl 18) }; s.fsync(o) } }
                val action = "${app.packageName}.INSTALLED.$id"
                val hear = object : BroadcastReceiver() {
                    override fun onReceive(x: Context, i: Intent) {
                        val status = i.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
                        if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
                            @Suppress("DEPRECATION") val ask = if (Build.VERSION.SDK_INT >= 33) i.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java) else i.getParcelableExtra(Intent.EXTRA_INTENT)
                            runCatching { c.startActivity(ask!!) }.onFailure { runCatching { pi.abandonSession(id) } }
                            return
                        }
                        runCatching { app.unregisterReceiver(this) }
                        if (status != PackageInstaller.STATUS_SUCCESS) android.util.Log.w("Backchatter", "Install status $status") // nosemgrep: kotlin-log-with-values (only a number)
                        val reason = why(status, i.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE), original)
                        if (status == PackageInstaller.STATUS_SUCCESS) Steps.log(store, "copy", pkg, run, "ok", "Installed", "Android installed the ${if (original) "original" else "test copy"}.")
                        else Steps.log(store, "copy", pkg, run, "stop", "Not installed", reason ?: "Android didn’t install it.")
                        Live.tell("copy", mapOf("pkg" to pkg, "done" to true, "ok" to (status == PackageInstaller.STATUS_SUCCESS), "why" to reason))
                    }
                }
                androidx.core.content.ContextCompat.registerReceiver(app, hear, IntentFilter(action), androidx.core.content.ContextCompat.RECEIVER_NOT_EXPORTED)
                try { s.commit(PendingIntent.getBroadcast(app, id, Intent(action).setPackage(app.packageName), PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_UPDATE_CURRENT).intentSender) } catch (e: Exception) { app.unregisterReceiver(hear); throw e }
                sent = true
            } } finally { if (!sent) runCatching { pi.abandonSession(id) } }
        } catch (e: java.io.IOException) { throw Cant("Android didn’t take the files: ${e.message?.take(120)}") } finally { busy.set(false) }
    }

    private fun why(status: Int, said: String?, original: Boolean): String? = when (status) {
        PackageInstaller.STATUS_SUCCESS -> null
        PackageInstaller.STATUS_FAILURE_ABORTED -> "Android’s question was closed, so nothing was installed"
        PackageInstaller.STATUS_FAILURE_BLOCKED -> "Android or Play Protect blocked it"
        PackageInstaller.STATUS_FAILURE_CONFLICT -> "Another app on the phone stands in the way, often one of the same maker"
        PackageInstaller.STATUS_FAILURE_STORAGE -> "There isn’t enough free space"
        PackageInstaller.STATUS_FAILURE_INCOMPATIBLE -> "Android says it doesn’t fit this phone"
        else -> if (original) "Android refused the files. Get the app from its store." else "Android refused the copy${said?.let { ": ${it.take(160)}" }.orEmpty()}"
    }

    private val NAME = Regex("[A-Za-z0-9_]+(\\.[A-Za-z0-9_]+)*")
}
