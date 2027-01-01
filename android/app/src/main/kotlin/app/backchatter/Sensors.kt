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

    /** Listens above what people hear, for beacons. Sound is measured and thrown away, never kept. */
    @SuppressLint("MissingPermission")
    fun sound(c: Context, job: Job): Outcome {
        val size = maxOf(AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT), N * 4)
        // Unprocessed keeps the high tones. Phones without it get the next plainest source.
        val r = listOf(MediaRecorder.AudioSource.UNPROCESSED, MediaRecorder.AudioSource.VOICE_RECOGNITION, MediaRecorder.AudioSource.MIC).firstNotNullOfOrNull { from ->
            AudioRecord(from, RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, size).let { if (it.state == AudioRecord.STATE_INITIALIZED) it else { it.release(); null } }
        } ?: throw Cant("The microphone is in use")
        val sum = DoubleArray(N / 2)
        var n = 0
        var silent = true
        try {
            r.startRecording()
            val b = ShortArray(N)
            val end = System.currentTimeMillis() + 15_000
            while (!job.stopped && System.currentTimeMillis() < end) {
                var got = 0
                while (got < N) { val k = r.read(b, got, N - got); if (k <= 0) break; got += k }
                if (got < N) break
                if (silent) silent = b.all { it.toInt() == 0 }
                val p = power(b)
                for (i in p.indices) sum[i] += p[i]
                n++
                if (n % 3 == 0) job.say(mapOf("part" to 1 - (end - System.currentTimeMillis()) / 15_000.0, "bars" to bars(p, 1)))
            }
        } finally { runCatching { r.stop() }; r.release() }
        if (n == 0) throw Cant("The microphone gave no sound")
        // Android hands out pure silence when the microphone is switched off. That must not count as quiet.
        if (silent) throw Cant("The microphone gives only silence. Turn on microphone access in Android’s quick settings.")
        val (khz, over) = loudest(sum, n)
        val beacon = over > 18
        return Outcome(
            if (beacon) "leak" else "ok", if (beacon) "Beacon at $khz kHz" else "Quiet above 17 kHz",
            mapOf("bars" to bars(sum, n), "khz" to if (beacon) khz else null, "over" to over.roundToInt()),
            if (beacon) listOf(Finding("sound:${khz.roundToInt()}", "leak", "Something plays a sound you can’t hear", "$khz kHz, ${over.roundToInt()} dB over the noise.", "Shops and ads use such sounds to recognise phones. Take the microphone away from apps that don’t need it.")) else emptyList(),
        )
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
        val all = ArrayList<Int>()
        val l = object : SensorEventListener {
            var last = 0L
            override fun onAccuracyChanged(s: Sensor, a: Int) = Unit
            override fun onSensorChanged(e: SensorEvent) {
                if (e.timestamp - last < 100_000_000) return
                last = e.timestamp
                val v = sqrt(e.values[0] * e.values[0] + e.values[1] * e.values[1] + e.values[2] * e.values[2]).roundToInt()
                val recent = synchronized(all) { if (all.size < 3100) all += v; all.takeLast(150) }
                job.say(mapOf("ut" to v, "values" to recent, "start" to synchronized(all) { all.take(10).average().roundToInt() }))
            }
        }
        sm.registerListener(l, s, SensorManager.SENSOR_DELAY_UI)
        job.rest(300_000)
        sm.unregisterListener(l)
        val v = synchronized(all) { all.toList() }
        if (v.isEmpty()) throw Cant("The magnetometer gave nothing")
        val start = v.take(10).average().roundToInt()
        return Outcome("none", "Highest ${v.max()} µT", mapOf("values" to v, "start" to start, "max" to v.max()))
    }
}
