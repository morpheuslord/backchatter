package app.backchatter

import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** Everything that crosses the board's cable, as lines to read. Lives in memory only, and keeps the newest [MOST]. */
class Serial(private val clock: () -> Long = System::currentTimeMillis) {
    /** [kind] is out, in, log, text (not from our firmware), noise or note. [quiet] marks what repeats all the time. */
    private class Row(val n: Long, val at: Long, val kind: String, val text: String, val quiet: Boolean, val raw: ByteArray?)
    private val rows = ArrayDeque<Row>()
    private var n = 0L
    private val pings = HashSet<Int>()
    // Counted and told once in a while, because they can come a thousand times a second.
    private var frames = 0; private var frameBytes = 0L; private var samples = 0; private var noise = 0L; private var head = ByteArray(0); private var frame: ByteArray? = null; private var piece: ByteArray? = null; private var since = 0L

    @Synchronized fun add(kind: String, text: String, quiet: Boolean = false, raw: ByteArray? = null) {
        if (kind != "noise") noise()
        rows += Row(++n, clock(), kind, text, quiet, raw); while (rows.size > MOST) rows.removeFirst()
    }

    @Synchronized fun sent(id: Int, op: String, body: String, raw: ByteArray) {
        if (op == "ping") { if (pings.size > 50) pings.clear(); pings += id }
        add("out", body, op == "ping", raw)
    }

    @Synchronized fun got(f: Frame) {
        when (f.type) {
            Frames.REPLY -> { val s = String(f.payload); add("in", s, runCatching { JSONObject(s).getInt("id") }.getOrNull()?.let(pings::remove) == true, f.raw) }
            Frames.EVENT -> { val s = String(f.payload); add("in", s, runCatching { JSONObject(s).getString("ev") }.getOrNull() in ROUTINE, f.raw) }
            Frames.LOG -> plain(String(f.payload)).lines().filter { it.isNotBlank() }.forEach { add("log", it, raw = f.raw) }
            Frames.PACKET -> { count(); frames++; frameBytes += f.payload.size; frame = f.raw }
            Frames.SAMPLES -> { count(); samples++; piece = f.raw }
            else -> add("in", "Message of unknown type ${f.type}, ${f.payload.size} bytes", raw = f.raw)
        }
    }

    /** Something that wasn't a message: a line of text, or bytes nobody can read. */
    @Synchronized fun stray(text: String?, size: Int, first: ByteArray) {
        if (text != null) { plain(text).trimEnd().takeIf { it.isNotBlank() }?.let { add("text", it, raw = first) }; return }
        count()
        if (noise == 0L) head = first
        noise += size
    }

    private fun count() { if (since == 0L) since = clock() }
    private fun noise() { if (noise > 0) { val k = noise; noise = 0; add("noise", "$k byte${if (k == 1L) "" else "s"} that aren’t text", raw = head) } }

    /** Called all the time by the thread that reads. */
    @Synchronized fun tick() {
        if (since == 0L || clock() - since < 1000) return
        since = 0
        noise()
        if (frames > 0) { add("in", "$frames radio frame${if (frames == 1) "" else "s"}, $frameBytes bytes", true, frame); frames = 0; frameBytes = 0 }
        if (samples > 0) { add("in", "$samples piece${if (samples == 1) "" else "s"} of samples", true, piece); samples = 0 }
    }

    @Synchronized fun after(from: Long): List<Map<String, Any?>> = rows.dropWhile { it.n <= from }.map { mapOf("n" to it.n, "at" to it.at, "kind" to it.kind, "text" to it.text, "quiet" to it.quiet, "raw" to it.raw) }
    val last @Synchronized get() = n
    @Synchronized fun clear() { rows.clear() }

    /** The same lines to take along, without what opens a card or is on it. */
    @Synchronized fun text(): String {
        val f = SimpleDateFormat("HH:mm:ss.SSS", Locale.US)
        return rows.joinToString("\n", postfix = "\n") { "${f.format(Date(it.at))} ${MARK[it.kind]} ${safe(it.text)}${if (it.kind == "noise") ": " + it.raw!!.joinToString(" ") { b -> "%02x".format(b) } else ""}" }
    }

    companion object {
        const val MOST = 2000
        private val ROUTINE = setOf("status", "progress")
        private val MARK = mapOf("out" to ">", "in" to "<", "log" to "#", "text" to "|", "noise" to "?", "note" to "-")
        private val COLOUR = Regex("\u001B\\[[0-9;]*[A-Za-z]")
        private val CARD = Regex("\"(keys?|blocks|data)\"\\s*:\\s*(\"[^\"]*\"?|\\[.*)")
        private fun plain(s: String) = s.replace(COLOUR, "").filter { it == '\n' || it == '\t' || it >= ' ' && it != '\u007f' }

        private val CHIP = Regex("ESP-ROM:esp32p4-eco(\\d+)")
        /** A chip that greets again and again can't run what is on it. Names the file made for it, or null if it starts once. */
        fun loops(lines: List<String>): String? = lines.mapNotNull { CHIP.find(it)?.groupValues?.get(1)?.toIntOrNull() }.takeIf { it.size > 1 }?.let { if (it.last() >= 5) "rev3" else "rev1" }

        /** Takes card keys and contents out of a line. */
        fun safe(line: String): String {
            val o = runCatching { JSONObject(line) }.getOrNull() ?: return line.replace(CARD) { "\"${it.groupValues[1]}\":\"left out\"" }
            if (!(o.optString("op") + o.optString("ev")).startsWith("rfid")) return line
            hide(o)
            return o.toString()
        }
        private fun hide(o: JSONObject) { for (k in o.keys().asSequence().toList()) if (k in setOf("key", "keys", "blocks", "data") && !(k == "blocks" && o.opt(k) is Int)) { if (!o.isNull(k)) o.put(k, if (o.opt(k) is JSONArray) "${o.getJSONArray(k).length()} left out" else "left out") } }
    }
}
