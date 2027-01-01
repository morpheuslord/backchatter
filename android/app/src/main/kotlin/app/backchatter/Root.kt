package app.backchatter

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.provider.Settings
import io.flutter.plugin.common.MethodCall
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import javax.security.auth.x500.X500Principal
import kotlin.concurrent.thread

/**
 * On a rooted phone only, puts Backchatter's certificate into the system trust store for a short session, so more
 * apps accept it without a test copy, then takes it out again. Everything here is opt-in and reversible: without
 * root the feature is hidden, and if any step fails it says so and changes nothing more than it can undo.
 *
 * While the certificate is in the system store EVERY app on the phone trusts it, not only the chosen target. That
 * is why the session is short, ends on its own (time limit and screen lock), and is cleaned up on the next app
 * start if the app was killed before it ended.
 *
 * None of this was run on a device here (there is no rooted phone), so treat the device behaviour as unverified.
 */
object Root {
    const val MINUTES = 15
    private const val SU_TIMEOUT_S = 25L    // a single su call can't hang longer than this
    private const val MAX_PASSES = 60       // bound on the unmount-until-empty loop
    private const val SAVED = "rootSession" // key in the "app" prefs for the active session
    private const val CAP = 1 shl 16        // most su output we keep

    class Session(val pkg: String, val until: Long, val name: String, val sdk: Int, val boot: Int)

    @Volatile var session: Session? = null
        private set
    private lateinit var store: Store
    @Volatile private var appCtx: Context? = null
    private val gate = AtomicBoolean(false) // serialises start/stop without holding a lock across su
    private val sched = Executors.newSingleThreadScheduledExecutor { r -> Thread(r, "root-expiry").apply { isDaemon = true } }
    private var expiry: ScheduledFuture<*>? = null
    private var screenOff: BroadcastReceiver? = null

    /** The first present `su` binary, or null. A file check, so it never raises a root prompt by itself. */
    private fun suPath(): String? = SU.firstOrNull { runCatching { File(it).canExecute() }.getOrDefault(false) }

    /** True only when an `su` binary is present. */
    fun have(): Boolean = suPath() != null

    fun start(c: Context, pkg: String) {
        if (!gate.compareAndSet(false, true)) throw Cant("A root step is already running")
        try {
            if (!have()) throw Cant("This phone isn’t rooted")
            val can = Readable.of(c, pkg)
            kotlin.check(can.first != "never") { can.second }
            store = Store.of(c)
            appCtx = c.applicationContext
            // Take out any session of OURS first, BEFORE the foreign scan below, so our own mounts aren't mistaken
            // for a foreign module's: on 14+ a second start while one of ours runs would otherwise refuse itself.
            // Confirm it's gone; if a leftover mount of ours can't be confirmed removed, stop and change nothing more.
            val removed = session?.let { removeSession(c, it, "replaced") }
            if (!clearedOwnSession(removed))
                throw Cant("A root session was already running and removing it isn’t confirmed, so nothing more was changed. ${removed!!.second} Reboot the phone to be sure, then try again.".trim())
            // Now refuse if a FOREIGN module already mounts certificates over the store. Done BEFORE the session is
            // saved and before any install work, and with NO rollback: our remove() unmounts everything on both
            // store folders, so it would tear down a mount we didn't make. If the scan itself didn't run (su refused
            // or timed out) we can't tell whose mounts are present, so stop rather than install or remove blind.
            val scan = su(foreignScan())
            if (!scanSucceeded(scan))
                throw Cant("Couldn’t check the system store for other certificate mounts, so nothing was changed. ${scan.second}".trim())
            if (foreignMountPresent(scan.second))
                throw Cant("Another app or module already mounts certificates over the system store. Remove it and reboot first, so this app doesn’t tear down a mount it didn’t make.")
            val sdk = Build.VERSION.SDK_INT
            val cert = Certificate.ca(c).certificate
            val name = fileName(cert.subjectX500Principal)
            val pem = "-----BEGIN CERTIFICATE-----\n" + android.util.Base64.encodeToString(cert.encoded, android.util.Base64.DEFAULT) + "-----END CERTIFICATE-----\n"
            val src = File(c.filesDir, "rootca.pem").apply { writeText(pem) }
            val s = Session(pkg, System.currentTimeMillis() + MINUTES * 60_000L, name, sdk, bootCount(c))
            persist(c, s)   // saved synchronously BEFORE the install, so a kill mid-install still cleans up on next start
            val out = install(sdk, src.absolutePath, name)
            src.delete()
            if (!out.first) {
                // roll back; keep the saved record unless removal is confirmed, so a later start can finish the job
                val undone = runCatching { remove(sdk, name) }.getOrElse { false to (it.message ?: "Couldn’t run su") }
                if (undone.first) clearPersist(c)
                throw Cant(failMessage(out.second, undone))
            }
            session = s
            schedule(s)
            armScreenOff(c)
            Steps.trim(store, "rootca", pkg)
            Steps.log(store, "rootca", pkg, s.until, "ok", "Certificate trusted", "The certificate is in the system store for up to $MINUTES minutes. While it is, every app on the phone trusts it, not only the target. It’s removed when you stop, the screen locks, or the time runs out.")
            Live.changed()
        } finally {
            gate.set(false)
        }
    }

