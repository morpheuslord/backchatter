package app.backchatter

import android.content.Context
import android.os.Build
import io.flutter.plugin.common.MethodCall
import java.io.File
import java.security.MessageDigest
import javax.security.auth.x500.X500Principal

/**
 * On a rooted phone only, puts Backchatter's certificate into the system trust store for a short session, so more
 * apps accept it without a test copy, then takes it out again. Everything here is opt-in and reversible: without
 * root the feature is hidden, and if any step fails it says so and changes nothing more than it can undo.
 *
 * None of this was run on a device here (there is no rooted phone), so treat the device behaviour as unverified.
 */
object Root {
    const val MINUTES = 15
    class Session(val pkg: String, val until: Long, val name: String)

    @Volatile var session: Session? = null
        private set
    private lateinit var store: Store

    /** True only when an `su` binary is present. A file check, so it never raises a root prompt by itself. */
    fun have(): Boolean = SU.any { runCatching { File(it).canExecute() }.getOrDefault(false) }

    @Synchronized fun start(c: Context, pkg: String) {
        if (!have()) throw Cant("This phone isn’t rooted")
        val can = Readable.of(c, pkg)
        kotlin.check(can.first != "never") { can.second }
        stop(c, "replaced")
        store = Store.of(c)
        val cert = Certificate.ca(c).certificate
        val name = fileName(cert.subjectX500Principal)
        val pem = "-----BEGIN CERTIFICATE-----\n" + android.util.Base64.encodeToString(cert.encoded, android.util.Base64.DEFAULT) + "-----END CERTIFICATE-----\n"
        val src = File(c.filesDir, "rootca.pem").apply { writeText(pem) }
        val out = su(installScript(Build.VERSION.SDK_INT, src.absolutePath, name))
        src.delete()
        if (!out.first) { runCatching { su(removeScript(Build.VERSION.SDK_INT, name)) }; throw Cant("Root install failed. Nothing was changed. ${out.second}".trim()) }
        val s = Session(pkg, System.currentTimeMillis() + MINUTES * 60_000L, name)
        session = s
        Steps.trim(store, "rootca", pkg)
        Steps.log(store, "rootca", pkg, s.until, "ok", "Certificate trusted", "The certificate is in the system store for up to $MINUTES minutes. More apps will accept it. It’s removed when you stop or the screen locks.")
        Live.changed()
    }

    @Synchronized fun stop(c: Context, why: String) {
        val s = session ?: return
        session = null
        val out = runCatching { su(removeScript(Build.VERSION.SDK_INT, s.name)) }.getOrNull()
        runCatching {
            if (out?.first == true) Steps.log(store, "rootca", s.pkg, s.until, "off", "Removed", "The certificate was taken out of the system store ($why).")
            else Steps.log(store, "rootca", s.pkg, s.until, "stop", "Check the store", "Tried to remove the certificate ($why) but the root step didn’t confirm. Reboot the phone to be sure it’s gone.")
        }
        Live.changed()
    }

    fun answer(a: MainActivity, call: MethodCall): Any? = when (call.method) {
        "root.have" -> have()
        "root.on" -> session != null
        "root.start" -> { start(a, call.argument("pkg")!!); null }
        "root.stop" -> { stop(a, "you stopped it"); null }
        else -> error("Unknown question ${call.method}")
    }

    /** Runs one script as root. Returns whether it succeeded and any message it printed. Bounded and never throwing on output. */
    private fun su(script: String): Pair<Boolean, String> = runCatching {
        val p = ProcessBuilder("su", "-c", script).redirectErrorStream(true).start()
        val buf = ByteArray(8192); var n = 0
        p.inputStream.use { while (n < buf.size) { val r = it.read(buf, n, buf.size - n); if (r < 0) break; n += r } }
        Pair(p.waitFor() == 0, String(buf, 0, n).trim())
    }.getOrElse { Pair(false, it.message ?: "Couldn’t run su") }

    // ---- pure path logic, so it can be checked without a device ----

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

    /** The script that adds the certificate for the session. On 14+ it overlays the store and binds it into each process. */
    fun installScript(sdk: Int, pem: String, name: String): String =
        if (sdk < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) """
            set -e
            mount -o rw,remount /system
            cp '$pem' '$SYSTEM/$name'
            chown root:root '$SYSTEM/$name'
            chmod 644 '$SYSTEM/$name'
            chcon u:object_r:system_file:s0 '$SYSTEM/$name' || true
            mount -o ro,remount /system || true
        """.trimIndent()
        else """
            set -e
            TMP=/data/local/tmp/bc-cacerts
            rm -rf "${'$'}TMP"; mkdir -p -m 751 "${'$'}TMP"
            cp $APEX/* "${'$'}TMP"/ 2>/dev/null || true
            cp '$pem' "${'$'}TMP/$name"
            chmod 644 "${'$'}TMP"/*
            mount -t tmpfs tmpfs $SYSTEM
            cp "${'$'}TMP"/* $SYSTEM/
            chown root:root $SYSTEM/*
            chmod 644 $SYSTEM/*
            chcon u:object_r:system_file:s0 $SYSTEM/* || true
            for pid in ${'$'}(ls /proc | grep -E '^[0-9]+${'$'}'); do
              nsenter --mount=/proc/${'$'}pid/ns/mnt -- /system/bin/mount --bind $SYSTEM $APEX 2>/dev/null || true
            done
            rm -rf "${'$'}TMP"
        """.trimIndent()

    /** The script that takes it out again. On 14+ it unbinds the overlay from each process and drops the tmpfs. */
    fun removeScript(sdk: Int, name: String): String =
        if (sdk < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) """
            set -e
            mount -o rw,remount /system
            rm -f '$SYSTEM/$name'
            mount -o ro,remount /system || true
        """.trimIndent()
        else """
            for pid in ${'$'}(ls /proc | grep -E '^[0-9]+${'$'}'); do
              nsenter --mount=/proc/${'$'}pid/ns/mnt -- /system/bin/umount $APEX 2>/dev/null || true
            done
            umount $SYSTEM 2>/dev/null || true
        """.trimIndent()

    private val SU = listOf("/system/bin/su", "/system/xbin/su", "/sbin/su", "/su/bin/su", "/debug_ramdisk/su", "/data/adb/su")
}
