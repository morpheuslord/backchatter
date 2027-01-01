package app.backchatter

import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import android.provider.Telephony
import android.telecom.TelecomManager
import app.backchatter.engine.Flow
import app.backchatter.engine.Policy
import app.backchatter.engine.UDP
import app.backchatter.engine.Upstream
import java.io.File
import java.net.InetSocketAddress
import org.xmlpull.v1.XmlPullParser

/** Which apps may be decrypted, and which would show anything. */
object Readable {
    // Whole words only, so "crypto" matches the money term but not "cryptogram". A few genuine prefixes (passw, medic,
    // pharm, pregnan, diabet) keep their longer forms.
    private val WORDS = Regex("\\b(?:bank|upi|wallet|paytm|phonepe|gpay|nbu\\.paisa|paisa|bhim|payment|paypal|stripe|revolut|wise|venmo|cashapp|razorpay|cred\\.club|dreamplug|authenticator|authy|otp|passw[a-z]*|keepass|bitwarden|1password|onepassword|lastpass|dashlane|enpass|proton\\.android\\.pass|health|medic[a-z]*|doctor|hospital|clinic|pharm[a-z]*|fitbit|period|pregnan[a-z]*|diabet[a-z]*|insulin|therapy|aadhaar|uidai|digilocker|trading|broker|zerodha|groww|crypto|coinbase|binance)\\b")

    /** Whether a money, password, code or health term appears as a whole word. Pure, for testing. */
    internal fun wordMatch(s: String) = WORDS.containsMatchIn(s.lowercase())

    private val answers = java.util.concurrent.ConcurrentHashMap<Int, Boolean>()
    /** Android can give the number of a removed app to another one. */
    fun forget() = answers.clear()
    /** No host is held shut by its name: every site can be read in a browser, banking and health included. */
    fun closed(@Suppress("UNUSED_PARAMETER") host: String) = false
    /** Apps can share one number. All of them have to be allowed. */
    fun may(c: Context, uid: Int): Boolean = answers.getOrPut(uid) { c.packageManager.getPackagesForUid(uid).orEmpty().let { l -> l.isNotEmpty() && l.none { of(c, it).first == "never" } } }

    /** never, yes or no, and why. */
    fun of(c: Context, pkg: String): Pair<String, String> {
        val pm = c.packageManager
        val info = runCatching { pm.getApplicationInfo(pkg, 0) }.getOrNull() ?: return "never" to "This app isn’t installed"
        if (pkg == c.packageName) return "never" to "Backchatter doesn’t read itself"
        if (info.uid < 10_000) return "never" to "Part of Android itself"
        if (pkg in browsers(pm)) return "yes" to "Browsers accept your certificate"
        if (info.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0 || trustsUser(c, info)) return "yes" to "This app accepts your certificate"
        if (info.targetSdkVersion < 24) return "yes" to "Built for an old Android that accepts your certificate"
        return "no" to "This app only trusts Android’s own certificates"
    }

    /** Also works for an app that is gone, by its name alone. */
    fun isPrivate(c: Context, pkg: String) = wordMatch(pkg) || runCatching { private(c, c.packageManager.getApplicationInfo(pkg, 0)) }.getOrNull() != null

    /** Whether an app handles money, passwords, codes or health. Drives a one-line warning when picking one, and keeps it off the block list. Not used for reading. */
    private fun private(c: Context, a: ApplicationInfo): String? {
        val pm = c.packageManager
        val name = a.packageName + " " + pm.getApplicationLabel(a).toString()
        if (wordMatch(name)) return "Bank, payment, password or health app"
        if (pm.queryIntentActivities(Intent(Intent.ACTION_VIEW, Uri.parse("upi://pay")), 0).any { it.activityInfo.packageName == a.packageName }) return "Payment app"
        for (s in listOf("android.service.autofill.AutofillService", "android.service.credentials.CredentialProviderService", "android.nfc.cardemulation.action.HOST_APDU_SERVICE"))
            if (a.packageName !in browsers(pm) && pm.queryIntentServices(Intent(s), 0).any { it.serviceInfo.packageName == a.packageName }) return "Password or card app"
        val asks = runCatching { @Suppress("DEPRECATION") pm.getPackageInfo(a.packageName, PackageManager.GET_PERMISSIONS).requestedPermissions }.getOrNull().orEmpty()
        if (asks.any { it.startsWith("android.permission.health.") || it == "android.permission.BODY_SENSORS" }) return "Health app"
        return null
    }