    fun stop(c: Context, why: String) {
        // If another start/stop is already running it will finish the job, so return quietly rather than throw:
        // this is also called from the capture service and from our own timers, which must never be made to crash.
        if (!gate.compareAndSet(false, true)) return
        try {
            val s = session ?: return
            removeSession(c, s, why)
        } finally {
            gate.set(false)
        }
    }

    /** At app start: if a PREVIOUS (killed) process left a session open, take the certificate back out. A session
     *  running in THIS process must be left alone: onCreate runs on every activity recreation (e.g. the screen
     *  turning back on), and the saved record is present while a session is live too. */
    fun resume(c: Context) {
        val live = session != null || gate.get()
        val s = resumeLeftover(live, c.getSharedPreferences("app", Context.MODE_PRIVATE).getString(SAVED, null)) ?: return
        thread(isDaemon = true) {
            if (!gate.compareAndSet(false, true)) return@thread
            try {
                store = Store.of(c)
                appCtx = c.applicationContext
                // On 14+ our mounts are tmpfs/bind and don't survive a reboot. Only unmount when it's the same boot
                // as the install (ours may still be live); on a new or unknown boot, leave alone what may have
                // appeared since and just drop the record. On 12/13 the cert is a real /system file that outlives a
                // reboot, so always remove it.
                if (resumeShouldRemove(s.sdk, s.boot, bootCount(c))) removeSession(c, s, "the app restarted")
                else clearPersist(c)
            } finally {
                gate.set(false)
            }
        }
    }

    /** Takes the session's certificate out, logs the result, and keeps the saved state only if it isn't gone yet. */
    private fun removeSession(c: Context, s: Session, why: String): Pair<Boolean, String> {
        session = null
        cancelSchedule()
        disarmScreenOff(c)
        val out = runCatching { remove(s.sdk, s.name) }.getOrElse { false to (it.message ?: "Couldn’t run su") }
        runCatching {
            if (out.first) { clearPersist(c); Steps.log(store, "rootca", s.pkg, s.until, "off", "Removed", "The certificate was taken out of the system store ($why).") }
            else Steps.log(store, "rootca", s.pkg, s.until, "stop", "Check the store", "Tried to remove the certificate ($why) but it isn’t confirmed gone. ${out.second} Reboot the phone to be sure it’s gone.".trim())
        }
        Live.changed()
        return out
    }

    fun answer(a: MainActivity, call: MethodCall): Any? = when (call.method) {
        "root.have" -> have()
        "root.on" -> session != null
        "root.start" -> { start(a, call.argument("pkg")!!); null }
        "root.stop" -> { stop(a, "you stopped it"); null }
        else -> error("Unknown question ${call.method}")
    }

    // ---- session state on disk, so a killed app still cleans up ----

    // commit(), not apply(): the record must be on disk before the install runs, so a kill in between is recoverable.
    private fun persist(c: Context, s: Session) { c.getSharedPreferences("app", Context.MODE_PRIVATE).edit()
        .putString(SAVED, JSONObject(mapOf("pkg" to s.pkg, "until" to s.until, "name" to s.name, "sdk" to s.sdk, "boot" to s.boot)).toString()).commit() }

    private fun clearPersist(c: Context) = c.getSharedPreferences("app", Context.MODE_PRIVATE).edit().remove(SAVED).apply()

