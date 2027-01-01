package app.backchatter

import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.telephony.SubscriptionManager
import android.telephony.TelephonyManager
import org.bouncycastle.asn1.ASN1Boolean
import org.bouncycastle.asn1.ASN1Encodable
import org.bouncycastle.asn1.ASN1Enumerated
import org.bouncycastle.asn1.ASN1Integer
import org.bouncycastle.asn1.ASN1OctetString
import org.bouncycastle.asn1.ASN1Sequence
import org.bouncycastle.asn1.ASN1TaggedObject
import java.io.File
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.cert.X509Certificate
import java.security.spec.ECGenParameterSpec
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.zip.ZipFile

/** Asks the phone's security chip to sign what it knows about the system. */
object Proof {
    /** SHA-256 of the public keys that sign every genuine Android chip, from android.googleapis.com/attestation/root. */
    private val ROOTS = setOf("feb2ea7551ee316ed4bb443c8293b884dbfdea40b603ee3e4f4a897e4580fbae", "3ee44512a1af2beb39c889490c60ea3f82e43f5d5a5532f5ab9419f676cd07ec")

    fun run(c: Context): Outcome {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val asked = ByteArray(24).also(SecureRandom()::nextBytes)
        fun make(strong: Boolean) = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, "AndroidKeyStore").apply {
            initialize(KeyGenParameterSpec.Builder("proof", KeyProperties.PURPOSE_SIGN).setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1")).setDigests(KeyProperties.DIGEST_SHA256).setAttestationChallenge(asked).setIsStrongBoxBacked(strong).build())
        }.generateKeyPair()
        try { make(true) } catch (_: Exception) { try { make(false) } catch (_: Exception) { throw Cant("This phone’s chip can’t sign a proof") } }
        val chain = ks.getCertificateChain("proof").map { it as X509Certificate }
        ks.deleteEntry("proof")
        val signed = chain.size > 1 && runCatching { chain.zipWithNext().forEach { (a, b) -> a.verify(b.publicKey) }; chain.last().verify(chain.last().publicKey) }.isSuccess
        val google = sha(chain.last().publicKey.encoded) in ROOTS
        val ext = chain.firstNotNullOfOrNull { it.getExtensionValue("1.3.6.1.4.1.11129.2.1.17") } ?: throw Cant("The chip’s answer has no proof in it")
        val s = ASN1Sequence.getInstance(ASN1OctetString.getInstance(ext).octets)
        val level = ASN1Enumerated.getInstance(s.getObjectAt(1)).value.toInt()
        val fresh = ASN1OctetString.getInstance(s.getObjectAt(4)).octets.contentEquals(asked)
        val tags = ASN1Sequence.getInstance(s.getObjectAt(7)).associate { e: ASN1Encodable -> (e as ASN1TaggedObject).let { it.tagNo to it.explicitBaseObject } }
        val root = tags[704]?.let { ASN1Sequence.getInstance(it) }
        val locked = root?.let { ASN1Boolean.getInstance(it.getObjectAt(1)).isTrue }
        val state = root?.let { ASN1Enumerated.getInstance(it.getObjectAt(2)).value.toInt() }
        val patch = tags[706]?.let { ASN1Integer.getInstance(it).value.toInt() }
        val same = patch == null || patch % 1_000_000 / 100_000 >= 0 && Build.VERSION.SECURITY_PATCH.replace("-", "").startsWith(patch.toString().take(6))
        val behind = patch?.let { val y = it.toString().take(4).toInt(); val m = it.toString().substring(4, 6).toInt(); val n = java.time.LocalDate.now(); (n.year - y) * 12 + n.monthValue - m }
        val boot = when (state) { 0 -> "Signed by the maker"; 1 -> "Signed by someone else"; 2 -> "Not checked"; 3 -> "Failed"; else -> "Unknown" }
        val steps = listOf(
            mapOf("name" to "Key", "state" to if (signed && fresh && google && level > 0) "ok" else "stop", "text" to (if (!signed || !fresh) "The answer isn’t properly signed" else if (!google) "Not signed by a genuine Android chip" else when (level) { 2 -> "Made in a separate security chip"; 1 -> "Made in the processor’s secure part"; else -> "Made in software, so it proves nothing" })),
            mapOf("name" to "Start", "state" to if (locked == true) "ok" else "stop", "text" to if (locked == true) "The bootloader is locked" else "The bootloader is unlocked, so any system can be installed"),
            mapOf("name" to "System", "state" to if (state == 0) "ok" else "stop", "text" to boot),
            mapOf("name" to "Update", "state" to if (!same) "stop" else if ((behind ?: 99) <= 3) "ok" else "wait", "text" to if (!same) "Android shows another date than the chip" else if (behind == null) "The chip gives no date" else if (behind <= 0) "This month’s security update" else "Security update from $behind month${if (behind == 1) "" else "s"} ago"),
        )
        val bad = steps.filter { it["state"] == "stop" }
        return Outcome(
            if (bad.isNotEmpty()) "stop" else if (steps.any { it["state"] == "wait" }) "wait" else "ok", if (bad.isNotEmpty()) "${bad.first()["name"]} failed" else if (steps.any { it["state"] == "wait" }) "Genuine, updates missing" else "Genuine and untouched",
            mapOf("steps" to steps, "chain" to chain.map { mapOf("name" to it.subjectX500Principal.name, "to" to it.notAfter.time) }, "bootKey" to root?.let { ASN1OctetString.getInstance(it.getObjectAt(0)).octets.joinToString("") { b -> "%02x".format(b) } }),
            bad.map { Finding("integrity:${it["name"]}", "stop", "The phone’s own proof failed at ${(it["name"] as String).lowercase()}", it["text"] as String, "If you didn’t unlock this phone yourself, don’t trust it with anything private.") },
        )
    }

