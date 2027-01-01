package app.backchatter.engine

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/** The CONNECT framing, the fail-closed decision, and a real relay through a fake proxy on loopback. */
class UpstreamTest {
    private val here = InetAddress.getByName("127.0.0.1")
    private val closeables = ArrayList<AutoCloseable>()
    @After fun down() { closeables.forEach { runCatching { it.close() } } }

    // ---- framing ----

    @Test fun connectLineIsWellFormed() {
        assertEquals("CONNECT shop.example:443 HTTP/1.1\r\nHost: shop.example:443\r\n\r\n", String(Upstream.connect("shop.example", 443), Charsets.ISO_8859_1))
    }

    @Test fun connectStripsInjectionAndClampsPort() {
        // A hostile name can't add headers or a second request line.
        val line = String(Upstream.connect("evil\r\nX-Add: 1 ", 70000), Charsets.ISO_8859_1)
        assertFalse(line.removeSuffix("\r\n\r\n").contains("\r\n\r\n"))
        // CR, LF, ':' and space are all dropped, so the header name can't survive as its own line.
        assertTrue(line.startsWith("CONNECT evilX-Add1:65535 HTTP/1.1\r\n"))
    }

    @Test fun emptyHostFallsBack() {
        assertTrue(String(Upstream.connect("", 443), Charsets.ISO_8859_1).startsWith("CONNECT 0.0.0.0:443 "))
    }

    @Test fun ipv6LiteralIsBracketed() {
        // An IPv6 address keeps its colons and is wrapped, so the proxy reads the address and port right.
        assertEquals(
            "CONNECT [2001:db8::1]:443 HTTP/1.1\r\nHost: [2001:db8::1]:443\r\n\r\n",
            String(Upstream.connect("2001:db8::1", 443), Charsets.ISO_8859_1),
        )
    }

    @Test fun hostnameAndIpv4AreUnchanged() {
        // A name or IPv4 has no colons, so it is passed through bare, never bracketed.
        assertEquals("CONNECT shop.example:80 HTTP/1.1\r\nHost: shop.example:80\r\n\r\n", String(Upstream.connect("shop.example", 80), Charsets.ISO_8859_1))
        assertEquals("CONNECT 192.0.2.7:443 HTTP/1.1\r\nHost: 192.0.2.7:443\r\n\r\n", String(Upstream.connect("192.0.2.7", 443), Charsets.ISO_8859_1))
    }

    // ---- what the proxy can carry ----

    @Test fun burpCarriesOnlyTcp() {
        // TCP is tunnelled; UDP (QUIC on 443 and everything else) can't go through Burp, so the target's is dropped.
        assertTrue(Upstream.carries(TCP))
        assertFalse(Upstream.carries(UDP))
    }

    // ---- fail-closed decision ----

    @Test fun onlyTwoHundredsOpenTheTunnel() {
        assertTrue(Upstream.accepts(200))
        assertTrue(Upstream.accepts(204))
        assertTrue(Upstream.accepts(299))
        for (s in listOf(0, 100, 300, 301, 400, 403, 407, 502, 503)) assertFalse("$s must fail closed", Upstream.accepts(s))
    }

    // ---- real relay on loopback ----

    /** A fake proxy that answers CONNECT with [status] and then, if it accepted, echoes bytes back. */
    private fun fakeProxy(status: String): ServerSocket {
        val s = ServerSocket(0, 50, here); closeables += s
        thread(isDaemon = true) {
            while (!s.isClosed) {
                val c = runCatching { s.accept() }.getOrNull() ?: break
                thread(isDaemon = true) {
                    runCatching {
                        val i = c.getInputStream(); val o = c.getOutputStream()
                        // Read the CONNECT head up to the blank line.
                        val head = StringBuilder()
                        while (!head.endsWith("\r\n\r\n")) { val b = i.read(); if (b < 0) return@runCatching; head.append(b.toChar()) }
                        o.write("HTTP/1.1 $status\r\n\r\n".toByteArray()); o.flush()
                        if (status.startsWith("200")) { val buf = ByteArray(4096); while (true) { val n = i.read(buf); if (n < 0) break; o.write(buf, 0, n); o.flush() } }
                    }
                }
            }
        }
        return s
    }

    private fun upstream(proxy: ServerSocket, refused: LinkedBlockingQueue<String>): Upstream {
        val u = Upstream(InetSocketAddress(here, proxy.localPort), { it == 42 }, { host, why -> refused += "$host $why" })
        closeables += AutoCloseable { u.close() }
        return u
    }

    /** Stands in for the forwarder: binds a local port, tells the upstream where it's really going, then connects. */
    private fun dialVia(u: Upstream, to: InetSocketAddress, host: String?): Socket {
        val c = Socket(); closeables += c
        c.bind(InetSocketAddress(here, 0))
        u.expect(c.localPort, 42, to, host)
        c.connect(u.address)
        return c
    }

    @Test fun acceptedTunnelRelaysBothWays() {
        val refused = LinkedBlockingQueue<String>()
        val u = upstream(fakeProxy("200 Connection established"), refused)
        val c = dialVia(u, InetSocketAddress(here, 443), "shop.example")
        c.getOutputStream().apply { write("ping".toByteArray()); flush() }
        val buf = ByteArray(4); var n = 0
        while (n < 4) { val r = c.getInputStream().read(buf, n, 4 - n); if (r < 0) break; n += r }
        assertEquals("ping", String(buf, 0, n))
        assertTrue(refused.isEmpty())
    }

    @Test fun refusedTunnelClosesClientAndNeverReachesServer() {
        val refused = LinkedBlockingQueue<String>()
        val u = upstream(fakeProxy("502 Bad Gateway"), refused)
        val c = dialVia(u, InetSocketAddress(here, 443), "shop.example")
        // The client connection is dropped: its stream ends without any payload from a real server.
        assertEquals(-1, c.getInputStream().read())
        assertEquals("shop.example Burp couldn’t reach the server (502)", refused.poll(3, TimeUnit.SECONDS))
    }

    @Test fun unreachableProxyFailsClosed() {
        val refused = LinkedBlockingQueue<String>()
        // A proxy address with nothing listening: the dial fails and the connection is dropped.
        val dead = ServerSocket(0, 50, here).use { it.localPort }
        val u = Upstream(InetSocketAddress(here, dead), { it == 42 }, { host, why -> refused += "$host $why" })
        closeables += AutoCloseable { u.close() }
        val c = dialVia(u, InetSocketAddress(here, 443), "shop.example")
        assertEquals(-1, c.getInputStream().read())
        assertEquals("shop.example Burp can’t be reached", refused.poll(3, TimeUnit.SECONDS))
    }
}
