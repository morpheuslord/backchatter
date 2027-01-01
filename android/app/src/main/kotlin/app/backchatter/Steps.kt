package app.backchatter

import android.content.ContentValues
import android.content.Context
import android.os.Environment
import android.provider.MediaStore
import java.io.IOException
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * A plain record of what happened, step by step, so the owner can see nothing was skipped or done in secret.
 * Three flows write here: the certificate search ("search"), making and installing a test copy ("copy"), and
 * decryption ("decrypt"). Each row has a job colour and always a word, so a screen never shows colour alone.
 * Rows stay after the run and can be shared as a text file. Everything written here came from an app's files or
 * from the network, so it is trimmed before it is kept.
 */
object Steps {
    /** The colour jobs a step can have, the same ones the rest of the app uses. */
    val JOBS = setOf("read", "ok", "wait", "stop", "leak")
    private const val PER_FLOW = 4000

    /** Writes one step and tells the matching screen. [run] groups the steps of a single attempt. */
    fun log(store: Store, flow: String, pkg: String, run: Long, job: String, word: String, detail: String) {
        val j = if (job in JOBS) job else "read"
        store.put(
            "step", "flow" to flow, "pkg" to pkg, "at" to System.currentTimeMillis(), "run" to run,
            "job" to j, "word" to word.take(40), "detail" to detail.take(300),
        )
        Live.tell("steps", mapOf("flow" to flow, "pkg" to pkg))
    }

    /** A run is the millisecond a flow began, so its steps stay together and the newest run shows first. */
    fun begin() = System.currentTimeMillis()

    /** The steps of one flow for one app, newest meaningful first. */
    fun list(store: Store, flow: String, pkg: String, limit: Int = 500): List<Map<String, Any?>> =
        store.all("SELECT at, run, job, word, detail FROM step WHERE flow = ? AND pkg = ? ORDER BY id DESC LIMIT ?", flow, pkg, limit.toLong())

    /** Keeps the log from growing without end: the oldest runs of a flow drop once it passes [PER_FLOW]. */
    fun trim(store: Store, flow: String, pkg: String) = store.run(
        "DELETE FROM step WHERE flow = ? AND pkg = ? AND id NOT IN (SELECT id FROM step WHERE flow = ? AND pkg = ? ORDER BY id DESC LIMIT ?)",
        flow, pkg, flow, pkg, PER_FLOW.toLong(),
    )

    fun clear(store: Store, flow: String, pkg: String) { store.run("DELETE FROM step WHERE flow = ? AND pkg = ?", flow, pkg); Live.tell("steps", mapOf("flow" to flow, "pkg" to pkg)) }

    /** Saves the log as plain text to Downloads, so the owner can read or share exactly what was checked. */
    fun save(c: Context, store: Store, flow: String, pkg: String, label: String): String {
        val rows = store.all("SELECT at, job, word, detail FROM step WHERE flow = ? AND pkg = ? ORDER BY id ASC", flow, pkg)
        if (rows.isEmpty()) throw Cant("There is nothing to save yet")
        val time = SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.US)
        val head = when (flow) { "search" -> "Certificate search"; "copy" -> "Test copy"; "decrypt" -> "Decryption"; else -> flow }
        val text = buildString {
            append("Backchatter — $head\n$label ($pkg)\n\n")
            for (r in rows) append("${time.format(Date(r["at"] as Long))}  [${r["job"]}] ${r["word"]}: ${r["detail"]}\n")
        }
        val file = (label.replace(Regex("[^\\p{L}\\p{N} ._-]"), "").trim().take(50).ifEmpty { "app" } + " $head.txt")
        val v = ContentValues().apply { put(MediaStore.Downloads.DISPLAY_NAME, file); put(MediaStore.Downloads.MIME_TYPE, "text/plain"); put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS) }
        val uri = c.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, v) ?: throw Cant("Android didn’t allow the file")
        try { c.contentResolver.openOutputStream(uri)!!.use { it.write(text.toByteArray()) } } catch (_: IOException) { c.contentResolver.delete(uri, null, null); throw Cant("The file couldn’t be written") }
        return file
    }
}