    fun browsers(pm: PackageManager): Set<String> = pm.queryIntentActivities(
        Intent(Intent.ACTION_VIEW, Uri.parse("https://")).addCategory(Intent.CATEGORY_BROWSABLE), PackageManager.MATCH_ALL,
    ).map { it.activityInfo.packageName }.toSet()

    private fun trustsUser(c: Context, a: ApplicationInfo): Boolean = runCatching {
        val id = Trust.configId(a)
        if (id == 0) return false
        val r = c.packageManager.getResourcesForApplication(a)
        var debug = 0
        r.getXml(id).use { x ->
            while (x.next() != XmlPullParser.END_DOCUMENT) {
                if (x.name == "debug-overrides") debug += if (x.eventType == XmlPullParser.START_TAG) 1 else -1
                if (debug == 0 && x.eventType == XmlPullParser.START_TAG && x.name == "certificates" && x.getAttributeValue(null, "src") == "user") return true
            }
        }
        false
    }.getOrDefault(false)

    /** Blocking these could lock the owner out of the phone, so no rule can. */
    fun untouchable(c: Context, pkg: String): String? {
        val pm = c.packageManager
        val home = pm.resolveActivity(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME), 0)?.activityInfo?.packageName
        val keyboard = Settings.Secure.getString(c.contentResolver, Settings.Secure.DEFAULT_INPUT_METHOD)?.substringBefore('/')
        val info = runCatching { pm.getApplicationInfo(pkg, 0) }.getOrNull()
        return when {
            pkg == c.packageName -> "Backchatter itself"
            info == null || info.uid < 10_000 -> "Part of Android itself"
            pkg == "com.google.android.gms" || pkg == "com.android.vending" -> "Other apps depend on it"
            pkg == home -> "Your home screen"
            pkg == keyboard -> "Your keyboard"
            pkg == c.getSystemService(TelecomManager::class.java)?.defaultDialerPackage -> "Your phone app"
            pkg == Telephony.Sms.getDefaultSmsPackage(c) -> "Your messages app"
            private(c, info) != null -> "Money, password and health apps are left alone"
            else -> null
        }
    }
}

/** The disposition of a connection while a decrypt session targets its app, recorded on the flow so a screen can say it. */
object Conns {
    const val READING = "reading"
    const val REFUSED = "refused"
    const val THROUGH = "through"
    const val HTTP3 = "http3"

    /**
     * What happened to one connection of the app being decrypted. Pure, so the decision can be checked on its own.
     * [blockedByRule] is a block the owner’s own rule caused (shown as blocked, not a decrypt state, so null here).
     * [wanted] is whether the interceptor read it; [refusedCert] whether the app already refused the certificate for it.
     */
    fun state(udp: Boolean, port: Int, wanted: Boolean, refusedCert: Boolean, blockedByRule: Boolean): String? = when {
        blockedByRule -> null
        udp && port == 443 -> HTTP3
        !udp && wanted -> READING
        !udp && refusedCert -> REFUSED
        else -> THROUGH
    }
}

/** Decides about each new connection: decrypt it, block it, or let it go. */
class Rules(private val c: Context, private val store: Store, private val ownerOf: (Int) -> String) : Policy {
    class Rule(val mode: String, val until: Long)

    @Volatile private var rules: Map<String, Rule> = emptyMap()
    @Volatile private var trackers: Set<String> = emptySet()
    /** The app on the screen. Empty when the screen is off. */
    @Volatile var front = ""
    val watches get() = rules.values.any { it.mode == "back" }

    fun load() {
        rules = store.all("SELECT * FROM rule").associate { it["pkg"] as String to Rule(it["mode"] as String, it["until"] as Long) }
        trackers = runCatching { File(c.filesDir, "trackers").readLines().toSet() }.getOrDefault(emptySet())
    }