    fun sha(b: ByteArray) = MessageDigest.getInstance("SHA-256").digest(b).joinToString("") { "%02x".format(it) }
}

/** Asks the operator where calls go. These codes only ask, and change nothing. */
object Calls {
    private val CODES = listOf("*#21#" to "Every call", "*#67#" to "When busy", "*#61#" to "When you don’t answer", "*#62#" to "When the phone is off")
    private val OFF = Regex("(?i)not forward|disabled|not active|deactivat|inactive|unregistered|erased|not set|no data")

    @SuppressLint("MissingPermission")
    fun run(c: Context, job: Job): Outcome {
        val tm = c.getSystemService(TelephonyManager::class.java)
        if (tm == null || tm.simState != TelephonyManager.SIM_STATE_READY) throw Cant("No working SIM in the phone")
        val answers = CODES.mapIndexed { i, (code, name) ->
            job.say(mapOf("part" to i / 4.0, "now" to name))
            var said: String? = null
            val done = CountDownLatch(1)
            tm.sendUssdRequest(code, object : TelephonyManager.UssdResponseCallback() {
                override fun onReceiveUssdResponse(t: TelephonyManager, r: String, s: CharSequence) { said = s.toString(); done.countDown() }
                override fun onReceiveUssdResponseFailed(t: TelephonyManager, r: String, f: Int) { done.countDown() }
            }, Handler(Looper.getMainLooper()))
            done.await(20, TimeUnit.SECONDS)
            val to = said?.let { Regex("\\+?\\d[\\d ]{6,}").find(it)?.value?.trim() }
            val on = to != null && !OFF.containsMatchIn(said!!)
            mapOf("code" to code, "when" to name, "said" to said, "to" to if (on) to else null, "state" to if (said == null) "unknown" else if (on) "wait" else "ok")
        }
        val sims = runCatching { c.getSystemService(SubscriptionManager::class.java).activeSubscriptionInfoList }.getOrNull().orEmpty().map { mapOf("name" to it.displayName?.toString(), "operator" to it.carrierName?.toString(), "country" to it.countryIso, "esim" to it.isEmbedded, "slot" to it.simSlotIndex + 1) }
        val all = answers[0]["to"]
        val on = answers.filter { it["to"] != null }
        val silent = answers.all { it["said"] == null }
        return Outcome(
            if (all != null) "stop" else if (on.isNotEmpty()) "wait" else if (silent) "none" else "ok",
            if (all != null) "Every call is forwarded" else if (on.isNotEmpty()) "Forwarded ${(on[0]["when"] as String).lowercase()}" else if (silent) "The operator didn’t answer" else "Not forwarded",
            mapOf("answers" to answers, "sims" to sims),
            on.map { Finding("calls:${it["code"]}", if (it["code"] == "*#21#") "stop" else "wait", "Your calls are forwarded", "${it["when"]}, to ${it["to"]}.", "That can be your voicemail. If you don’t know the number, dial ##002# to turn off all forwarding, then ask your operator who set it.") },
        )
    }
}

