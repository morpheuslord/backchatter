package app.backchatter.engine

import org.junit.Assert.*
import org.junit.Test
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder

class PcapTest {
    private fun le(f: File) = ByteBuffer.wrap(f.readBytes()).order(ByteOrder.LITTLE_ENDIAN)
    private fun temp() = File.createTempFile("packets", ".pcap").apply { deleteOnExit() }

    @Test fun `headers, microseconds and packets cut short`() {
        for (link in listOf(Pcap.IP, Pcap.WIFI, Pcap.ZIGBEE)) {
            val f = temp()
            Pcap(link).use { p -> p.open(f); assertTrue(p.packet(byteArrayOf(1, 2, 3, 9, 9), 3, 1_798_761_600_123_456, 1500)); assertEquals(f.run { 24L + 16 + 3 }, p.size) }
            val b = le(f)
            assertEquals(0xa1b2c3d4.toInt(), b.int); assertEquals(2, b.short.toInt()); assertEquals(4, b.short.toInt())
            assertEquals(0, b.int); assertEquals(0, b.int); assertEquals(65535, b.int); assertEquals(link, b.int)
            assertEquals(1_798_761_600, b.int); assertEquals(123_456, b.int); assertEquals(3, b.int); assertEquals(1500, b.int)
            assertEquals(3, b.remaining()); assertEquals(1, b.get().toInt())
        }
    }

    @Test fun `stops at the limit and never leaves half a packet`() {
        val f = temp(); val p = Pcap(most = 24 + 2 * 116)
        p.open(f)
        assertTrue(p.packet(ByteArray(100), 100, 0)); assertTrue(p.packet(ByteArray(100), 100, 0)); assertFalse(p.packet(ByteArray(100), 100, 0))
        // A small one that would fit is refused too, because the gap before it would be invisible.
        assertFalse(p.packet(ByteArray(0), 0, 0)); assertTrue(p.full)
        p.close(); p.close()
        assertEquals(24L + 232, f.length()); assertEquals(2, p.count)
        assertFalse(p.packet(ByteArray(1), 1, 0))
    }

    @Test fun `joins the parts of an interrupted capture`() {
        val a = temp(); val b = temp(); val out = java.io.ByteArrayOutputStream()
        Pcap().use { it.open(a); it.packet(ByteArray(50), 50, 1); it.packet(ByteArray(60), 60, 2) }
        Pcap().use { it.open(b); it.packet(ByteArray(70), 70, 3) }
        a.writeBytes(a.readBytes().copyOf(24 + 66 + 40)) // Android stopped the app in the middle of the second packet
        Pcap.join(listOf(a, b), out)
        assertEquals(24 + 66 + 86, out.size())
    }
}
