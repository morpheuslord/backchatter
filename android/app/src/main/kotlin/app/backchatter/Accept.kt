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

    /** Native libraries a test copy keeps, so they still refuse an added certificate. Read by name alone. */
    internal val NATIVE = linkedMapOf(
        "libflutter.so" to "Built with Flutter, which ignores the certificates you add",
        "libreactnativejni.so" to "Built with React Native, which keeps its own trust in native code",
        "libhermes.so" to "Built with React Native, which keeps its own trust in native code",
        "libpairipcore.so" to "Wrapped by Google’s anti-tamper, which checks its own signature",
    )

    /** The bucket from the yes/no/never decision and the blockers a copy can't remove. Pure, for testing. */
    fun decide(can: String, why: String, blocks: List<String>): Verdict = when {
        can == "never" -> Verdict("never", why)
        can == "yes" -> Verdict("yes", why)
        blocks.isNotEmpty() -> Verdict("no", blocks.first(), blocks)
        else -> Verdict("copy", COPY)
    }

    /** Native blockers found by the names of files inside an app. Nothing is read or unpacked. Pure, for testing. */
    fun blocks(files: List<File>): List<String> {
        val found = LinkedHashSet<String>()
        for (f in files) runCatching { ZipFile(f) }.getOrNull()?.use { z ->
            val e = z.entries()
            var n = 0
            while (e.hasMoreElements() && n++ < 40_000) NATIVE[e.nextElement().name.substringAfterLast('/')]?.let { found += it }
        }
        return found.toList()
    }

    /** The verdict for one installed app. */
    fun of(c: Context, pkg: String): Verdict {
        val (can, why) = Readable.of(c, pkg)
        if (can != "no") return decide(can, why, emptyList())
        val a = runCatching { c.packageManager.getApplicationInfo(pkg, 0) }.getOrNull() ?: return decide(can, why, emptyList())
        return decide(can, why, blocks(Certs.files(a)))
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
