package app.backchatter

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin

class AirTest {
    /** A tone at [at] of the width, from -0.5 to 0.5. */
    private fun tone(n: Int, at: Double, loud: Double = 400.0) = ByteBuffer.allocate(n * 4).order(ByteOrder.LITTLE_ENDIAN).apply { for (i in 0 until n) { putShort((loud * cos(2 * PI * at * i)).toInt().toShort()); putShort((loud * sin(2 * PI * at * i)).toInt().toShort()) } }.array()
    private fun top(b: ByteArray) = b.indices.minBy { b[it].toInt() and 255 }
    private fun shot(n: Int, data: ByteArray, us: Long) = Samples(1, true, false, false, n.toLong(), 2_440_000_000, 16_000_000, data.size / 4, 0, data.size / 4, data, us)
    private fun file(name: String, shots: List<Samples>, times: Boolean = true): File {
        val f = File(createTempDir(), name); f.outputStream().use { o -> shots.forEach { o.write(it.data) } }
        if (times) Recording.beside(f).writeText(Recording.head(1, 1_800_000_000_000) + shots.joinToString("") { Recording.line(it) })
        return f
    }
    private fun createTempDir() = kotlin.io.path.createTempDirectory("air").toFile().apply { deleteOnExit() }

    @Test fun `a tone lands on its frequency, as strong as it is`() {
        for (at in listOf(-.25, 0.125, 0.375)) {
            val s = Spectrum.of(tone(4096, at), 512); assertEquals(512, s.size); assertEquals((256 + at * 512).toInt(), top(s))
            // 400 of 512 is 2.1 dB below full.
            assertEquals(4.3, (s[top(s)].toInt() and 255).toDouble(), 1.0)
        }
        assertEquals(64, Spectrum.of(ByteArray(64 * 4), 512).size); assertTrue(Spectrum.of(ByteArray(2048), 512).all { it.toInt() and 255 == 200 || it.toInt() and 255 == 255 })
    }

    @Test fun `a recorded snapshot also gives a spectrum`() {
        val f = Finds(); val d = tone(1024, .25); val half = 2048
        fun part(first: Int, b: ByteArray) = Samples(1, true, false, false, 1, 2_440_000_000, 16_000_000, 1024, first, b.size / 4, b, 5)
        assertNull(f.samples(part(0, d.copyOfRange(0, half)))); assertArrayEquals(d, f.samples(part(half / 4, d.copyOfRange(half, d.size))))
        val s = f.state()["spectrum"] as Map<*, *>; assertEquals(384, top(s["values"] as ByteArray)); assertEquals(16_000_000L, s["rate"]); assertEquals(false, s["loud"])
    }

    @Test fun `a recording opens, and nothing reaches over a gap`() {
        val r = Recording(file("Air 2440 MHz 16 MSps x.cs16", listOf(shot(1, tone(4096, .25), 1000), shot(2, tone(2048, -.25), 201_000))))
        assertEquals(listOf(0, 4096), r.shots.map { it.start }); assertEquals(2_440_000_000, r.center)
        val v = r.view(0, r.total, 0.0, 1.0, 60); val tall = v["tall"] as Int; val b = v["values"] as ByteArray; assertEquals(256, tall)
        for (c in 0 until 60) assertEquals("$c", if (c < 40) tall * 3 / 4 else tall / 4, top(b.copyOfRange(c * tall, (c + 1) * tall)))
        assertTrue((v["wave"] as IntArray).all { it in 395..401 })
        // Closer: an eighth of the width around the tone.
        val z = r.view(100, 400, .6875, .8125, 20); assertEquals(.6875, z["low"] as Double, .001); assertEquals(256, z["tall"]); (z["values"] as ByteArray).let { assertEquals(128, top(it.copyOfRange(0, 256))) }
        r.view(6143, 9999, .99, 2.0, 5); r.view(-5, 0, -1.0, 0.0, 5)
    }

    @Test fun `older recordings and broken ones`() {
        val r = Recording(file("Air 2402-5 MHz 80 MSps 2027-01-02 11.54.01.cs16", listOf(shot(1, tone(16380, .1), 0), shot(2, tone(16380, .1), 0)), times = false))
        assertEquals(listOf(2_402_500_000, 80_000_000), listOf(r.center, r.rate)); assertEquals(2, r.shots.size); assertNull(r.shots[0].us)
        assertThrows(Cant::class.java) { Recording(file("Something.cs16", listOf(shot(1, tone(64, 0.0), 0)), times = false)) }
        // The app stopped while it wrote: the last snapshot is cut, and isn't shown.
        val f = file("Air 2440 MHz 16 MSps x.cs16", listOf(shot(1, tone(4096, .25), 1), shot(2, tone(4096, .25), 2))); f.writeBytes(f.readBytes().copyOf(4096 * 4 + 400))
        assertEquals(1, Recording(f).shots.size)
    }

    @Test fun `SigMF holds what other programs need`() {
        val r = Recording(file("Air 2440 MHz 16 MSps x.cs16", listOf(shot(1, tone(4096, .25), 1000), shot(2, tone(2000, -.25), 201_000)))); val o = ByteArrayOutputStream(); r.sigmf(o); val b = o.toByteArray()
        assertEquals(0, b.size % 512); System.getenv("SIGMF")?.let { File(it).writeBytes(b) }
        val n = String(b, 124, 11).toInt(8); val m = JSONObject(String(b, 512, n)); val c = m.getJSONArray("captures")
        assertEquals("ci16_le", m.getJSONObject("global").getString("core:datatype")); assertEquals(16_000_000, m.getJSONObject("global").getInt("core:sample_rate"))
        assertEquals(listOf(0, 4096), (0 until c.length()).map { c.getJSONObject(it).getInt("core:sample_start") }); assertEquals("2027-01-15T08:00:00.200Z", c.getJSONObject(1).getString("core:datetime"))
    }

    @Test fun `beacons tell what is weak`() {
        fun e(id: Int, hex: String) = id to hex.replace(" ", "").chunked(2).map { it.toInt(16).toByte() }.toByteArray()
        fun g(vararg l: Pair<Int, ByteArray>) = Beacon.read(l.toList()).values.toList()
        assertEquals(listOf(false, false, "none"), g(e(48, "0100 000fac04 0100 000fac04 0100 000fac02 0000")))
        assertEquals(listOf(true, true, "optional"), g(e(48, "0100 000fac02 0200 000fac04 000fac02 0100 000fac02 8000"), e(221, "0050f204 104a")))
        assertEquals(listOf(false, false, "required"), g(e(48, "0100 000fac04 0100 000fac04 0100 000fac08 c000")))
        assertEquals(listOf(true, false, null), g(e(221, "0050f201 0100 0050f202 0100 0050f202 0100 0050f202")))
        assertEquals(listOf(false, false, null), g(e(0, "41"))); assertEquals(listOf(false, false, "none"), g(e(48, "0100"))); g(e(48, "0100 000fac04 ffff"))
    }
}