/** Looks inside an installed app, or an APK file that isn't installed. */
object Inspect {
    private val TRACKERS = mapOf("com/google/android/gms/ads" to "Google ads", "com/google/firebase/analytics" to "Firebase Analytics", "com/google/firebase/crashlytics" to "Crashlytics", "com/facebook/appevents" to "Facebook Analytics", "com/facebook/ads" to "Facebook ads", "com/appsflyer" to "AppsFlyer", "com/adjust/sdk" to "Adjust", "io/branch" to "Branch", "com/mixpanel" to "Mixpanel", "com/amplitude" to "Amplitude", "com/segment/analytics" to "Segment", "com/applovin" to "AppLovin", "com/unity3d/ads" to "Unity Ads", "com/unity3d/services" to "Unity Ads", "com/ironsource" to "ironSource", "com/vungle" to "Vungle", "com/chartboost" to "Chartboost", "com/inmobi" to "InMobi", "com/mbridge" to "Mintegral", "com/bytedance/sdk" to "Pangle", "com/onesignal" to "OneSignal", "com/braze" to "Braze", "com/clevertap" to "CleverTap", "com/moengage" to "MoEngage", "com/singular" to "Singular", "com/kochava" to "Kochava", "com/flurry" to "Flurry", "io/sentry" to "Sentry", "com/bugsnag" to "Bugsnag", "com/newrelic" to "New Relic", "com/datadog" to "Datadog", "com/smaato" to "Smaato", "com/criteo" to "Criteo", "com/outbrain" to "Outbrain", "com/taboola" to "Taboola", "com/yandex/metrica" to "AppMetrica", "com/hotjar" to "Hotjar", "com/microsoft/clarity" to "Microsoft Clarity", "com/uxcam" to "UXCam", "com/smartlook" to "Smartlook")
    private val STRONG = mapOf("READ_SMS" to "Read your text messages", "RECEIVE_SMS" to "See text messages as they come", "READ_CALL_LOG" to "Read who you call", "READ_CONTACTS" to "Read your contacts", "RECORD_AUDIO" to "Use the microphone", "CAMERA" to "Use the camera", "ACCESS_BACKGROUND_LOCATION" to "Know where you are at all times", "ACCESS_FINE_LOCATION" to "Know exactly where you are", "SYSTEM_ALERT_WINDOW" to "Draw over other apps", "REQUEST_INSTALL_PACKAGES" to "Install other apps", "MANAGE_EXTERNAL_STORAGE" to "Read every file", "BIND_ACCESSIBILITY_SERVICE" to "Read and tap the whole screen", "BIND_DEVICE_ADMIN" to "Control the phone as an administrator", "QUERY_ALL_PACKAGES" to "See every app you have", "BIND_NOTIFICATION_LISTENER_SERVICE" to "Read your notifications", "READ_PHONE_STATE" to "Read phone and SIM details", "PACKAGE_USAGE_STATS" to "See which apps you use")

