package app.backchatter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The raw view's in-memory window stays small: oldest packets leave once it is over its byte or age bound. */
class RecentBufferTest {
    private fun shot(flow: String, us: Long, n: Int) = RecentBuffer.Shot(flow, us, n, ByteArray(n), true)

    @Test fun `the oldest go once the byte bound is passed`() {
        val b = RecentBuffer(maxBytes = 250, maxAgeUs = Long.MAX_VALUE)
        for (i in 0 until 5) b.add(shot("f", i.toLong(), 100)) // 500 bytes offered
        assertTrue("held under the bound", b.bytes() <= 250)
        val left = b.of("f").map { it.us }
        assertEquals("only the newest kept", listOf(3L, 4L), left)
    }

    @Test fun `packets older than the age bound leave`() {
        val b = RecentBuffer(maxBytes = 1 shl 20, maxAgeUs = 1_000_000)
        b.add(shot("f", 0, 40))
        b.add(shot("f", 500_000, 40))
        b.add(shot("f", 1_200_000, 40)) // pushes the 0 one out (1.2s > 1s window), keeps the 0.5s one
        assertEquals(listOf(500_000L, 1_200_000L), b.of("f").map { it.us })
    }

    @Test fun `each flow sees only its own, oldest first, and before a time`() {
        val b = RecentBuffer()
        b.add(shot("a", 10, 40)); b.add(shot("b", 20, 40)); b.add(shot("a", 30, 40))
        assertEquals(listOf(10L, 30L), b.of("a").map { it.us })
        assertEquals(listOf(10L), b.of("a", before = 20).map { it.us })
        assertEquals(10L, b.oldest("a"))
    }
}
