package app.backchatter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.PipedInputStream
import java.io.PipedOutputStream
import java.net.Socket
import java.security.MessageDigest
import java.util.Base64
import kotlin.concurrent.thread

/**
 * The packets channel's home-first routing (server/PROTOCOL.md, "At home, over plain HTTP", and the WS upgrade). A tiny
 * fake WebSocket server answers the handshake and the opening sign-of-life, so that the two routing fixes can be driven:
 * a home address that won't connect falls back to the domain (fix 1, shared by live and packets), and a home device that
 * can't prove its answer is skipped for the domain (fix 2).
 */
class PacketLinkLanTest {
    private val seal = ByteArray(32) { it.toByte() }
    private val server = Envelope.public(ByteArray(32) { (it + 7).toByte() })
    private val device = "ph_test"
    private val key by lazy { Envelope.answerKey(seal, server, device) }
    private val lan = Address.of("http://192.168.1.5:3333", plain = true)!!
    private val dom = Address.of("https://backchatter.example")!!

    /** A fake WebSocket end: answers the 101 handshake, then each message, with a proof if [prove]. */
    private class Ws(val key: ByteArray, val device: String, val prove: Boolean, val purpose: String = "packets") : Socket() {
        private val toServer = PipedOutputStream(); private val fromServer = PipedInputStream(1 shl 16)
        private val serverIn = PipedInputStream(toServer, 1 shl 16); private val serverOut = PipedOutputStream(fromServer)
        init {
            thread(isDaemon = true) { runCatching { serve() } }
        }
        private fun serve() {
            // The HTTP upgrade request, up to the blank line.
            val head = StringBuilder()
            while (!head.endsWith("\r\n\r\n")) { val c = serverIn.read(); if (c < 0) return; head.append(c.toChar()) }
            val wsKey = Regex("Sec-WebSocket-Key: (\\S+)").find(head)!!.groupValues[1]
            val accept = Base64.getEncoder().encodeToString(MessageDigest.getInstance("SHA-1").digest((wsKey + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").toByteArray()))
            serverOut.write("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: $accept\r\n\r\n".toByteArray())
            serverOut.flush()
            while (true) {
                // A masked binary frame whose header names the id and time.
                val body = frameIn() ?: return
                val hlen = ((body[0].toInt() and 0xff) shl 8) or (body[1].toInt() and 0xff)
                val header = String(body, 2, hlen)
                val id = Regex("\"id\":\"([^\"]+)\"").find(header)!!.groupValues[1]
                val t = Regex("\"time\":(\\d+)").find(header)!!.groupValues[1].toLong()
                val json = "{\"id\":\"$id\"}"
                // The MAC is base64url, like X-BC-Answer and what the server sends (server/PROTOCOL.md, tests/test_lan.py).
                val answer = if (prove) "${Envelope.b64(Envelope.answerMac(key, purpose, device, id, t, 200, json.toByteArray()))}.$json" else json
                frameOut(answer)
            }
        }
        /** Reads one masked client frame and returns its unmasked payload. */
        private fun frameIn(): ByteArray? {
            val a = serverIn.read(); val b = serverIn.read(); if (a < 0 || b < 0) return null
            var n = (b and 127).toLong()
            if (n == 126L) n = ((serverIn.read() shl 8) or serverIn.read()).toLong()
            else if (n == 127L) { n = 0; repeat(8) { n = (n shl 8) or serverIn.read().toLong() } }
            val mask = ByteArray(4) { serverIn.read().toByte() }
            return ByteArray(n.toInt()) { (serverIn.read() xor (mask[it and 3].toInt() and 0xff)).toByte() }
        }
        private fun frameOut(s: String) {
            val p = s.toByteArray(); val o = ByteArrayOutputStream()
            o.write(0x81); o.write(p.size); o.write(p)
            serverOut.write(o.toByteArray()); serverOut.flush()
        }
        override fun getOutputStream() = toServer
        override fun getInputStream() = fromServer
        override fun setSoTimeout(t: Int) {}
        override fun setTcpNoDelay(on: Boolean) {}
        override fun isConnected() = true
        override fun close() { runCatching { toServer.close() }; runCatching { serverOut.close() } }
    }

    private fun peer(hits: IntArray, purpose: String = "packets", home: (() -> Socket)?): Peer =
        Peer(dom, device, server, seal, { ByteArray(0) }, { at, _ ->
            if (at.tls) { hits[0]++; Ws(key, device, prove = true, purpose = purpose) } else home?.invoke() ?: throw java.net.ConnectException("no route")
        }, lan = lan)

    @Test fun `a home that won't connect falls back to the domain`() {
        val hits = intArrayOf(0)
        val p = peer(hits, home = null) // the home dial throws, as on any Wi-Fi that isn't home
        p.openPackets().use { }
        assertEquals("the domain was used instead of the home address escaping", 1, hits[0])
    }

    @Test fun `a home that can't prove its answer is skipped for the domain`() {
        val hits = intArrayOf(0)
        val p = peer(hits, home = { Ws(key, device, prove = false) }) // takes the socket but sends an unproved answer
        p.openPackets().use { }
        assertEquals("the unproved home dropped to the domain", 1, hits[0])
    }

    @Test fun `a home that proves its answer is kept`() {
        val hits = intArrayOf(0)
        val p = peer(hits, home = { Ws(key, device, prove = true) })
        p.openPackets().use { }
        assertEquals("a proved home answer never touches the domain", 0, hits[0])
    }

    // ---- the live copy, whose answers 1.0.0 could not read ----

    @Test fun `live forwarding stays at home when home answers`() {
        val hits = intArrayOf(0)
        peer(hits, "live", home = { Ws(key, device, prove = true, purpose = "live") }).live().use { assertEquals(true, it.home) }
        assertEquals("the domain was not used", 0, hits[0])
    }

    @Test fun `each live answer can be read, so nothing is sent twice`() {
        // Over the domain too: there 1.0.0 took the proof for a part of the JSON, gave up and sent the records again.
        for (home in listOf<(() -> Socket)?>({ Ws(key, device, prove = true, purpose = "live") }, null)) {
            peer(intArrayOf(0), "live", home).live().use { ws -> repeat(3) { org.json.JSONObject(ws.send(listOf("{}")).first).getString("id") } }
        }
    }
}