    /** A new rule the owner never confirmed goes back by itself, in case it broke something. */
    fun undoLate(now: Long): Boolean {
        val late = rules.filter { it.value.until in 1 until now }.keys
        if (late.isEmpty()) return false
        late.forEach { Companion.back(store, it, now) }
        load()
        return true
    }

    override fun open(flow: Flow): Policy.Go {
        val s = Decrypt.session
        if (s != null && s.uid == flow.uid) {
            // Without HTTP/3 the app falls back to a connection that can be read. Marked so the screen says why, not "blocked by a rule".
            if (flow.protocol == UDP && flow.port == 443) { flow.state = Conns.HTTP3; return Policy.Go.Block }
            val to = InetSocketAddress(flow.remote, flow.port)
            if (flow.protocol != UDP && s.proxy.wants(flow.uid, flow.port, flow.host, flow.remote.hostAddress!!)) { flow.state = Conns.READING; return Policy.Go.Via(s.proxy.address) { s.proxy.expect(it, flow.uid, to, flow.host) } }
            // A target connection that isn’t read passes through unread. Say whether the app refused the certificate or it was simply not a target this time. A rule block (below) stays blocked, not marked.
            if (allowed(flow)) { flow.state = if (flow.protocol != UDP && s.proxy.refusedCert(flow.uid, flow.host, flow.remote.hostAddress)) Conns.REFUSED else Conns.THROUGH; return Policy.Go.Out }
        }
        val b = ToBurp.session
        if (b != null && b.uid == flow.uid) {
            // Burp is an HTTP proxy and can't carry UDP. While the session is on, drop the target's UDP (QUIC on
            // 443 and the rest) so it falls back to TCP through Burp and nothing slips past to the real server.
            if (!Upstream.carries(flow.protocol)) return Policy.Go.Block
            val to = InetSocketAddress(flow.remote, flow.port)
            if (b.up.wants(flow.uid, flow.port, flow.host, flow.remote.hostAddress!!)) return Policy.Go.Via(b.up.address) { b.up.expect(it, flow.uid, to, flow.host) }
        }
        return if (allowed(flow)) Policy.Go.Out else Policy.Go.Block
    }

    override fun named(flow: Flow) = allowed(flow)

    private fun allowed(f: Flow): Boolean {
        if (rules.isEmpty()) return true
        val p = ownerOf(f.uid)
        val r = rules[p] ?: rules["*"]?.takeIf { it.mode == "trackers" } ?: return true
        return when (r.mode) {
            "all" -> false
            "back" -> front == p
            "trackers" -> !tracks(f.host)
            else -> true
        }
    }

    private fun tracks(host: String?): Boolean {
        var h = host ?: return false
        while (true) { if (h in trackers) return true; val i = h.indexOf('.'); if (i < 0) return false; h = h.substring(i + 1) }
    }

    companion object {
        const val TRIAL = 5 * 60_000L

        /** Saves what was there before, so it can be undone. */
        fun set(c: Context, store: Store, pkg: String, mode: String?, now: Long) {
            if (pkg != "*") Readable.untouchable(c, pkg)?.let { if (mode != null) error(it) }
            val was = store.one("SELECT mode FROM rule WHERE pkg = ?", pkg)?.get("mode") as String?
            store.transact {
                store.put("rulelog", "at" to now, "pkg" to pkg, "was" to was, "now" to mode)
                if (mode == null) store.run("DELETE FROM rule WHERE pkg = ?", pkg) else store.put("rule", "pkg" to pkg, "mode" to mode, "at" to now, "until" to now + TRIAL)
            }
        }

        fun back(store: Store, pkg: String, now: Long) {
            val last = store.one("SELECT was FROM rulelog WHERE pkg = ? ORDER BY at DESC LIMIT 1", pkg)?.get("was") as String?
            store.transact {
                store.put("rulelog", "at" to now, "pkg" to pkg, "was" to store.one("SELECT mode FROM rule WHERE pkg = ?", pkg)?.get("mode"), "now" to last)
                if (last == null) store.run("DELETE FROM rule WHERE pkg = ?", pkg) else store.put("rule", "pkg" to pkg, "mode" to last, "at" to now, "until" to 0)
            }
        }
    }
}
