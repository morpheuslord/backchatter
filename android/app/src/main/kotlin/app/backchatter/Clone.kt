package app.backchatter

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.provider.Settings
import io.flutter.plugin.common.MethodCall
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean

/**
 * A copy of an app that installs beside the original, under a new package name, and is watched and read like any other
 * target. It signs with the same on-phone test key as a test copy and trusts the owner's certificate, so its traffic
 * opens. It starts with no data: Android won't move another app's private data into a differently signed copy without
 * root, and nothing here pretends otherwise. The data the clone makes as it's used can be saved and put back through a
 * small provider compiled into the clone that only Backchatter may read (see [CloneData]).
 */
object Clone {
    private val busy = AtomicBoolean()
    @Volatile private var doing: String? = null
    @Volatile private var stopped = false

    fun answer(c: Activity, store: Store, call: MethodCall): Any? {
        val pkg = call.argument<String>("pkg") ?: throw Cant("Pick an app first")
        return when (call.method) {
            "clone.state" -> state(c, store, pkg)
            "clone.make" -> { if (call.argument<Boolean>("may") != true) throw Cant("Confirm first that you may test this app"); if (Certs.playProtected(c, pkg) && call.argument<Boolean>("force") != true) throw Cant("Play protects this app, a clone won’t run"); make(c, store, pkg); state(c, store, pkg) }
            "clone.stop" -> { stopped = true; null }
            "clone.allow" -> { c.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.fromParts("package", c.packageName, null))); null }
            "clone.install" -> { install(c, store, pkg); null }
            "clone.uninstall" -> { val r = row(store, pkg) ?: throw Cant("There is no clone of this app"); c.startActivity(Intent(Intent.ACTION_DELETE, Uri.fromParts("package", r["clonePkg"] as String, null))); null }
            "clone.drop" -> { if (busy.get()) throw Cant("Stop it first"); drop(c, store, pkg); state(c, store, pkg) }
            "clone.browse" -> browse(c, store, pkg)
            "clone.save" -> save(c, store, pkg)
            "clone.restore" -> { restore(c, store, pkg, call.argument<String>("uri") ?: throw Cant("Pick a saved file first")); state(c, store, pkg) }
            else -> throw Cant("Unknown question")
        }
    }

    private fun home(c: Context) = File(c.noBackupFilesDir, "clones")
    private fun place(c: Context, pkg: String): File { if (!NAME.matches(pkg)) throw Cant("That app’s name isn’t valid"); return File(home(c), pkg) }
    private fun row(store: Store, pkg: String) = store.one("SELECT * FROM clone WHERE pkg = ?", pkg)
    private fun drop(c: Context, store: Store, pkg: String) { place(c, pkg).deleteRecursively(); store.run("DELETE FROM clone WHERE pkg = ?", pkg) }
    private fun installed(c: Context, pkg: String) = runCatching { c.packageManager.getApplicationInfo(pkg, 0) }.getOrNull() != null

    /**
     * Whether the app installed under [clonePkg] is really our clone: signed with the on-phone test key, and the one
     * Android hands the data authority to. Any app could take the package name or the authority first, so this runs
     * before every use of the installed clone (state, browse, save, restore) and nothing is touched when it fails.
     */
    private fun isMine(c: Context, clonePkg: String): Boolean = mine(
        TestCopy.isOne(c, clonePkg),
        @Suppress("DEPRECATION") runCatching { c.packageManager.resolveContentProvider(CloneData.authority(clonePkg), 0) }.getOrNull()?.packageName,
        clonePkg,
    )

    /** The pure rule, so it can be tested without Android: our clone only when signed with the test key AND the data authority resolves to it. */
    internal fun mine(signedWithTestKey: Boolean, providerOwner: String?, clonePkg: String) = signedWithTestKey && providerOwner == clonePkg

    /** Where the clone stands, read from what's installed so a step taken outside Backchatter still counts. */
    private fun state(c: Context, store: Store, pkg: String): Map<String, Any?> = synchronized(this) {
        var r = row(store, pkg)
        val clonePkg = r?.get("clonePkg") as String? ?: Remake.clonePackage(pkg)
        val there = installed(c, clonePkg)
        // Installed under the clone's name but not ours (wrong signer, or the data authority points elsewhere): an imposter.
        val taken = there && !busy.get() && !isMine(c, clonePkg)
        val on = there && !taken
        // The clone went away outside Backchatter: forget the built files once it was installed at least once. An imposter
        // squatting the name isn't "gone", so the record and built files are kept, not dropped.
        if (r != null && !busy.get()) {
            if (on && r["used"] != 1L) { store.run("UPDATE clone SET used = 1 WHERE pkg = ?", pkg); r = row(store, pkg)!! }
            if (on) File(place(c, pkg), "made").deleteRecursively()
            if (!there && r["used"] == 1L) { drop(c, store, pkg); r = null }
        }
        val built = r != null && apks(File(place(c, pkg), "made")).isNotEmpty()
        val stage = when { on -> "on"; taken -> "taken"; r == null -> "none"; built -> "made"; else -> "gone" }
        mapOf(
            "stage" to stage, "clonePkg" to clonePkg, "busy" to (busy.get() && doing == pkg),
            "label" to (r?.get("label") ?: runCatching { c.packageManager.run { getApplicationLabel(getApplicationInfo(pkg, 0)) } }.getOrNull()?.toString()),
            "version" to r?.get("version"), "at" to r?.get("at"), "allowed" to c.packageManager.canRequestPackageInstalls(),
            "why" to when { taken -> "Another app is installed under the clone’s name and isn’t signed with your test key, or doesn’t own its data. Backchatter won’t treat it as your clone."; stage == "none" -> cant(c, pkg); else -> null },
            "size" to if (r == null) 0L else place(c, pkg).walk().filter { it.isFile }.sumOf { it.length() },
            "play" to runCatching { Certs.playProtected(c, pkg) }.getOrDefault(false),
            "but" to if (stage != "gone" && stage != "taken") runCatching { doubts(c, pkg) }.getOrDefault(emptyList()) else emptyList(),
        )
    }

    /** Why there can't be a clone of this app. Null when there can. Nothing skips this. */
    private fun cant(c: Context, pkg: String): String? {
        if (!installed(c, pkg)) return "This app isn’t installed"
        if (pkg == c.packageName) return "Backchatter doesn’t clone itself"
        val a = c.packageManager.getApplicationInfo(pkg, 0)
        if (a.uid < 10_000) return "It’s part of Android itself"
        if (pkg.endsWith(Remake.CLONE) || TestCopy.isOne(c, pkg)) return "This already is a test copy"
        if (c.packageManager.getPackagesForUid(a.uid).orEmpty().size > 1) return "It shares its data with other apps of its maker, and Android refuses a copy beside them"
        return null
    }

    /** What will likely not work in the clone, found in the app's own code. */
    private fun doubts(c: Context, pkg: String): List<String> = Certs.look(c, pkg).let { i -> buildList {
        if ("pairip" in i.marks) add("The Play store protects this app against changes, so the clone will most likely not start.")
        if ("integrity" in i.marks) add("It can ask Google whether it was changed (Play Integrity), and may then refuse to work.")
        addAll(with(Certs) { i.obstacles() })
    } }

    private fun make(c: Context, store: Store, pkg: String) {
        cant(c, pkg)?.let { throw Cant(it) }
        if (!busy.compareAndSet(false, true)) throw Cant("A clone is being made already")
        stopped = false; doing = pkg
        val clonePkg = Remake.clonePackage(pkg)
        val dir = place(c, pkg); var done = false
        val run = Steps.begin(); Steps.trim(store, "clone", pkg)
        Steps.log(store, "clone", pkg, run, "ok", "Started", "Making a clone that installs beside the original. The code stays as it is; the package, its authorities and permissions are renamed so the two don’t clash.")
        try {
            @Suppress("DEPRECATION") val i = c.packageManager.getPackageInfo(pkg, PackageManager.GET_SIGNING_CERTIFICATES); val a = i.applicationInfo!!
            val from = Certs.files(a); val whole = from.sumOf { it.length() }
            dir.deleteRecursively()
            val made = File(dir, "made").apply { mkdirs() }
            val need = whole * 2 + 50_000_000
            if (dir.usableSpace < need) throw Cant("This needs ${need / 1_000_000} MB of free space while it’s being made")
            var n = 0L
            fun say(what: String) = Live.tell("clone", mapOf("pkg" to pkg, "part" to n.toDouble() / (whole * 2), "now" to what))
            fun go() { if (stopped) throw Cant("Stopped before it finished") }
            val own = HashSet<Int>(); val t = Trust.of(c, a, own = own)
            val clear = t.base.clear || t.domains.any { it.clear }
            val (key, cert) = TestCopy.testKey()
            val rename = Remake.Rename { Remake.rename(it, pkg, clonePkg) }
            from.forEachIndexed { k, f ->
                go(); say(if (k == 0) "Renaming and changing its network settings" else "Part ${k + 1} of ${from.size}")
                val raw = File(dir, "raw")
                try {
                    if (k == 0) {
                        Remake.base(f, from.drop(1), raw, clear, own.toList(), File(dir, "table"), { !stopped }, rename)
                        Steps.log(store, "clone", pkg, run, "ok", "Renamed", "Package renamed to $clonePkg. Its network settings accept Android’s, your added, and the app’s own ${own.size} certificate${if (own.size == 1) "" else "s"}.")
                    } else { Remake.split(f, raw, { !stopped }, rename); Steps.log(store, "clone", pkg, run, "read", "Copied", "Part ${k + 1} of ${from.size} renamed and copied.") }
                    n += f.length(); go(); say("Signing with your test key")
                    Remake.sign(raw, File(made, "$k.apk"), key, cert)
                    n += f.length()
                } finally { raw.delete() }
            }
            Steps.log(store, "clone", pkg, run, "ok", "Signed", "All ${from.size} part${if (from.size == 1) "" else "s"} signed with your test key, which stays in this phone.")
            @Suppress("DEPRECATION") if (c.packageManager.getPackageArchiveInfo(File(made, "0.apk").path, 0)?.packageName != clonePkg) throw Cant("Android can’t read the clone, so nothing was changed")
            go()
            store.put("clone", "pkg" to pkg, "clonePkg" to clonePkg, "label" to c.packageManager.getApplicationLabel(a), "at" to System.currentTimeMillis(), "version" to i.versionName, "used" to 0)
            done = true
            Steps.log(store, "clone", pkg, run, "ok", "Ready", "The clone is built. Install it beside the original, then pick it as a target to read its traffic. It starts with no data.")
        } catch (e: java.io.IOException) { Steps.log(store, "clone", pkg, run, "stop", "Failed", "The clone couldn’t be written: ${e.message?.take(120)}"); throw Cant("The clone couldn’t be written: ${e.message?.take(120)}") }
        catch (e: Cant) { Steps.log(store, "clone", pkg, run, "stop", "Stopped", e.message ?: "Stopped before it finished"); throw e }
        finally {
            if (!done) drop(c, store, pkg)
            busy.set(false); Live.tell("clone", mapOf("pkg" to pkg, "done" to true))
        }
    }

    private fun install(c: Activity, store: Store, pkg: String) {
        val r = row(store, pkg) ?: throw Cant("There is no clone of this app")
        val clonePkg = r["clonePkg"] as String
        if (installed(c, clonePkg)) throw Cant("The clone is already installed")
        if (!c.packageManager.canRequestPackageInstalls()) throw Cant("Allow Backchatter to install apps first")
        val files = apks(File(place(c, pkg), "made")).ifEmpty { throw Cant("The built files are gone. Make the clone again.") }
        if (!busy.compareAndSet(false, true)) throw Cant("Wait until it’s finished")
        doing = pkg
        val runId = Steps.begin()
        Steps.log(store, "clone", pkg, runId, "read", "Installing", "Handing the clone’s ${files.size} file${if (files.size == 1) "" else "s"} to Android. Android asks you before it installs.")
        try {
            val app = c.applicationContext; val pi = app.packageManager.packageInstaller
            pi.mySessions.forEach { s -> runCatching { pi.abandonSession(s.sessionId) } }
            val id = pi.createSession(PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
                setAppPackageName(clonePkg); setSize(files.sumOf { it.length() }); setInstallReason(PackageManager.INSTALL_REASON_USER); setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_REQUIRED)
            })
            var sent = false
            try { pi.openSession(id).use { s ->
                files.forEach { f -> Live.tell("clone", mapOf("pkg" to pkg, "now" to "Handing it to Android")); s.openWrite(f.name, 0, f.length()).use { o -> f.inputStream().use { it.copyTo(o, 1 shl 18) }; s.fsync(o) } }
                val action = "${app.packageName}.CLONED.$id"
                val hear = object : BroadcastReceiver() {
                    override fun onReceive(x: Context, it: Intent) {
                        val status = it.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
                        if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
                            @Suppress("DEPRECATION") val ask = if (Build.VERSION.SDK_INT >= 33) it.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java) else it.getParcelableExtra(Intent.EXTRA_INTENT)
                            runCatching { c.startActivity(ask!!) }.onFailure { runCatching { pi.abandonSession(id) } }
                            return
                        }
                        runCatching { app.unregisterReceiver(this) }
                        val reason = why(status, it.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE))
                        if (status == PackageInstaller.STATUS_SUCCESS) Steps.log(store, "clone", pkg, runId, "ok", "Installed", "Android installed the clone beside the original. Pick it as a target to read its traffic.")
                        else Steps.log(store, "clone", pkg, runId, "stop", "Not installed", reason)
                        Live.tell("clone", mapOf("pkg" to pkg, "done" to true, "ok" to (status == PackageInstaller.STATUS_SUCCESS), "why" to reason))
                    }
                }
                androidx.core.content.ContextCompat.registerReceiver(app, hear, IntentFilter(action), androidx.core.content.ContextCompat.RECEIVER_NOT_EXPORTED)
                try { s.commit(PendingIntent.getBroadcast(app, id, Intent(action).setPackage(app.packageName), PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_UPDATE_CURRENT).intentSender) } catch (e: Exception) { app.unregisterReceiver(hear); throw e }
                sent = true
            } } finally { if (!sent) runCatching { pi.abandonSession(id) } }
        } catch (e: java.io.IOException) { throw Cant("Android didn’t take the files: ${e.message?.take(120)}") } finally { busy.set(false) }
    }

    private fun why(status: Int, said: String?): String = when (status) {
        PackageInstaller.STATUS_FAILURE_ABORTED -> "Android’s question was closed, so nothing was installed"
        PackageInstaller.STATUS_FAILURE_BLOCKED -> "Android or Play Protect blocked it"
        PackageInstaller.STATUS_FAILURE_CONFLICT -> "A package of this name is already on the phone"
        PackageInstaller.STATUS_FAILURE_STORAGE -> "There isn’t enough free space"
        PackageInstaller.STATUS_FAILURE_INCOMPATIBLE -> "Android says it doesn’t fit this phone"
        PackageInstaller.STATUS_SUCCESS -> "Installed"
        else -> "Android refused the clone${said?.let { ": ${it.take(160)}" }.orEmpty()}"
    }

    // ---- the clone's own data, through its provider ----

    private fun data(c: Context, store: Store, pkg: String): Uri {
        val r = row(store, pkg) ?: throw Cant("There is no clone of this app")
        val clonePkg = r["clonePkg"] as String
        if (!installed(c, clonePkg)) throw Cant("Install the clone first")
        if (!isMine(c, clonePkg)) throw Cant("This isn’t your clone: the app under its name isn’t signed with your test key, or doesn’t own its data. Backchatter won’t touch it.")
        return Uri.parse("content://${CloneData.authority(clonePkg)}/${CloneData.PATH}")
    }

    /** Lists what's in the clone's own data, read through its provider, without copying it all out. */
    private fun browse(c: Context, store: Store, pkg: String): Map<String, Any?> {
        val uri = data(c, store, pkg)
        val items = runCatching { c.contentResolver.openInputStream(uri)?.use { CloneData.list(it) } }.getOrNull()
            ?: throw Cant("Backchatter couldn’t read the clone’s data. Its data provider may not be in this build yet.")
        return mapOf("items" to items.take(5000).map { mapOf("path" to it.path, "size" to it.size) }, "bytes" to items.sumOf { it.size })
    }

    /** Streams the clone's own data to a single file in Downloads that the owner keeps. */
    private fun save(c: Context, store: Store, pkg: String): String {
        val uri = data(c, store, pkg)
        val label = (row(store, pkg)?.get("label") as String? ?: pkg).replace(Regex("[^\\p{L}\\p{N} ._-]"), "").trim().take(50).ifEmpty { pkg }
        val name = "$label clone data ${java.text.SimpleDateFormat("yyyy-MM-dd HHmm", java.util.Locale.US).format(java.util.Date())}.zip"
        val v = ContentValues().apply { put(MediaStore.Downloads.DISPLAY_NAME, name); put(MediaStore.Downloads.MIME_TYPE, "application/zip"); put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS) }
        val out = c.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, v) ?: throw Cant("Android didn’t allow the file")
        try {
            val input = runCatching { c.contentResolver.openInputStream(uri) }.getOrNull() ?: throw Cant("Backchatter couldn’t read the clone’s data. Its data provider may not be in this build yet.")
            input.use { i -> c.contentResolver.openOutputStream(out)!!.use { o ->
                // Bound the copy at the same 2 GB CloneData uses, so a huge data set can't fill the disk or hang.
                var n = 0L; val b = ByteArray(1 shl 18)
                while (true) { val k = i.read(b); if (k < 0) break; n += k; if (n > CloneData.MAX_TOTAL) throw Cant("The clone’s data is larger than 2 GB, so it wasn’t saved"); o.write(b, 0, k) }
            } }
        } catch (e: Throwable) { c.contentResolver.delete(out, null, null); if (e is Cant) throw e else throw Cant("The clone’s data couldn’t be saved: ${e.message?.take(120)}") }
        return name
    }

    /** Puts a saved archive back into the clone, through its provider. The owner picks the file. */
    private fun restore(c: Context, store: Store, pkg: String, fileUri: String) {
        val uri = data(c, store, pkg)
        val from = runCatching { Uri.parse(fileUri) }.getOrNull() ?: throw Cant("That file can’t be read")
        val input = runCatching { c.contentResolver.openInputStream(from) }.getOrNull() ?: throw Cant("That file can’t be read")
        runCatching {
            input.use { i -> (c.contentResolver.openOutputStream(uri, "w") ?: throw Cant("no provider")).use { o -> i.copyTo(o, 1 shl 18) } }
        }.onFailure { if (it is Cant) throw Cant("Backchatter couldn’t write to the clone. Its data provider may not be in this build yet.") else throw Cant("The data couldn’t be put back: ${it.message?.take(120)}") }
        Steps.log(store, "clone", pkg, Steps.begin(), "ok", "Data put back", "A saved archive was written back into the clone.")
    }

    private fun apks(d: File) = d.listFiles().orEmpty().filter { it.name.endsWith(".apk") }.sortedBy { it.name.substringBefore('.').toIntOrNull() ?: 0 }
    private val NAME = Regex("[A-Za-z0-9_]+(\\.[A-Za-z0-9_]+)*")
}
