package app.backchatter

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.channels.FileChannel
import java.security.MessageDigest
import java.time.Instant
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.log10
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

/** Turns recorded samples (16-bit I and Q) into spectra, on the same scale as the board: half a dB below full for each step. */
class Spectrum(private val n: Int, private val full: Int) {
    private val re = FloatArray(n); private val im = FloatArray(n); private val sum = FloatArray(n); private var groups = 0
    private val window = FloatArray(n) { (0.5 - 0.5 * cos(2 * PI * it / n)).toFloat() }
    private val c = FloatArray(n / 2) { cos(2 * PI * it / n).toFloat() }; private val s = FloatArray(n / 2) { -sin(2 * PI * it / n).toFloat() }

    fun add(b: ByteBuffer, at: Int) {
        var mi = 0f; var mq = 0f
        for (k in 0 until n) { re[k] = b.getShort((at + k) * 4).toFloat(); im[k] = b.getShort((at + k) * 4 + 2).toFloat(); mi += re[k]; mq += im[k] }
        // The receiver's own offset would hide the middle.
        mi /= n; mq /= n
        for (k in 0 until n) { re[k] = (re[k] - mi) * window[k]; im[k] = (im[k] - mq) * window[k] }
        turn()
        for (k in 0 until n) sum[k] += re[k] * re[k] + im[k] * im[k]
        groups++
    }

    /** The average of what was added, lowest frequency first. Starts anew. */
    fun take(): ByteArray {
        val top = full.toFloat() * n / 2; val scale = if (groups == 0) 0f else 1 / (top * top * groups)
        return ByteArray(n) { (-20 * log10(sum[(it + n / 2) % n] * scale + 1e-20f)).roundToInt().coerceIn(0, 255).toByte() }.also { sum.fill(0f); groups = 0 }
    }

    private fun turn() {
        var j = 0
        for (i in 1 until n) { var bit = n shr 1; while (j and bit != 0) { j = j xor bit; bit = bit shr 1 }; j = j xor bit; if (i < j) { val a = re[i]; re[i] = re[j]; re[j] = a; val b = im[i]; im[i] = im[j]; im[j] = b } }
        var half = 1
        while (half < n) {
            val step = n / (2 * half)
            for (at in 0 until n step 2 * half) for (k in 0 until half) {
                val x = at + k; val y = x + half; val a = re[y] * c[k * step] - im[y] * s[k * step]; val b = re[y] * s[k * step] + im[y] * c[k * step]
                re[y] = re[x] - a; im[y] = im[x] - b; re[x] += a; im[x] += b
            }
            half *= 2
        }
    }

    companion object {
        /** The largest value a source can send. The on-board radio has 10 bits. */
        fun full(source: Int) = if (source == 1) 512 else 32768
        /** One spectrum of a whole snapshot. */
        fun of(iq: ByteArray, full: Int): ByteArray {
            val b = ByteBuffer.wrap(iq).order(ByteOrder.LITTLE_ENDIAN); val n = Integer.highestOneBit((iq.size / 4).coerceIn(2, 512))
            return Spectrum(n, full).run { for (g in 0 until iq.size / 4 / n) add(b, g * n); take() }
        }
    }
}

/**
 * A saved recording of the air. The samples lie in the .cs16 file without a word about them, so a small file beside it says
 * when each snapshot was taken. Without that file (1.0.0, or an early test version) the name says what it can.
 */
class Recording(val file: File) {
    /** [us] is the radio's own clock, and null when nobody kept it. */
    class Shot(val start: Int, val total: Int, val us: Long?)
    var center = 0L; private set
    var rate = 0L; private set
    /** The phone's clock when the first snapshot arrived. */
    var at: Long? = null; private set
    var full = 512; private set
    val total = (file.length() / 4).toInt()
    val shots: List<Shot>

    init {
        val out = ArrayList<Shot>(); var next = 0L
        runCatching { beside(file).readLines() }.getOrDefault(emptyList()).forEachIndexed { i, l ->
            val v = l.split(' ').map { it.toLongOrNull() ?: return@forEachIndexed }
            if (i == 0 && v.size == 3) { full = v[1].toInt().coerceIn(1, 32768); at = v[2] }
            else if (i > 0 && v.size == 4 && v[0] in 1..Samples.MOST && next + v[0] <= total) { out += Shot(next.toInt(), v[0].toInt(), v[1]); next += v[0]; center = v[2]; rate = v[3] }
        }
        if (out.isEmpty()) {
            NAME.find(file.name)?.let { m -> center = (m.groupValues[1].replace('-', '.').toDouble() * 1e6).toLong(); rate = m.groupValues[2].toLong() * 1_000_000 }
            val each = if (total % 16380 == 0) 16380 else total
            if (total > 0) for (s in 0 until total step each) out += Shot(s, each, null)
        }
        shots = out
        if (rate <= 0 || shots.isEmpty()) throw Cant("This recording doesn’t say how it was made, so it can’t be shown")
    }
    private val end = shots.last().let { it.start + it.total }

    private fun shot(sample: Int): Shot { var lo = 0; var hi = shots.size - 1; while (lo < hi) { val m = (lo + hi + 1) / 2; if (shots[m].start <= sample) lo = m else hi = m - 1 }; return shots[lo] }