    /** The saved session to clean up, or null if there is none or it can't be read. Pure, so it can be checked without a device. */
    fun leftover(saved: String?): Session? = saved?.let {
        runCatching { val o = JSONObject(it); Session(o.getString("pkg"), o.getLong("until"), o.getString("name"), o.getInt("sdk"), o.optInt("boot", -1)) }.getOrNull()
    }

    /** The leftover to clean up at start, or null. When a session is live in THIS process, the saved record
     *  belongs to it, so leave it; only clean up a record no live session owns. Pure, checked without a device. */
    fun resumeLeftover(live: Boolean, saved: String?): Session? = if (live) null else leftover(saved)

    /** The system's boot counter, or -1 if it can't be read. It changes on every reboot, so comparing it tells a
     *  resume whether our (reboot-volatile) mounts from install time could still be live. Device-only. */
    private fun bootCount(c: Context): Int =
        runCatching { Settings.Global.getInt(c.contentResolver, Settings.Global.BOOT_COUNT, -1) }.getOrDefault(-1)

    /** At resume, whether to actually unmount/remove. On 14+ our mounts are tmpfs/bind and vanish on reboot, so
     *  only remove when the boot is unchanged and known (ours may still be live); on a new or unknown boot leave
     *  alone whatever may have appeared since and just drop the record. On 12/13 the cert is a real /system file
     *  that survives reboot, so always remove it. Pure, checked without a device. */
    fun resumeShouldRemove(sdk: Int, savedBoot: Int, currentBoot: Int): Boolean =
        if (sdk >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) savedBoot >= 0 && savedBoot == currentBoot else true

    /** After a failed install, be honest: only call it "nothing changed" when the rollback is confirmed. */
    fun failMessage(reason: String, removed: Pair<Boolean, String>): String =
        if (removed.first) "Root install failed. Nothing was changed. $reason".trim()
        else "Root install failed, and removing what it may have left isn’t confirmed. ${removed.second} Reboot the phone to be sure nothing was left in the store. $reason".trim()

    // ---- the session ends on its own, even when watching is off ----

    private fun schedule(s: Session) {
        expiry?.cancel(false)
        val delay = (s.until - System.currentTimeMillis()).coerceAtLeast(0)
        expiry = sched.schedule({ appCtx?.let { runCatching { stop(it, "the $MINUTES minutes were up") } } }, delay, TimeUnit.MILLISECONDS)
    }

    private fun cancelSchedule() { expiry?.cancel(false); expiry = null }

    private fun armScreenOff(c: Context) {
        disarmScreenOff(c)
        val app = c.applicationContext
        // onReceive runs on the main thread; removal can take many seconds, so only hand it to the background
        // executor here and return at once. Nothing long-running must run on the main thread.
        val r = object : BroadcastReceiver() { override fun onReceive(ctx: Context, i: Intent) { sched.execute { runCatching { stop(app, "the screen locked") } } } }
        app.registerReceiver(r, IntentFilter(Intent.ACTION_SCREEN_OFF))
        screenOff = r
    }

    private fun disarmScreenOff(c: Context) { screenOff?.let { runCatching { c.applicationContext.unregisterReceiver(it) } }; screenOff = null }

    // ---- running su, bounded and never hanging ----

    /** Runs one script as root by the full path `have()` found. Bounded in time and output; never throws. */
    private fun su(script: String): Pair<Boolean, String> = runCatching {
        val path = suPath() ?: return false to "This phone isn’t rooted"
        val p = ProcessBuilder(path, "-c", script).redirectErrorStream(true).start()
        val out = StringBuilder()
        val reader = thread(isDaemon = true) {
            runCatching {
                p.inputStream.bufferedReader().use { r ->
                    val buf = CharArray(8192)
                    while (true) { val n = r.read(buf); if (n < 0) break; if (out.length < CAP) out.append(buf, 0, minOf(n, CAP - out.length)) }
                }
            }
        }
        if (!p.waitFor(SU_TIMEOUT_S, TimeUnit.SECONDS)) { p.destroyForcibly(); reader.join(500); return false to "The root step took too long and was stopped." }
        reader.join(500)
        (p.exitValue() == 0) to out.toString().trim()
    }.getOrElse { false to (it.message ?: "Couldn’t run su") }

    // ---- install / remove, driven from Kotlin so the key decisions are pure and testable ----

