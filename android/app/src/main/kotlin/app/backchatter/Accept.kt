package app.backchatter

import android.content.Context
import java.io.File
import java.util.zip.ZipFile

/**
 * For every installed app, whether Backchatter could read its traffic as it is, only with a
 * re-signed test copy, or not at all, and why. It builds on [Readable.of] in Rules.kt and adds
 * the one thing that tells a test copy apart from a lost cause: trust baked into the app's own
 * native code, which re-signing a copy can't change. Nothing is unpacked, installed or extracted.
 */
object Accept {
    /** [bucket] is yes, copy, no or never. [reason] is one plain line. [blocks] are native reasons, when bucket is no. */
    class Verdict(val bucket: String, val reason: String, val blocks: List<String> = emptyList())

    const val COPY = "Only its network settings refuse your certificate, and a test copy changes those"
    const val UNITY = "Built with Unity, which may use its own network stack. A test copy often opens it, but check this app by itself."
    const val PLAY = "Play protects this app"

    /**
     * Native libraries a test copy can't talk round, so the app stays closed however it's re-signed:
     * Flutter ships its own TLS (BoringSSL) and ignores every added certificate, and native anti-tamper
     * checks its own signature. React Native is not here: its OkHttp honours the network security config,
     * so a re-signed copy opens it unless the app pins, which the find step catches on its own. Read by name.
     */
    internal val NATIVE = linkedMapOf(
        "libflutter.so" to "Built with Flutter, which ignores the certificates you add",
        "libpairipcore.so" to "Wrapped by Google’s anti-tamper, which checks its own signature",
    )

    /** Unity keeps its own network stack, which may ignore the config, so a copy needs a per-app check. Read by name. */
    internal val UNITY_LIBS = setOf("libil2cpp.so", "libunity.so")

    /** The bucket from the yes/no/never decision, the blockers a copy can't remove, and whether it's Unity. Pure, for testing. */
    fun decide(can: String, why: String, blocks: List<String>, unity: Boolean = false): Verdict = when {
        can == "never" -> Verdict("never", why)
        can == "yes" -> Verdict("yes", why)
        blocks.isNotEmpty() -> Verdict("no", blocks.first(), blocks)
        unity -> Verdict("copy", UNITY)
        else -> Verdict("copy", COPY)
    }

    /** Names of the native libraries we watch for, found inside an app. Nothing is read or unpacked. Pure, for testing. */
    internal fun natives(files: List<File>): Set<String> {
        val found = LinkedHashSet<String>()
        for (f in files) runCatching { ZipFile(f) }.getOrNull()?.use { z ->
            val e = z.entries()
            var n = 0
            while (e.hasMoreElements() && n++ < 40_000) e.nextElement().name.substringAfterLast('/').let { if (it in NATIVE || it in UNITY_LIBS) found += it }
        }
        return found
    }

    /** Native blockers a copy can't remove, by library name. Pure, for testing. */
    fun blocks(files: List<File>): List<String> = natives(files).mapNotNull { NATIVE[it] }.distinct()

    /** Whether the app is built with Unity, which needs a per-app check. Pure, for testing. */
    fun unity(files: List<File>): Boolean = natives(files).any { it in UNITY_LIBS }

    /**
     * Whether the Play store's tamper and licence guard (PairIP) is in these files, read cheaply for a whole-device scan:
     * the libpairipcore.so by name, or the wrapper named in the base apk's manifest (the licence-check-only form that
     * ships no such library). Bounded, never crashes. Pure, for testing.
     */
    internal fun playGuarded(files: List<File>): Boolean = "libpairipcore.so" in natives(files) ||
        (files.firstOrNull()?.let { f -> runCatching { ZipFile(f).use { z -> z.getEntry("AndroidManifest.xml")?.let { e -> z.getInputStream(e).use { it.readNBytesMax(8_000_000) } } } }.getOrNull()?.let(Inside::guarded) } ?: false)

    /** The verdict for one installed app. */
    fun of(c: Context, pkg: String): Verdict {
        val (can, why) = Readable.of(c, pkg)
        if (can != "no") return decide(can, why, emptyList())
        val a = runCatching { c.packageManager.getApplicationInfo(pkg, 0) }.getOrNull() ?: return decide(can, why, emptyList())
        val files = Certs.files(a)
        // Play-protected apps go to the closed group: re-signing a copy or clone can't get round Play's licence page.
        if (playGuarded(files)) return Verdict("no", PLAY)
        val found = natives(files)
        return decide(can, why, found.mapNotNull { NATIVE[it] }.distinct(), found.any { it in UNITY_LIBS })
    }

    /** Looks at every installed app and buckets it. Android's own parts and Backchatter itself are left out. */
    fun scan(c: Context, store: Store, job: Job): Outcome {
        job.say(mapOf("now" to "Reading the list of apps"))
        Apps(c, store).refresh()
        val pm = c.packageManager
        val rows = store.all("SELECT pkg, label FROM app WHERE removed = 0")
        val apps = ArrayList<Map<String, Any?>>()
        var seen = 0
        for (row in rows) {
            if (!job.on) break
            val pkg = row["pkg"] as String
            val info = runCatching { pm.getApplicationInfo(pkg, 0) }.getOrNull() ?: continue
            if (info.uid < 10_000 || pkg == c.packageName) continue // Android's own parts and Backchatter itself
            val v = of(c, pkg)
            apps += mapOf("pkg" to pkg, "label" to (row["label"] ?: pkg), "bucket" to v.bucket, "reason" to v.reason)
            if (++seen % 6 == 0) job.say(mapOf("part" to seen.toDouble() / rows.size, "now" to "Checked $seen apps"))
        }
        fun n(b: String) = apps.count { it["bucket"] == b }
        val yes = n("yes"); val copy = n("copy"); val no = n("no"); val never = n("never")
        val line = if (apps.isEmpty()) "No apps to check" else "$yes read as ${if (yes == 1) "it is" else "they are"}, $copy with a copy"
        return Outcome("none", line, mapOf("counts" to mapOf("yes" to yes, "copy" to copy, "no" to no, "never" to never), "apps" to apps))
    }
}
