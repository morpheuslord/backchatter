package app.backchatter

import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * A hostile app can hand the deep search a zip bomb, megabytes of fake certificate heads, or text that looks like
 * millions of pinned keys. Each of these once ran for a long time or kept enough finds to run the app out of memory.
 * These tests feed the same inputs and check the search stays bound in time, in bytes read, and in finds kept, and
 * that the owner can stop it promptly. Each test passes tight limits so it runs fast; production limits are larger.
 */
class HuntLoad {
    private val mb = 1 shl 20
    private fun ms(f: () -> Unit): Long { val t = System.nanoTime(); f(); return (System.nanoTime() - t) / 1_000_000 }

    // 1 MB of certificate heads that only the slow parser rejects once took 5 s; 48 MB would take minutes.
    @Test(timeout = 20_000) fun timeLimitStopsSlowParsing() {
        val unit = byteArrayOf(0x30, 0x82.toByte(), 0xFF.toByte(), 0xFF.toByte(), 0x30, 0x82.toByte(), 0x10, 0x10, 0x02, 0x01)
        val a = ByteArray(mb) { unit[it % unit.size] }
        val h = Hunt(maxMs = 500L) { }
        val t = ms { h.blob("x", a) }
        assertTrue("stopped near the time limit, took $t ms", t < 8_000)
        assertTrue("result says it hit a limit", h.limited)
    }

    // 8 MB of pin-like text once produced 186,413 finds. The count and kept bytes must stay bound.
    @Test(timeout = 20_000) fun findsAreCapped() {
        val p = ("A".repeat(43) + "= ").toByteArray(); val b = ByteArray(8 * mb) { p[it % p.size] }
        val l = ArrayList<Find>()
        val h = Hunt(maxFinds = 5_000) { l += it }
        h.blob("x", b)
        assertTrue("kept ${l.size} finds, over the cap", l.size <= 5_000)
        assertTrue("result says it hit a limit", h.limited)
    }

    // A 798 KB zip of 20 files of 40 MB zeros once expanded to 800 MB and ran for 52 s.
    @Test(timeout = 30_000) fun totalBytesAreCapped() {
        val z = java.io.ByteArrayOutputStream()
        java.util.zip.ZipOutputStream(z).use { o -> val e = ByteArray(40 * mb); for (i in 1..20) { o.putNextEntry(java.util.zip.ZipEntry("f$i")); o.write(e); o.closeEntry() } }
        val h = Hunt(maxTotal = 64L * mb, maxMs = 20_000L) { }
        val t = ms { h.blob("x.zip", z.toByteArray()) }
        assertTrue("stopped at the byte cap, took $t ms", t < 25_000)
        assertTrue("result says it hit a limit", h.limited)
    }

    // The owner presses Stop: the search ends soon, between files and inside a large one, and says it was stopped.
    @Test(timeout = 20_000) fun stopEndsItPromptly() {
        val big = ByteArray(40 * mb) { 0x30 } // der() walks this byte by byte
        val h = Hunt { }
        Thread { Thread.sleep(200); h.stopped = true }.start()
        val t = ms { h.blob("x", big) }
        assertTrue("ended soon after Stop, took $t ms", t < 10_000)
        assertTrue("result says it was stopped", h.limited && h.why == "stopped")
    }
}