    /** Puts the certificate in. On 14+ it copies the existing CAs into an overlay, refuses if that copy fell short, then mounts. */
    private fun install(sdk: Int, pem: String, name: String): Pair<Boolean, String> {
        // The foreign-mount refusal happens in start() before any install work, so by here no module mounts over
        // the store and anything we unwind on failure is our own.
        if (sdk < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) return su(installPre14(pem, name))
        val build = su(buildOverlay(pem, name))
        if (!build.first) { su(cleanupTmp()); return false to build.second }
        val before = num(build.second, "BEFORE")
        val after = num(build.second, "AFTER")
        if (!overlayHasAllCas(before, after)) { su(cleanupTmp()); return false to "The phone’s own certificates weren’t copied across, so nothing was mounted." }
        val mount = su(mountOverlay())
        if (!mount.first) { su(cleanupTmp()); return false to mount.second }
        return true to ""
    }

    /** Takes the certificate out again, and only reports success once it's verified gone. */
    private fun remove(sdk: Int, name: String): Pair<Boolean, String> {
        if (sdk < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val out = su(removePre14(name))
            if (!out.first) return out
            return verifyGone(SYSTEM, name)
        }
        var attempts = 0
        var remaining = Int.MAX_VALUE
        do {
            val pass = su(unmountPass())
            if (!pass.first) return false to pass.second
            remaining = num(pass.second, "REMAIN").coerceAtLeast(0)
            attempts++
        } while (keepUnmounting(remaining, attempts))
        if (remaining > 0) return false to "Some mounts are still in place after $attempts passes."
        return verifyGone(APEX, name)
    }

    private fun verifyGone(dir: String, name: String): Pair<Boolean, String> {
        val v = su(gone(dir, name))
        return v.first to if (v.first) "" else "The certificate is still in the store."
    }

    private fun num(out: String, key: String) = Regex("$key=(\\d+)").find(out)?.groupValues?.get(1)?.toIntOrNull() ?: -1

    // ---- pure decisions, checked without a device ----

    /** Keep unmounting while any mount is left and we haven't hit the bound. */
    fun keepUnmounting(remaining: Int, attempts: Int, max: Int = MAX_PASSES): Boolean = remaining > 0 && attempts < max

    /** The overlay build adds exactly one file, our certificate. So it is safe to mount only when it holds every
     *  existing system CA plus ours and nothing went missing: AFTER must be exactly BEFORE + 1. Merely AFTER >=
     *  BEFORE would pass a store that dropped a real CA and gained ours, hiding the loss. */
    fun overlayHasAllCas(existing: Int, overlay: Int): Boolean = existing > 0 && overlay == existing + 1

    /** A foreign certificate mount is already present on one of the store folders (not one we made). */
    fun foreignMountPresent(scan: String): Boolean = num(scan, "FOREIGN") > 0

    /** After taking out any session of ours at the top of start(), whether it's safe to go on to the foreign scan
     *  and install: only when there was none (null) or its removal is confirmed. A half-removed session of ours
     *  would otherwise show up in the scan as a "foreign" mount and refuse the start. Pure, checked without a device. */
    fun clearedOwnSession(removed: Pair<Boolean, String>?): Boolean = removed == null || removed.first

    /** Whether the foreign scan actually ran. A scan that didn't (su refused or timed out) tells us nothing about
     *  whose mounts are present, so start() must stop, never fall through to install or remove. Pure, no device. */
    fun scanSucceeded(scan: Pair<Boolean, String>): Boolean = scan.first

    // ---- pure path logic ----

    /** Android 14 moved the store into the Conscrypt apex, reached through a bind mount. Before that it was under /system. */
    const val APEX = "/apex/com.android.conscrypt/cacerts"
    const val SYSTEM = "/system/etc/security/cacerts"

    /** Where the trust store lives for this Android. */
    fun dir(sdk: Int) = if (sdk >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) APEX else SYSTEM

    /** The file name a certificate takes in the store: OpenSSL's old subject hash, then ".0". */
    fun fileName(subject: X500Principal) = hashName(subject) + ".0"

    /** OpenSSL X509_NAME_hash_old: the first four bytes of the MD5 of the encoded subject, little-endian, as 8 hex digits. */
    fun hashName(subject: X500Principal): String {
        val d = MessageDigest.getInstance("MD5").digest(subject.encoded)
        val n = (d[0].toLong() and 0xff) or ((d[1].toLong() and 0xff) shl 8) or ((d[2].toLong() and 0xff) shl 16) or ((d[3].toLong() and 0xff) shl 24)
        return "%08x".format(n)
    }

