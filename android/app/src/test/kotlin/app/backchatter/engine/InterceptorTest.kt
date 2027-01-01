package app.backchatter.engine

import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.cert.X509Certificate
import java.security.spec.ECGenParameterSpec
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.zip.GZIPOutputStream
import javax.net.ssl.SNIHostName
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLServerSocket
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory
import javax.net.ssl.TrustManagerFactory
import kotlin.concurrent.thread

/** An app, the interceptor and a real TLS server, all over real sockets. */
class InterceptorTest {
    private fun ca() = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair().let { Ca(it.private, Ca.create(it)) }
    private fun trusting(c: X509Certificate): SSLSocketFactory {
        val ks = KeyStore.getInstance(KeyStore.getDefaultType()).apply { load(null); setCertificateEntry("a", c) }
        val t = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm()).apply { init(ks) }
        return SSLContext.getInstance("TLS").apply { init(null, t.trustManagers, null) }.socketFactory
    }

    private val phone = ca()
    private val world = ca()
    private val here = InetAddress.getByName("127.0.0.1")
    private lateinit var origin: SSLServerSocket
    private lateinit var proxy: Interceptor
    private val done = LinkedBlockingQueue<Exchange>()
    private val refused = LinkedBlockingQueue<String>()
    private val seen = LinkedBlockingQueue<Pair<Head, ByteArray>>()

    @Before fun up() {
        origin = world.context { "shop.example" }.serverSocketFactory.createServerSocket(0, 50, here) as SSLServerSocket
        thread(isDaemon = true) { while (true) { val s = runCatching { origin.accept() }.getOrNull() ?: break; thread(isDaemon = true) { runCatching { answer(s) } } } }
        proxy = Interceptor(phone, object : Sink {
            override fun started(e: Exchange) = Unit
            override fun finished(e: Exchange) { done += e }
            override fun refused(uid: Int, host: String, why: String) { refused += "$host $why" }
        }, { it != 7777 }, trusting(world.certificate), { "bank" in it }) { Socket().apply { connect(InetSocketAddress(here, origin.localPort)) } }
    }
    @After fun down() { proxy.close(); origin.close() }

    private fun answer(s: Socket) {
        val i = s.getInputStream().buffered(); val o = s.getOutputStream()
        while (true) {
            val h = Http.head(i) ?: return
            val b = ByteArrayOutputStream()
            Http.copy(Http.requestBody(h), h, i, null) { a, n -> b.write(a, 0, n) }
            seen += h to b.toByteArray()
            if (h.path == "/zip") {
                val z = ByteArrayOutputStream().also { GZIPOutputStream(it).use { g -> g.write("squeezed".toByteArray()) } }.toByteArray()
                o.write("HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nTransfer-Encoding: chunked\r\n\r\n${Integer.toHexString(z.size)}\r\n".toByteArray()); o.write(z); o.write("\r\n0\r\n\r\n".toByteArray())
            } else o.write("HTTP/1.1 200 OK\r\nContent-Length: ${b.size() + 3}\r\n\r\nok:$b".toByteArray())
            o.flush()
        }
    }

    private fun connect(host: String, port: Int = 443, trust: X509Certificate = phone.certificate): SSLSocket {
        val raw = Socket()
        raw.bind(InetSocketAddress(here, 0))
        proxy.expect(raw.localPort, 10123, InetSocketAddress(here, port), null)
        raw.connect(proxy.address)
        return (trusting(trust).createSocket(raw, host, port, true) as SSLSocket).apply {
            soTimeout = 8000
            sslParameters = sslParameters.apply { serverNames = listOf(SNIHostName(host)); endpointIdentificationAlgorithm = "HTTPS"; applicationProtocols = arrayOf("h2", "http/1.1") }
        }
    }
    private fun SSLSocket.ask(text: String): Pair<Head, String> {
        getOutputStream().write(text.toByteArray()); getOutputStream().flush()
        val i = getInputStream()
        val h = Http.head(i)!!
        val b = ByteArrayOutputStream()
        Http.copy(Http.responseBody(h, text.substringBefore(' ')), h, i, null) { a, n -> b.write(a, 0, n) }
        return h to String(Http.plain(b.toByteArray(), h["Content-Encoding"]))
    }

    @Test fun `reads two requests on one connection and changes nothing`() {
        connect("shop.example").use { s ->
            assertEquals("ok:", s.ask("GET /a?b=1 HTTP/1.1\r\nHost: shop.example\r\n\r\n").second)
            assertEquals("http/1.1", s.applicationProtocol)
            assertEquals("ok:{\"mail\":1}", s.ask("POST /p HTTP/1.1\r\nHost: shop.example\r\nContent-Length: 10\r\n\r\n{\"mail\":1}").second)
        }
        val a = done.poll(3, TimeUnit.SECONDS)!!; val b = done.poll(3, TimeUnit.SECONDS)!!
        assertEquals("/a?b=1", a.request.path); assertEquals(200, a.response!!.status); assertEquals(10123, a.uid); assertEquals("shop.example", a.host)
        assertEquals("{\"mail\":1}", String(b.requestBody)); assertEquals("ok:{\"mail\":1}", String(b.responseBody))
    }

    @Test fun `passes compressed chunks through and can unpack them`() {
        connect("shop.example").use { assertEquals("squeezed", it.ask("GET /zip HTTP/1.1\r\nHost: shop.example\r\nAccept-Encoding: br, gzip\r\n\r\n").second) }
        val e = done.poll(3, TimeUnit.SECONDS)!!
        assertEquals("squeezed", String(Http.plain(e.responseBody, e.response!!["Content-Encoding"])))
        assertEquals("gzip", seen.poll()!!.first["Accept-Encoding"])
    }

    @Test fun `holds a request until the owner sends it, changed`() {
        proxy.hold = ""
        val answer = LinkedBlockingQueue<String>()
        thread { connect("shop.example").use { answer += it.ask("POST /pay HTTP/1.1\r\nHost: shop.example\r\nContent-Length: 8\r\n\r\namount=5").second } }
        val until = System.currentTimeMillis() + 5000
        while (proxy.held.isEmpty() && System.currentTimeMillis() < until) Thread.sleep(20)
        val h = proxy.held.values.single()
        assertTrue(h.text.contains("amount=5"))
        h.answer.complete(h.text.replace("amount=5", "amount=5000").toByteArray())
        assertEquals("ok:amount=5000", answer.poll(5, TimeUnit.SECONDS))
        assertEquals("edited", done.poll(3, TimeUnit.SECONDS)!!.note)
        assertEquals("11", seen.poll()!!.first["Content-Length"])
    }

    @Test fun `an app that refuses the certificate is left alone afterwards`() {
        assertTrue(proxy.wants(10123, 443, "shop.example", "127.0.0.1"))
        connect("shop.example", trust = world.certificate).use { s -> assertTrue(runCatching { s.ask("GET / HTTP/1.1\r\n\r\n") }.isFailure) }
        assertNotNull(refused.poll(3, TimeUnit.SECONDS))
        assertEquals(false, proxy.wants(10123, 443, "shop.example", "1.2.3.4"))
        assertTrue(proxy.wants(10999, 443, "shop.example", "1.2.3.4"))
    }

    @Test fun `a server with the wrong certificate is never trusted`() {
        proxy.close()
        proxy = Interceptor(phone, object : Sink {
            override fun started(e: Exchange) = Unit
            override fun finished(e: Exchange) { done += e }
            override fun refused(uid: Int, host: String, why: String) { refused += why }
        }, { it != 7777 }, trusting(phone.certificate)) { Socket().apply { connect(InetSocketAddress(here, origin.localPort)) } }
        connect("shop.example").use { s -> assertTrue(runCatching { s.ask("GET / HTTP/1.1\r\n\r\n") }.isFailure) }
        assertTrue(refused.poll(3, TimeUnit.SECONDS)!!.contains("isn’t valid"))
        assertEquals(0, seen.size)
    }

    @Test fun `an app that may not be read is never taken`() {
        assertTrue(proxy.wants(1, 443, "shop.example", "1.2.3.4"))
        assertFalse(proxy.wants(7777, 443, "shop.example", "1.2.3.4"))
        // A bank in a browser stays closed, also when its name turns up only in the handshake.
        assertFalse(proxy.wants(1, 443, "my.bank.example", "1.2.3.4"))
        connect("my.bank.example").use { s -> runCatching { s.ask("GET / HTTP/1.1\r\n\r\n") } }
        assertTrue(refused.poll(3, TimeUnit.SECONDS)!!.contains("never read"))
        assertEquals(0, seen.size); assertEquals(0, done.size)
    }

    @Test(timeout = 5000) fun `hostile contents can't hang or crash the search for secrets`() {
        val long = "{\"token\":\"" + "a\\\\".repeat(100_000) + "\"}"
        assertFalse(Secrets.hide(long).first.contains("aaa"))
        for (x in listOf("eyJ", "a", "a.", "lat=1.1111 ", "phone", "\"token\":\"", "9 ")) { val t = x.repeat(400_000 / x.length); Secrets.hide(t); Secrets.personal(t, "contents") }
    }

    @Test fun `hides secrets and puts them back`() {
        val t = "POST /x?token=abc123 HTTP/1.1\r\nAuthorization: Bearer s3cret\r\nCookie: sid=1\r\n\r\n{\"user\":\"a\",\"password\":\"hunter2\"}"
        val (shown, kept) = Secrets.hide(t)
        for (s in listOf("abc123", "s3cret", "sid=1", "hunter2")) assertTrue(s, s !in shown)
        assertEquals(t, Secrets.restore(shown, kept))
        assertEquals(t.replace("\"a\"", "\"b\""), Secrets.restore(shown.replace("\"a\"", "\"b\""), kept))
    }

    @Test fun `hides camelCase and new secret names, and numbers come back without quotes`() {
        val t = "{\"mPin\":\"1111\",\"upiPin\":\"2222\",\"accountNumber\":\"33334444\",\"otp\":567890,\"seed\":\"alpha bravo\",\"aadhaar\":\"999988887777\",\"CVC\":\"321\",\"note\":\"keep me\"}"
        val (shown, kept) = Secrets.hide(t)
        for (s in listOf("1111", "2222", "33334444", "567890", "alpha bravo", "999988887777", "321")) assertTrue(s, s !in shown)
        assertTrue("keep me" in shown)
        assertEquals(t, Secrets.restore(shown, kept))
        // The number value has no quotes around the note, before or after.
        assertTrue("\"otp\":567890" in Secrets.restore(shown, kept))
        assertFalse("\"otp\":\"" in shown)
    }

    @Test fun `new names in forms too`() {
        val (shown, _) = Secrets.hide("/pay?mpin=4321&upi_pin=9999&amount=10")
        for (s in listOf("4321", "9999")) assertTrue(s, s !in shown)
        assertTrue("amount=10" in shown)
    }

    @Test fun `finds personal data`() {
        val f = Secrets.personal("{\"email\":\"ana@mail.example\",\"lat\":12.97160,\"lon\":77.59456,\"gaid\":\"38400000-8cf0-11bd-b23e-10b96e40000d\"}", "body").associate { it.kind to it.value }
        assertEquals("ana@mail.example", f["Email address"]); assertEquals("12.97160, 77.59456", f["Location"]); assertEquals("38400000-8cf0-11bd-b23e-10b96e40000d", f["Advertising ID"])
    }

    @Test fun `splits edited text with bare newlines`() {
        val (h, b) = Interceptor.split("GET / HTTP/1.1\nHost: a\n\nbody".toByteArray())
        assertEquals("a", h["Host"]); assertArrayEquals("body".toByteArray(), b)
    }
}
