package app.backchatter

import android.annotation.SuppressLint
import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.log10
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

object Sensors {
    private const val RATE = 48_000
    private const val N = 4096

    /** Listens above what people hear, for beacons, until stopped. Sound is measured and thrown away, never kept. */
    @SuppressLint("MissingPermission")
    fun sound(c: Context, store: Store, job: Job): Outcome {
        val size = maxOf(AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT), N * 4)
        // Unprocessed keeps the high tones. Phones without it get the next plainest source.
        val r = listOf(MediaRecorder.AudioSource.UNPROCESSED, MediaRecorder.AudioSource.VOICE_RECOGNITION, MediaRecorder.AudioSource.MIC).firstNotNullOfOrNull { from ->
            AudioRecord(from, RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, size).let { if (it.state == AudioRecord.STATE_INITIALIZED) it else { it.release(); null } }
        } ?: throw Cant("The microphone is in use")
        val sum = DoubleArray(N / 2); var n = 0
        // Judged in pieces of 3 seconds, so that a beacon that plays for a moment isn't lost in a long quiet evening.
        val piece = DoubleArray(N / 2); var m = 0
        val now = DoubleArray(N / 2); var k = 0
        val ear = Beacon(); var peak: List<Int>? = null; var silent = 0
        try {
            r.startRecording()
            val b = ShortArray(N)
            while (job.on) {
                var got = 0
                while (got < N) { val x = r.read(b, got, N - got); if (x <= 0) break; got += x }
                if (got < N) { if (n == 0) break; job.end("It ended because another app took the microphone"); break }
                // Android hands out pure silence when the microphone is switched off or Backchatter isn't open. That must not count as quiet.
                if (b.all { it.toInt() == 0 }) { if (++silent == 24) job.say(mapOf("now" to "The microphone gives only silence")); continue }
                silent = 0
                val p = power(b)
                for (i in p.indices) { sum[i] += p[i]; piece[i] += p[i]; now[i] += p[i] }
                n++; m++; k++
                if (k == 3) {
                    val bars = bars(now, k); now.fill(0.0); k = 0
                    peak = peak?.zip(bars, ::maxOf) ?: bars
                    job.say(mapOf("bars" to bars, "peak" to peak, "khz" to ear.khz, "over" to ear.over.roundToInt(), "now" to if (ear.khz == null) "Nothing above 17 kHz so far" else "A tone you can’t hear"))
                }
                if (m == 35) { val (hz, over) = loudest(piece, m); piece.fill(0.0); m = 0; if (ear.add(hz, over)) job.find(store, finding(ear)) }
            }
        } finally { runCatching { r.stop() }; r.release() }
        if (n == 0) throw Cant(if (silent > 0) "The microphone gives only silence. Turn on microphone access in Android’s quick settings." else "The microphone gave no sound")
        val khz = ear.khz
        return Outcome(
            if (khz != null) "leak" else "ok", if (khz != null) "Beacon at $khz kHz" else "Quiet above 17 kHz",
            mapOf("bars" to bars(sum, n), "peak" to peak, "khz" to khz, "over" to (if (khz != null) ear.over else loudest(sum, n).second).roundToInt()), if (khz != null) listOf(finding(ear)) else emptyList(),
        )
    }

    private fun finding(e: Beacon) = Finding("sound:${e.khz!!.roundToInt()}", "leak", "Something plays a sound you can’t hear", "${e.khz} kHz, ${e.over.roundToInt()} dB over the noise.", "Shops and ads use such sounds to recognise phones. Take the microphone away from apps that don’t need it.")

    /** Says beacon once the same high tone stood out in 3 pieces. A jingling key does it in one. */
    internal class Beacon {
        private val loud = ArrayList<Pair<Double, Double>>()
        var khz: Double? = null; private set
        var over = 0.0; private set
        /** True when this piece settles it, or makes it clearer. */
        fun add(hz: Double, by: Double): Boolean {
            if (by <= 18) return false
            loud += hz to by
            if (loud.size > 1000) loud.removeAt(0)
            val same = loud.filter { kotlin.math.abs(it.first - hz) < .25 }
            if (same.size < 3 || by < over) return false
            khz = same.maxBy { it.second }.first; over = same.maxOf { it.second }
            return true
        }
    }

    private fun db(v: Double, n: Int) = 10 * log10(v / n + 1e-9)

    /** The strongest tone people can't hear, in kHz, and how many dB it stands over its surroundings. */
    internal fun loudest(sum: DoubleArray, n: Int): Pair<Double, Double> {
        val hz = RATE.toDouble() / N
        val high = (17_500 / hz).toInt()..(22_500 / hz).toInt()
        val floor = high.map { db(sum[it], n) }.sorted()[high.count() / 2]
        val top = high.maxBy { sum[it] }
        return (top * hz / 100).roundToInt() / 10.0 to db(sum[top], n) - floor
    }

    /** 96 bars from 0 to 24 kHz, in dB. */
    internal fun bars(p: DoubleArray, n: Int) = List(96) { i -> db((i * p.size / 96 until (i + 1) * p.size / 96).maxOf { p[it] }, n).roundToInt() }

    /** How strong each tone is, from 4096 samples. */
    internal fun power(x: ShortArray): DoubleArray {
        val re = DoubleArray(N) { x[it] * (.5 - .5 * cos(2 * PI * it / (N - 1))) }
        val im = DoubleArray(N)
        var j = 0
        for (i in 1 until N) { var bit = N shr 1; while (j and bit != 0) { j = j xor bit; bit = bit shr 1 }; j = j or bit; if (i < j) { val t = re[i]; re[i] = re[j]; re[j] = t } }
        var len = 2
        while (len <= N) {
            val a = -2 * PI / len; val wr = cos(a); val wi = sin(a)
            for (i in 0 until N step len) {
                var cr = 1.0; var ci = 0.0
                for (k in i until i + len / 2) {
                    val m = k + len / 2
                    val tr = re[m] * cr - im[m] * ci; val ti = re[m] * ci + im[m] * cr
                    re[m] = re[k] - tr; im[m] = im[k] - ti; re[k] += tr; im[k] += ti
                    val t = cr * wr - ci * wi; ci = cr * wi + ci * wr; cr = t
                }
            }
            len = len shl 1
        }
        return DoubleArray(N / 2) { (re[it] * re[it] + im[it] * im[it]) / N }
    }

    /** Runs until stopped, and tells how much stronger the field got than where it started. */
    fun magnet(c: Context, job: Job): Outcome {
        val sm = c.getSystemService(SensorManager::class.java)
        val s = sm.getDefaultSensor(Sensor.TYPE_MAGNETIC_FIELD) ?: throw Cant("This phone has no magnetometer")
        val lately = ArrayDeque<Int>(); val first = ArrayList<Int>()
        // The whole run in at most 1000 points: each keeps the highest of its stretch, so no peak is lost.
        val all = ArrayList<Int>(); var every = 1; var n = 0; var top = 0; var max = 0
        val l = object : SensorEventListener {
            var last = 0L
            override fun onAccuracyChanged(s: Sensor, a: Int) = Unit
            override fun onSensorChanged(e: SensorEvent) {
                if (e.timestamp - last < 100_000_000) return
                last = e.timestamp
                val v = sqrt(e.values[0] * e.values[0] + e.values[1] * e.values[1] + e.values[2] * e.values[2]).roundToInt()
                synchronized(all) {
                    lately += v; if (lately.size > 150) lately.removeFirst()
                    if (first.size < 10) first += v
                    max = maxOf(max, v); top = maxOf(top, v)
                    if (++n == every) { all += top; n = 0; top = 0 }
                    if (all.size >= 1000) { val half = all.chunked(2) { it.max() }; all.clear(); all += half; every *= 2 }
                    job.say(mapOf("ut" to v, "values" to lately.toList(), "start" to first.average().roundToInt(), "max" to max))
                }
            }
        }
        sm.registerListener(l, s, SensorManager.SENSOR_DELAY_UI)
        try { while (job.rest(1000)) { /* the listener does the work */ } } finally { sm.unregisterListener(l) }
        return synchronized(all) {
            if (n > 0) all += top
            if (all.isEmpty()) throw Cant("The magnetometer gave nothing")
            Outcome("none", "Highest $max µT", mapOf("values" to all.toList(), "start" to first.average().roundToInt(), "max" to max))
        }
    }
}