    // ---- the scripts ----

    /** Pre-14: the store is a normal directory under /system; remount rw, drop the file in, remount ro. */
    fun installPre14(pem: String, name: String) = """
        set -e
        mount -o rw,remount /system
        cp '$pem' '$SYSTEM/$name'
        chown root:root '$SYSTEM/$name'
        chmod 644 '$SYSTEM/$name'
        chcon u:object_r:system_file:s0 '$SYSTEM/$name' || true
        mount -o ro,remount /system || true
    """.trimIndent()

    fun removePre14(name: String) = """
        set -e
        mount -o rw,remount /system
        rm -f '$SYSTEM/$name'
        mount -o ro,remount /system || true
    """.trimIndent()

    /** 14+ step 1: build an overlay in tmp that holds the existing CAs plus ours, and report the counts. Mounts nothing. */
    fun buildOverlay(pem: String, name: String) = """
        set -e
        TMP=/data/local/tmp/bc-cacerts
        rm -rf "${'$'}TMP"; mkdir -p -m 751 "${'$'}TMP"
        BEFORE=${'$'}(ls -1 $APEX 2>/dev/null | wc -l)
        cp -f $APEX/* "${'$'}TMP"/ 2>/dev/null || true
        cp -f '$pem' "${'$'}TMP/$name"
        chmod 644 "${'$'}TMP"/* 2>/dev/null || true
        AFTER=${'$'}(ls -1 "${'$'}TMP" 2>/dev/null | wc -l)
        echo "BEFORE=${'$'}BEFORE"
        echo "AFTER=${'$'}AFTER"
    """.trimIndent()

    /** 14+ step 2: mount the overlay as tmpfs and bind it over the apex dir in each process's mount namespace. */
    fun mountOverlay() = """
        set -e
        TMP=/data/local/tmp/bc-cacerts
        mount -t tmpfs tmpfs $SYSTEM
        cp "${'$'}TMP"/* $SYSTEM/
        chown root:root $SYSTEM/* 2>/dev/null || true
        chmod 644 $SYSTEM/* 2>/dev/null || true
        chcon u:object_r:system_file:s0 $SYSTEM/* 2>/dev/null || true
        for pid in ${'$'}(ls /proc | grep -E '^[0-9]+${'$'}'); do
          nsenter --mount=/proc/${'$'}pid/ns/mnt -- /system/bin/mount --bind $SYSTEM $APEX 2>/dev/null || true
        done
        rm -rf "${'$'}TMP"
    """.trimIndent()

    fun cleanupTmp() = "rm -rf /data/local/tmp/bc-cacerts"

    /** Counts how many of the two store folders already carry a mount (a foreign cert module binds over them the
     *  same way we would). Run before installing; a non-zero count means refuse. */
    fun foreignScan() = """
        N=0
        if mount 2>/dev/null | grep -q ' $SYSTEM '; then N=${'$'}((N+1)); fi
        if mount 2>/dev/null | grep -q ' $APEX '; then N=${'$'}((N+1)); fi
        echo "FOREIGN=${'$'}N"
    """.trimIndent()

    /** 14+ removal, one pass: unbind the overlay in every namespace and drop one tmpfs layer, then count what's left. */
    fun unmountPass() = """
        for pid in ${'$'}(ls /proc | grep -E '^[0-9]+${'$'}'); do
          nsenter --mount=/proc/${'$'}pid/ns/mnt -- /system/bin/umount $APEX 2>/dev/null || true
        done
        umount $SYSTEM 2>/dev/null || true
        N=0
        for pid in ${'$'}(ls /proc | grep -E '^[0-9]+${'$'}'); do
          if nsenter --mount=/proc/${'$'}pid/ns/mnt -- /system/bin/mount 2>/dev/null | grep -q ' $APEX '; then N=${'$'}((N+1)); fi
        done
        M=${'$'}(mount 2>/dev/null | grep -c ' $SYSTEM ')
        echo "REMAIN=${'$'}((N+M))"
    """.trimIndent()

    /** Exits 0 only when the certificate file is absent from the store. */
    fun gone(dir: String, name: String) = """
        if [ -e '$dir/$name' ]; then echo present; exit 1; fi
        echo gone
    """.trimIndent()

    private val SU = listOf("/system/bin/su", "/system/xbin/su", "/sbin/su", "/su/bin/su", "/debug_ramdisk/su", "/data/adb/su")
}
