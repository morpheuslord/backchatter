package app.backchatter

import android.app.KeyguardManager
import android.app.admin.DevicePolicyManager
import android.content.ComponentName
import android.content.Context
import android.net.ConnectivityManager
import android.os.Build
import android.provider.Settings
import java.security.KeyStore
import java.time.LocalDate
import java.time.temporal.ChronoUnit

/** Phone settings a normal app can read. Each answers with a state (ok, wait, stop), what was found, and where to change it. */
class Checkup(private val c: Context, private val store: Store, private val each: (List<Map<String, Any?>>) -> Unit = {}) {
    private val sofar = ArrayList<Map<String, Any?>>()
    fun run(): List<Map<String, Any?>> = listOfNotNull(
        check("patch", "Security update") {
            val days = ChronoUnit.DAYS.between(LocalDate.parse(Build.VERSION.SECURITY_PATCH), LocalDate.now())
            Triple(if (days > 180) "stop" else if (days > 90) "wait" else "ok", Build.VERSION.SECURITY_PATCH, Settings.ACTION_DEVICE_INFO_SETTINGS)
        },
        check("lock", "Screen lock") {
            val on = c.getSystemService(KeyguardManager::class.java).isDeviceSecure
            Triple(if (on) "ok" else "stop", if (on) "On" else "Anyone who picks up the phone can open it", Settings.ACTION_SECURITY_SETTINGS)
        },
        check("ca", "Added certificates") {
            val ks = KeyStore.getInstance("AndroidCAStore").apply { load(null) }
            val own = ks.aliases().toList().filter { it.startsWith("user:") }
            Triple(if (own.isEmpty()) "ok" else "wait", if (own.isEmpty()) "None" else "${own.size}. Whoever holds the key can read some of your traffic.", Settings.ACTION_SECURITY_SETTINGS)
        },
        check("acc", "Accessibility access") { named(secure(Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES), "can read and tap everything on the screen", Settings.ACTION_ACCESSIBILITY_SETTINGS) },
        check("notif", "Notification access") { named(secure("enabled_notification_listeners"), "can read every notification, login codes included", Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS) },
        check("admin", "Device admin apps") {
            val a = c.getSystemService(DevicePolicyManager::class.java).activeAdmins.orEmpty().map { it.packageName }
            Triple(if (a.isEmpty()) "ok" else "wait", if (a.isEmpty()) "None" else labels(a), Settings.ACTION_SECURITY_SETTINGS)
        },
        check("side", "Apps from outside a store") {
            val a = store.all("SELECT pkg FROM app WHERE system = 0 AND removed = 0 AND pkg != ? AND (installer IS NULL OR installer NOT IN ($STORES))", c.packageName).map { it["pkg"] as String }
            Triple(if (a.isEmpty()) "ok" else "wait", if (a.isEmpty()) "None" else labels(a), Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES)
        },
        check("old", "Apps built for an old Android") {
            val a = store.all("SELECT pkg FROM app WHERE system = 0 AND removed = 0 AND sdk < 29").map { it["pkg"] as String }
            Triple(if (a.isEmpty()) "ok" else "wait", if (a.isEmpty()) "None" else labels(a), Settings.ACTION_APPLICATION_SETTINGS)
        },
        check("dns", "Private DNS") {
            val cm = c.getSystemService(ConnectivityManager::class.java)
            val on = cm.getLinkProperties(cm.activeNetwork)?.isPrivateDnsActive == true || global("private_dns_mode") == "hostname"
            Triple(if (on) "ok" else "wait", if (on) "On" else "The network can see which names you look up", Settings.ACTION_WIRELESS_SETTINGS)
        },
        check("dev", "Developer options") {
            val on = global(Settings.Global.DEVELOPMENT_SETTINGS_ENABLED) == "1"
            Triple(if (on) "wait" else "ok", if (on) "On" else "Off", Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS)
        },
        check("usb", "USB debugging") {
            val on = global(Settings.Global.ADB_ENABLED) == "1"
            Triple(if (on) "stop" else "ok", if (on) "A computer can control this phone" else "Off", Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS)
        },
    )

    /** A check that Android doesn't answer says so. It never counts as fine. */
    private fun check(id: String, name: String, look: () -> Triple<String, String, String>): Map<String, Any?> {
        val r = runCatching(look).getOrNull()
        return mapOf("id" to id, "name" to name, "state" to (r?.first ?: "unknown"), "found" to (r?.second ?: "Android doesn’t say"), "settings" to r?.third).also { sofar += it; each(sofar.toList()) }
    }

    private fun named(list: String?, can: String, settings: String): Triple<String, String, String> {
        val p = list.orEmpty().split(':').mapNotNull { ComponentName.unflattenFromString(it)?.packageName }.distinct() - c.packageName
        val own = p.filter { k -> store.one("SELECT system FROM app WHERE pkg = ?", k)?.get("system") != 1L }
        return if (p.isEmpty()) Triple("ok", "No app has it", settings)
        else Triple(if (own.isEmpty()) "ok" else "stop", if (own.isEmpty()) "Only " + labels(p) else labels(own) + " " + can, settings)
    }

    private fun labels(p: List<String>): String {
        val l = p.map { store.one("SELECT label FROM app WHERE pkg = ?", it)?.get("label")?.toString() ?: it }
        return if (l.size > 3) l.take(2).joinToString(", ") + " and ${l.size - 2} more" else l.joinToString(", ")
    }

    private fun secure(k: String) = Settings.Secure.getString(c.contentResolver, k)
    private fun global(k: String) = Settings.Global.getString(c.contentResolver, k)

    companion object { const val STORES = "'com.android.vending','org.fdroid.fdroid','org.fdroid.basic','app.accrescent.client'" }
}
