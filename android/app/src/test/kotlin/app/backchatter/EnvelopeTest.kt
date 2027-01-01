package app.backchatter

import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.net.Socket
import java.security.KeyFactory
import java.security.Signature
import java.security.spec.X509EncodedKeySpec

/** server/vectors/envelope.json has fixed keys and the exact bytes they give. */
class EnvelopeTest {
    private val v = JSONObject(generateSequence(File("").absoluteFile) { it.parentFile }.map { File(it, "server/vectors/envelope.json") }.first { it.exists() }.readText())
    private val k = v.getJSONObject("keys"); private val b = v.getJSONObject("batch")
    private fun key(n: String) = Envelope.unb64(k.getString(n))
    private val info = Envelope.info("batch", b.getString("device"), b.getString("id"), b.getLong("time"))

    @Test fun `gives the exact bytes of the example`() {
        assertEquals(b.getString("info"), info)
        val made = Envelope.seal(Envelope.unb64(b.getString("gzip")), key("server_public"), info, Envelope.pair(key("ephemeral_private")))
        assertEquals(b.getString("envelope"), Envelope.b64(made))
        assertEquals(b.getString("enc"), Envelope.b64(made.copyOf(32)))
        assertEquals(b.getString("body_sha256_hex"), Envelope.hex(Envelope.sha256(made)))
        assertEquals(b.getString("signed_text"), String(Envelope.signedText("batch", b.getString("device"), b.getString("id"), b.getLong("time"), made)))
    }

    @Test fun `opens the example and checks its signature`() {
        val got = Envelope.open(Envelope.unb64(b.getString("envelope")), key("server_private"), info)
        assertEquals(b.getString("line"), String(Envelope.gunzip(got, 10_000)))
        val sign = KeyFactory.getInstance("EC").generatePublic(X509EncodedKeySpec(key("phone_sign_public_spki")))
        assertTrue(Signature.getInstance("SHA256withECDSA").run { initVerify(sign); update(b.getString("signed_text").toByteArray()); verify(Envelope.unb64(b.getString("signature"))) })
    }

    @Test fun `public keys and the six digits match`() {
        assertEquals(k.getString("server_public"), Envelope.b64(Envelope.public(key("server_private"))))
        assertEquals(k.getString("phone_seal_public"), Envelope.b64(Envelope.public(key("phone_seal_private"))))
        val p = v.getJSONObject("pairing")
        assertEquals(p.getString("digits"), Envelope.digits(key("server_public"), p.getString("code"), key("phone_sign_public_spki"), key("phone_seal_public")))
    }

    @Test fun `another purpose, key or a changed byte opens nothing`() {
        val e = Envelope.unb64(b.getString("envelope"))
        assertThrows(IOException::class.java) { Envelope.open(e, key("server_private"), info.replace("batch", "live")) }
        assertThrows(IOException::class.java) { Envelope.open(e, key("phone_seal_private"), info) }
        assertThrows(IOException::class.java) { Envelope.open(e.also { it[60] = (it[60] + 1).toByte() }, key("server_private"), info) }
        assertThrows(IOException::class.java) { Envelope.open(ByteArray(20), key("server_private"), info) }
    }

    @Test fun `a small answer can't unpack into a huge one`() {
        assertThrows(IOException::class.java) { Envelope.gunzip(Envelope.gzip(ByteArray(5_000_000)), 1_000_000) }
    }

    @Test fun `ids are UUIDv7 and stay the same`() {
        val a = java.util.UUID.fromString(Envelope.uuid(1798781095646, "s", "x"))
        assertEquals(7, a.version()); assertEquals(2, a.variant()); assertEquals(1798781095646, a.mostSignificantBits ushr 16)
        assertEquals(a.toString(), Envelope.uuid(1798781095646, "s", "x"))
    }

    @Test fun `only https addresses without extras`() {
        assertEquals("chatter.lab:8443", Address.of("https://chatter.lab:8443/")!!.shown)
        for (x in listOf("http://chatter.lab", "https://a@b.c", "https://a.b/x", "https://a.b?q", "ftp://a", "", "https://")) assertNull(x, Address.of(x))
    }

    @Test fun `takes the code as JSON or as the page shows it`() {
        val key = k.getString("server_public"); val code = "abcdefghij-klmnopqrs_1"
        val a = pairing("{\"backchatter\":1,\"url\":\"https://c.lab\",\"key\":\"$key\",\"code\":\"$code\"}")!!
        val b = pairing("Address\nhttps://c.lab\nCode\n$code\nKey\n$key")!!
        for (x in listOf("backchatter", "url", "key", "code")) assertEquals(a.get(x), b.get(x))
        for (x in listOf("", "hello", "https://c.lab", "https://c.lab $code", "[1]")) assertNull(x, pairing(x))
    }

    /** A server that answers with these bytes whatever it's asked. */
    private class Fixed(answer: String) : Socket() {
        private val i = ByteArrayInputStream(answer.toByteArray(Charsets.ISO_8859_1)); val said = ByteArrayOutputStream()
        override fun getInputStream() = i
        override fun getOutputStream() = said
        override fun setSoTimeout(t: Int) = Unit
        override fun close() = Unit
    }
    private fun call(answer: String) = Peer.call(Address.of("https://a.b")!!, { _, _ -> Fixed(answer) }, "GET", "/x", emptyList(), null, 100)

    @Test fun `reads a proper answer and refuses the rest`() {
        assertArrayEquals("hello".toByteArray(), call("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello"))
        assertArrayEquals("hello".toByteArray(), call("HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n"))
        assertEquals("No", assertThrows(Turned::class.java) { call("HTTP/1.1 409 X\r\nContent-Length: 15\r\n\r\n{\"detail\":\"No\"}") }.why)
        for (x in listOf("", "HTTP/1.1 200 OK\r\nContent-Length: 101\r\n\r\n", "HTTP/1.1 200 OK\r\nContent-Length: -1\r\n\r\n", "HTTP/1.1 200 OK\r\n\r\n" + "x".repeat(101), "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n", "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhel", "SSH-2.0-x\r\n\r\n", "HTTP/1.1 302 Found\r\nLocation: http://x\r\nContent-Length: 0\r\n\r\n"))
            assertThrows(x.take(60), IOException::class.java) { call(x) }
    }
}
