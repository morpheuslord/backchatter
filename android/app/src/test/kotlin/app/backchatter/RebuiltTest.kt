package app.backchatter

import app.backchatter.engine.ACK
import app.backchatter.engine.Packet
import app.backchatter.engine.Pcap
import app.backchatter.engine.SYN
import app.backchatter.engine.TCP
import app.backchatter.engine.UDP
import org.junit.Assert.*
import org.junit.Test
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder

class RebuiltTest {
    private fun temp() = File.createTempFile("rebuilt", ".pcap").apply { deleteOnExit() }

    /** Reads back a legacy pcap: checks the file header and hands each packet's bytes to [each]. */
    private fun read(f: File, each: (Packet) -> Unit) {
        val b = ByteBuffer.wrap(f.readBytes()).order(ByteOrder.LITTLE_ENDIAN)
        assertEquals(0xa1b2c3d4.toInt(), b.int)            // little-endian, microseconds
        assertEquals(2, b.short.toInt()); assertEquals(4, b.short.toInt())
        b.int; b.int
        assertEquals(65535, b.int)                         // snaplen
        assertEquals(Pcap.IP, b.int)                       // bare IP packets
        while (b.remaining() >= 16) {
            b.int; b.int                                   // timestamp seconds, microseconds
            val cap = b.int; b.int                          // captured length, original length
            assertTrue(cap in 0..b.remaining())
            val raw = ByteArray(cap); b.get(raw)
            Packet.parse(raw, cap)?.let(each)
        }
    }

    @Test fun `the file is a valid pcap with a readable request and reply`() {
        val qh = "GET /login?u=bob HTTP/1.1\r\nHost: api.example.com\r\nAccept: */*\r\n"
        val rb = "{\"token\":\"secret123\"}".toByteArray()
        val rh = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 9999\r\nTransfer-Encoding: chunked\r\n"
        val e = Rebuilt.Exchange(at = 1_700_000_000_000, ms = 25, host = "api.example.com", port = 443, qh = qh, qb = ByteArray(0), status = 200, rh = rh, rb = rb)

        val f = temp()
        Pcap(Pcap.IP, Rebuilt.MOST).use { p -> p.open(f); Rebuilt.write(p, listOf(e).iterator()) }

        var banner = ""
        var sawSyn = false
        val toServer = ByteBuffer.allocate(1 shl 16)
        val toClient = ByteBuffer.allocate(1 shl 16)
        read(f) { pk ->
            if (pk.protocol == UDP) banner = String(pk.data.copyOfRange(pk.payload, pk.payload + pk.payloadLength))
            if (pk.protocol == TCP) {
                if (pk.flags == SYN) sawSyn = true
                if (pk.payloadLength > 0) {
                    val seg = pk.data.copyOfRange(pk.payload, pk.payload + pk.payloadLength)
                    (if (pk.dstPort == 443) toServer else toClient).put(seg)
                }
            }
        }

        assertTrue("first packet names the file as rebuilt", banner.contains("REBUILT"))
        assertTrue("a SYN opens the stream", sawSyn)

        val req = String(toServer.array(), 0, toServer.position(), Charsets.ISO_8859_1)
        val resp = String(toClient.array(), 0, toClient.position(), Charsets.ISO_8859_1)

        // The request line, headers and rebuilt marker survive, ended by a blank line.
        assertTrue(req.startsWith("GET /login?u=bob HTTP/1.1\r\n"))
        assertTrue(req.contains("Host: api.example.com\r\n"))
        assertTrue(req.contains("X-Backchatter-Rebuilt: "))
        assertTrue(req.contains("\r\n\r\n"))

        // The reply is well-formed HTTP with the real body and a Content-Length that matches it.
        assertTrue(resp.startsWith("HTTP/1.1 200 OK\r\n"))
        assertFalse("chunked framing is dropped", resp.substringBefore("\r\n\r\n").contains("Transfer-Encoding"))
        assertTrue(resp.contains("Content-Length: ${rb.size}\r\n"))
        val body = resp.substringAfter("\r\n\r\n")
        assertEquals(String(rb, Charsets.ISO_8859_1), body)
        assertTrue("the real decrypted secret is present in the clear", body.contains("secret123"))
    }

    @Test fun `message keeps the head, drops framing and sizes the body`() {
        val head = "POST /x HTTP/1.1\r\nHost: h\r\nContent-Length: 4\r\nTransfer-Encoding: chunked\r\n"
        val out = String(Rebuilt.message(head, "body!".toByteArray()), Charsets.ISO_8859_1)
        assertTrue(out.startsWith("POST /x HTTP/1.1\r\n"))
        assertFalse(out.substringBefore("\r\n\r\n").contains("Transfer-Encoding"))
        assertTrue(out.contains("Content-Length: 5\r\n"))
        assertEquals("body!", out.substringAfter("\r\n\r\n"))
    }
}
