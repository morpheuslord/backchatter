package app.backchatter.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.ByteBuffer
import kotlin.random.Random

class NamesTest {
    @Test fun `reads the server name`() {
        val h = hello("www.example.org")
        assertEquals(Names.Hello.Found("www.example.org"), Names.tls(h, h.size))
        assertSame(Names.Hello.More, Names.tls(h, 40))
    }

    @Test fun `a handshake without a name gives none`() {
        val h = hello(null)
        assertEquals(Names.Hello.Found(null), Names.tls(h, h.size))
        assertSame(Names.Hello.NotTls, Names.tls("GET /".toByteArray(), 5))
    }

    @Test fun `reads a plain host header`() {
        val r = "GET /a HTTP/1.1\r\nAccept: x\r\nHost: Plain.Example:8080\r\n\r\n".toByteArray()
        assertEquals("plain.example", Names.http(r, r.size))
        assertNull(Names.http("SSH-2.0-x\r\nHost: a".toByteArray(), 18))
    }

    @Test fun `an answer names every address it gives`() {
        val b = ByteBuffer.allocate(200)
        b.putShort(7).putShort(0x8180.toShort()).putShort(1).putShort(2).putInt(0)
        b.put(4).put("shop".toByteArray()).put(7).put("example".toByteArray()).put(0).putInt(0x00010001)
        // An alias first, then the address of the alias.
        b.putShort(0xc00c.toShort()).putShort(5).putShort(1).putInt(60).putShort(6).put(3).put("cdn".toByteArray()).putShort(0xc011.toShort())
        b.putShort(0xc01e.toShort()).putShort(1).putShort(1).putInt(60).putShort(4).put(byteArrayOf(203.toByte(), 0, 113, 9))
        val r = Names.dns(b.array(), 0, b.position()).single()
        assertEquals("203.0.113.9", r.first.hostAddress)
        assertEquals("shop.example", r.second)
    }

    @Test fun `broken bytes never throw`() {
        val r = Random(5)
        val h = hello("a.example")
        repeat(20_000) {
            val b = if (it % 2 == 0) r.nextBytes(r.nextInt(1, 300)) else h.copyOf().also { c -> repeat(3) { c[r.nextInt(c.size)] = r.nextInt().toByte() } }
            Names.tls(b, b.size); Names.http(b, b.size); Names.dns(b, 0, b.size); Packet.parse(b, b.size)?.let { p -> if (p.protocol == TCP) p.option(3) }
        }
        assertTrue(true)
    }

    companion object {
        fun hello(host: String?): ByteArray {
            val ext = ByteBuffer.allocate(300)
            ext.putShort(0x0a0a).putShort(0)
            if (host != null) ext.putShort(0).putShort((host.length + 5).toShort()).putShort((host.length + 3).toShort()).put(0).putShort(host.length.toShort()).put(host.toByteArray())
            val body = ByteBuffer.allocate(600)
            body.putShort(0x0303).put(ByteArray(32)).put(32).put(ByteArray(32)).putShort(2).putShort(0x1301).put(1).put(0).putShort(ext.position().toShort()).put(ext.array(), 0, ext.position())
            val n = body.position()
            return ByteBuffer.allocate(9 + n).put(0x16).putShort(0x0301).putShort((n + 4).toShort()).put(1).put(0).putShort(n.toShort()).put(body.array(), 0, n).array()
        }
    }
}