    /**
     * A picture of the samples [from] until [to] and of the part [low] until [high] of the width (0 to 1), as [cols] spectra one
     * after the other. No spectrum reaches over the gap between two snapshots.
     */
    fun view(from: Int, to: Int, low: Double, high: Double, cols: Int = 360): Map<String, Any?> = RandomAccessFile(file, "r").use { f ->
        val b = f.channel.map(FileChannel.MapMode.READ_ONLY, 0, end * 4L).order(ByteOrder.LITTLE_ENDIAN)
        val a = from.coerceIn(0, end - 1); val z = to.coerceIn(a + 1, end); val l = low.coerceIn(0.0, 0.98); val h = high.coerceIn(l + 0.01, 1.0)
        val most = Integer.highestOneBit(shots.minOf { it.total }.coerceIn(2, 4096))
        var n = minOf(256, most); while (n < most && n * (h - l) < 256) n *= 2
        val first = (l * n).toInt(); val last = Math.ceil(h * n).toInt().coerceIn(first + 1, n); val tall = last - first
        val values = ByteArray(cols * tall); val wave = IntArray(cols); val fft = Spectrum(n, full)
        for (c in 0 until cols) {
            val x = (a + (z - a).toLong() * c / cols).toInt(); val y = (a + (z - a).toLong() * (c + 1) / cols).toInt().coerceAtLeast(x + 1)
            val s = shot((x + y) / 2); val times = ((y - x) / n).coerceIn(1, 4); val room = s.start + s.total - n
            for (k in 0 until times) fft.add(b, (x + (y - x).toLong() * (2 * k + 1) / (2 * times) - n / 2).toInt().coerceIn(s.start, room.coerceAtLeast(s.start)))
            fft.take().copyInto(values, c * tall, first, last)
            var peak = 0
            for (i in x until y) { val re = b.getShort(i * 4).toInt(); val im = b.getShort(i * 4 + 2).toInt(); val p = re * re + im * im; if (p > peak) peak = p }
            wave[c] = sqrt(peak.toDouble()).roundToInt()
        }
        mapOf("from" to a, "to" to z, "low" to first.toDouble() / n, "high" to last.toDouble() / n, "cols" to cols, "tall" to tall, "values" to values, "wave" to wave, "full" to full)
    }

    fun about(): Map<String, Any?> = mapOf("center" to center, "rate" to rate, "total" to end, "at" to at, "shots" to shots.map { listOf(it.start, it.total, it.us) })

    /** The same recording as one SigMF archive, the open format for radio recordings. Each snapshot is a segment of its own. */
    fun sigmf(out: OutputStream) {
        val name = file.name.removeSuffix(".cs16").replace(' ', '_'); val zero = shots.first().us
        val sum = MessageDigest.getInstance("SHA-512").let { d -> samples().use { i -> val b = ByteArray(65536); while (true) { val n = i.read(b); if (n < 0) break; d.update(b, 0, n) } }; d.digest().joinToString("") { "%02x".format(it) } }
        val meta = JSONObject().put("global", JSONObject().put("core:datatype", "ci16_le").put("core:sample_rate", rate).put("core:version", "1.2.6").put("core:num_channels", 1).put("core:recorder", "Backchatter").put("core:sha512", sum)
            .put("core:description", "${shots.size} snapshots with gaps between them. Each capture segment is one snapshot. Full scale is $full." + if (zero == null) " The times were not kept." else " Times are the phone's clock at the first snapshot plus the radio's own clock."))
            .put("captures", JSONArray().apply { for (s in shots) put(JSONObject().put("core:sample_start", s.start).put("core:frequency", center).apply { val t = at; if (t != null && zero != null && s.us != null) put("core:datetime", Instant.ofEpochMilli(t).plusNanos((s.us - zero) * 1000).toString()) }) })
            .put("annotations", JSONArray()).toString(2).toByteArray()
        entry(out, name, "$name.sigmf-meta", meta.size.toLong()); out.write(meta); pad(out, meta.size.toLong())
        entry(out, name, "$name.sigmf-data", end * 4L); samples().use { it.copyTo(out) }; pad(out, end * 4L)
        out.write(ByteArray(1024))
    }
    private fun samples(): InputStream = object : java.io.FilterInputStream(file.inputStream().buffered(65536)) {
        private var left = end * 4L
        override fun read() = if (left <= 0) -1 else super.read().also { if (it >= 0) left-- }
        override fun read(b: ByteArray, off: Int, len: Int): Int { if (left <= 0) return -1; return super.read(b, off, minOf(len.toLong(), left).toInt()).also { if (it > 0) left -= it } }
    }

    /** The head of a file in a tar archive (POSIX ustar). */
    private fun entry(out: OutputStream, folder: String, name: String, size: Long) {
        val h = ByteArray(512); fun put(at: Int, s: String) = s.toByteArray().copyInto(h, at)
        put(0, name.take(100)); put(100, "0000644\u0000"); put(108, "0000000\u0000"); put(116, "0000000\u0000"); put(124, "%011o\u0000".format(size)); put(136, "%011o\u0000".format((at ?: file.lastModified()) / 1000))
        put(148, "        "); h[156] = '0'.code.toByte(); put(257, "ustar\u000000"); put(345, folder.take(155))
        put(148, "%06o\u0000 ".format(h.sumOf { it.toInt() and 255 })); out.write(h)
    }
    private fun pad(out: OutputStream, size: Long) = out.write(ByteArray(((512 - size % 512) % 512).toInt()))

    companion object {
        private val NAME = Regex("(\\d+(?:-\\d+)?) MHz (\\d+) MSps")
        /** The file that says when each snapshot was taken. */
        fun beside(f: File) = File(f.path + ".idx")
        fun head(source: Int, now: Long) = "1 ${Spectrum.full(source)} $now\n"
        fun line(s: Samples) = "${s.total} ${s.us} ${s.center} ${s.rate}\n"
    }
}
