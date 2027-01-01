package app.backchatter

import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.graphics.Bitmap
import androidx.core.graphics.drawable.toBitmap
import java.io.ByteArrayOutputStream
import java.security.MessageDigest

/** The permanent record of installed apps, and what changed in them. */
class Apps(private val context: Context, private val store: Store) {
    private val pm get() = context.packageManager

    /** Compares what is installed now with the record. Reading every package is slow, so it only happens when one changed. */
    fun refresh(now: Long = System.currentTimeMillis()) = synchronized(LOCK) {
        val changed = pm.getChangedPackages(seen)
        if (seen >= 0 && changed == null) return
        seen = changed?.sequenceNumber ?: 0
        val known = store.all("SELECT * FROM app").associateBy { it["pkg"] as String }
        @Suppress("DEPRECATION")
        save(pm.getInstalledPackages(PackageManager.GET_SIGNING_CERTIFICATES), known, known.isEmpty(), now)
    }

    private fun save(here: List<PackageInfo>, known: Map<String, Map<String, Any?>>, first: Boolean, now: Long) = store.transact {
        for (p in here) {
            val info = p.applicationInfo ?: continue
            val old = known[p.packageName]
            val signer = signer(p)
            val version = p.versionName ?: p.longVersionCode.toString()
            val installer = installer(p.packageName)
            val change = { kind: String, was: Any?, is_: Any? -> store.put("change", "pkg" to p.packageName, "at" to now, "kind" to kind, "was" to was, "now" to is_) }
            if (old == null) { if (!first) change("installed", null, version) } else {
                if (old["removed"] as? Long ?: 0L > 0L) change("installed", null, version)
                else if (old["code"] != p.longVersionCode) change("version", old["version"], version)
                if (old["signer"] != null && signer != null && old["signer"] != signer) change("signer", old["signer"], signer)
                if (old["installer"] != installer) change("installer", old["installer"], installer)
            }
            store.put(
                "app", "pkg" to p.packageName, "label" to pm.getApplicationLabel(info), "version" to version, "code" to p.longVersionCode,
                "signer" to signer, "installer" to installer, "sdk" to info.targetSdkVersion,
                "system" to (info.flags and ApplicationInfo.FLAG_SYSTEM != 0), "seen" to (old?.get("seen") ?: now), "removed" to 0,
            )
        }
        for (gone in known.keys - here.map { it.packageName }.toSet()) if (known[gone]?.get("removed") as? Long ?: 0L == 0L) {
            store.run("UPDATE app SET removed = ? WHERE pkg = ?", now, gone)
            store.put("change", "pkg" to gone, "at" to now, "kind" to "removed", "was" to known[gone]?.get("version"), "now" to null)
        }
    }

    private fun signer(p: PackageInfo): String? = p.signingInfo?.apkContentsSigners?.firstOrNull()?.toByteArray()?.let { b ->
        MessageDigest.getInstance("SHA-256").digest(b).joinToString(":") { "%02X".format(it) }
    }

    private fun installer(pkg: String): String? = runCatching { pm.getInstallSourceInfo(pkg).installingPackageName }.getOrNull()

    fun permissions(pkg: String): List<Map<String, Any?>> = runCatching {
        @Suppress("DEPRECATION") val p = pm.getPackageInfo(pkg, PackageManager.GET_PERMISSIONS)
        val names = p.requestedPermissions ?: return emptyList()
        names.indices.mapNotNull { i ->
            val d = runCatching { pm.getPermissionInfo(names[i], 0) }.getOrNull() ?: return@mapNotNull null
            if (d.protection != android.content.pm.PermissionInfo.PROTECTION_DANGEROUS) return@mapNotNull null
            mapOf("name" to names[i], "label" to d.loadLabel(pm).toString(), "granted" to ((p.requestedPermissionsFlags?.get(i) ?: 0) and PackageInfo.REQUESTED_PERMISSION_GRANTED != 0))
        }
    }.getOrDefault(emptyList())

    fun icon(pkg: String): ByteArray? = runCatching {
        ByteArrayOutputStream().also { pm.getApplicationIcon(pkg).toBitmap(96, 96).compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
    }.getOrNull()

    /** The app behind a user id. Android's own parts share ids, so they get one name. */
    fun owner(uid: Int): String = when {
        uid < 0 -> UNKNOWN
        uid < 10_000 -> ANDROID
        else -> pm.getPackagesForUid(uid)?.minOrNull() ?: UNKNOWN
    }

    companion object {
        private val LOCK = Any()
        private var seen = -1
        const val ANDROID = "android"
        const val UNKNOWN = ""
    }
}