    @Suppress("DEPRECATION")
    fun run(c: Context, store: Store, job: Job): Outcome {
        val pm = c.packageManager
        val flags = PackageManager.GET_PERMISSIONS or PackageManager.GET_ACTIVITIES or PackageManager.GET_SERVICES or PackageManager.GET_RECEIVERS or PackageManager.GET_PROVIDERS or PackageManager.GET_SIGNING_CERTIFICATES
        val pkg = job.args["pkg"] as? String
        var copy: File? = null
        try {
            val info: PackageInfo; val files: List<File>
            if (pkg != null) {
                info = runCatching { pm.getPackageInfo(pkg, flags) }.getOrNull() ?: throw Cant("That app isn’t installed")
                files = (listOf(info.applicationInfo!!.sourceDir) + info.applicationInfo!!.splitSourceDirs.orEmpty()).map(::File)
            } else {
                copy = File.createTempFile("look", ".apk", c.cacheDir)
                c.contentResolver.openInputStream(Uri.parse(job.args["uri"] as String)).use { i -> copy.outputStream().use { o -> (i ?: throw Cant("The file can’t be opened")).copyTo(o) } }
                info = pm.getPackageArchiveInfo(copy.path, flags) ?: throw Cant("That isn’t an Android app, or it’s damaged")
                info.applicationInfo!!.sourceDir = copy.path; info.applicationInfo!!.publicSourceDir = copy.path
                files = listOf(copy)
            }
            val a = info.applicationInfo!!
            val asks = info.requestedPermissions.orEmpty().toList()
            val found = HashSet<String>(); val libs = HashSet<String>(); var dex = 0; val urls = HashSet<String>()
            files.forEachIndexed { i, f ->
                ZipFile(f).use { z ->
                    for (e in z.entries()) {
                        if (job.stopped) break
                        if (e.name.endsWith(".so")) libs += e.name.substringAfterLast('/') + " (" + e.name.split('/').getOrElse(1) { "" } + ")"
                        if (!Regex("classes\\d*\\.dex").matches(e.name) || e.size > 64_000_000) continue
                        dex++
                        job.say(mapOf("part" to minOf(.95, dex / 12.0), "now" to e.name))
                        val t = String(z.getInputStream(e).use { it.readBytes() }, Charsets.ISO_8859_1)
                        TRACKERS.forEach { (k, v) -> if (v !in found && t.contains("L$k/")) found += v }
                        if (urls.size < 200) Regex("https?://[a-zA-Z0-9.-]{4,80}\\.[a-z]{2,12}").findAll(t).forEach { if (urls.size < 200) urls += it.value.substringAfter("//").lowercase() }
                    }
                }
            }
            val doors = (info.activities.orEmpty().filter { it.exported && it.permission == null }.map { "Screen" to it.name } + info.services.orEmpty().filter { it.exported && it.permission == null }.map { "Service" to it.name } + info.receivers.orEmpty().filter { it.exported && it.permission == null }.map { "Receiver" to it.name } + info.providers.orEmpty().filter { it.exported && it.readPermission == null }.map { "Data" to it.name })
            val signer = info.signingInfo?.apkContentsSigners?.firstOrNull()?.toByteArray()
            val cert = signer?.let { java.security.cert.CertificateFactory.getInstance("X.509").generateCertificate(it.inputStream()) as X509Certificate }
            val notes = ArrayList<Map<String, String>>()
            fun note(s: String, t: String) { notes += mapOf("state" to s, "text" to t) }
            if (a.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0) note("stop", "Built for testing, so other tools can open its data")
            if (cert?.subjectX500Principal?.name?.contains("Android Debug") == true) note("stop", "Signed with a test key that everyone has")
            if (a.targetSdkVersion < 29) note("wait", "Built for Android ${a.targetSdkVersion.let { if (it >= 28) "9" else if (it >= 26) "8" else "7 or older" }}, which skips newer protections")
            if (a.flags and ApplicationInfo.FLAG_USES_CLEARTEXT_TRAFFIC != 0) note("wait", "May send data without encryption")
            if (a.flags and ApplicationInfo.FLAG_ALLOW_BACKUP != 0) note("none", "Its data can be part of a backup")
            if (found.isNotEmpty()) note("leak", "${found.size} tracking compan${if (found.size == 1) "y" else "ies"} inside")
            val strong = asks.mapNotNull { STRONG[it.substringAfterLast('.')] }.distinct()
            if (strong.size >= 5) note("wait", "Asks for ${strong.size} far-reaching permissions")
            val label = pm.getApplicationLabel(a).toString()
            val bad = notes.any { it["state"] == "stop" }
            return Outcome(
                if (bad) "stop" else if (notes.any { it["state"] == "wait" }) "wait" else if (found.isNotEmpty()) "leak" else "ok", "$label, ${notes.size} finding${if (notes.size == 1) "" else "s"}",
                mapOf(
                    "pkg" to info.packageName, "label" to label, "version" to info.versionName, "target" to a.targetSdkVersion, "min" to a.minSdkVersion, "size" to files.sumOf { it.length() }, "installed" to (pkg != null),
                    "sha" to signer?.let(Proof::sha), "signer" to cert?.subjectX500Principal?.name, "notes" to notes, "strong" to strong, "permissions" to asks, "doors" to doors.map { "${it.first}: ${it.second.removePrefix(info.packageName)}" }, "trackers" to found.sorted(), "libs" to libs.sorted(), "hosts" to urls.sorted(), "file" to Proof.sha256(files[0]),
                ),
                if (bad) listOf(Finding("inspect:${info.packageName}", "stop", "$label isn’t safely built", notes.filter { it["state"] == "stop" }.joinToString(". ") { it["text"]!! } + ".", "Remove it, or get it from its maker’s own page or a store.")) else emptyList(),
            )
        } finally { copy?.delete() }
    }
}

private fun Proof.sha256(f: File): String { val d = MessageDigest.getInstance("SHA-256"); f.inputStream().use { i -> val b = ByteArray(65536); while (true) { val n = i.read(b); if (n < 0) break; d.update(b, 0, n) } }; return d.digest().joinToString("") { "%02x".format(it) } }
