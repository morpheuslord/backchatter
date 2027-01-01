package app.backchatter

import app.backchatter.engine.Ca
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.kxml2.io.KXmlParser
import java.io.ByteArrayInputStream
import java.io.File
import java.net.ServerSocket
import java.net.Socket
import java.security.KeyPairGenerator
import java.security.spec.ECGenParameterSpec
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import javax.net.ssl.SSLSocket
import kotlin.concurrent.thread

class CertsTest {
    private val pair = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
    private val ca = Ca(pair.private, Ca.create(pair))
    private fun trust(s: String, target: Int = 35, debug: Boolean = false) = Trust.read(KXmlParser().apply { setInput(s.reader()) }, target, debug) { "own" }

    @Test fun settings() {
        val a = "A".repeat(43) + "="
        val t = trust("""<network-security-config><base-config cleartextTrafficPermitted="true"/>
          <domain-config><domain includeSubdomains="true">example.com</domain><pin-set expiration="2099-01-01"><pin digest="SHA-256">$a</pin></pin-set><trust-anchors><certificates src="@123"/><certificates src="user"/></trust-anchors>
            <domain-config cleartextTrafficPermitted="false"><domain>in.example.com</domain><trust-anchors><certificates src="user" overridePins="true"/></trust-anchors></domain-config></domain-config>
          <domain-config><domain>old.example</domain><pin-set expiration="2001-01-01"><pin digest="SHA-256">$a</pin></pin-set><trust-anchors><certificates src="user"/></trust-anchors></domain-config>
          <debug-overrides><trust-anchors><certificates src="user"/></trust-anchors></debug-overrides></network-security-config>""")
        assertTrue(t.base.clear); assertFalse(t.base.reads); assertEquals(listOf("system"), t.of("other.org").trusts)
        t.of("api.example.com").let { assertEquals(listOf("own", "user"), it.trusts); assertEquals(listOf("sha256/$a"), it.pins); assertFalse(it.reads); assertTrue(it.clear) }
        t.of("in.example.com").let { assertTrue(it.pinned()); assertTrue(it.reads); assertFalse(it.clear) }
        assertTrue(t.of("old.example").reads); assertFalse(t.of("sub.old.example").reads); assertFalse(t.of("notexample.com").pinned())
        assertTrue(trust("<network-security-config><debug-overrides><trust-anchors><certificates src='user'/></trust-anchors></debug-overrides></network-security-config>", debug = true).base.reads)
        assertTrue(trust("<network-security-config/>", 23).base.reads)
    }

    @Test fun inside() {
        val pin = "sha256/" + "b".repeat(43) + "="; val f = File.createTempFile("app", ".apk"); val x = ca.certificate
        ZipOutputStream(f.outputStream()).use { z ->
            fun put(n: String, b: ByteArray) { z.putNextEntry(ZipEntry(n)); z.write(b); z.closeEntry() }
            // The pin lies across the edge of a piece.
            put("classes.dex", ByteArray(65_500) + pin.toByteArray() + ByteArray(70_000) + "Lcom/datatheorem/android/trustkit/TrustKit;".toByteArray())
            put("res/raw/two.pem", (X509.pem(x) + X509.pem(ca.forHost("a.example"))).toByteArray()); put("assets/one.der", x.encoded); put("assets/keys.bks", ByteArray(9)); put("assets/bad.crt", "nothing".toByteArray())
            put("lib/arm64-v8a/libflutter.so", ByteArray(4))
        }
        val i = Inside.look(listOf(f, File("/missing.apk"))); f.delete()
        assertEquals(setOf(pin), i.pins); assertEquals(setOf("trustkit", "flutter"), i.marks); assertEquals(3, i.certificates.size); assertEquals(listOf("assets/keys.bks"), i.stores)
    }

    @Test fun details() {
        val x = ca.forHost("api.example.com"); val m = X509.show(x)
        assertEquals("api.example.com", m["name"]); assertEquals("Backchatter on this phone", m["by"]); assertEquals(listOf("api.example.com"), m["names"]); assertEquals("EC 256", m["key"])
        assertEquals(x, Inside.parse(X509.pem(x).toByteArray()).single())
        assertTrue(X509.covers(x, "API.example.com")); assertFalse(X509.covers(x, "example.com"))
        val w = ca.forHost("*.example.com"); assertTrue(X509.covers(w, "a.example.com")); assertFalse(X509.covers(w, "a.b.example.com")); assertFalse(X509.covers(w, "example.com"))
        assertEquals("Example, Inc.", X509.name("O=Example\\, Inc.,C=US"))
    }

    @Test fun chainFromServer() {
        val s = ServerSocket(0); var asked = ""
        thread(isDaemon = true) { val raw = s.accept(); runCatching { (ca.context({ asked = it }) { "none" }.socketFactory.createSocket(raw, null, raw.port, true) as SSLSocket).apply { useClientMode = false; startHandshake() } } }
        val (l, _) = Certs.ask({ Socket("127.0.0.1", s.localPort) }, "shop.example", s.localPort)
        assertEquals("shop.example", asked); assertEquals(listOf("shop.example", "Backchatter on this phone"), l.map { X509.name(it.subjectX500Principal.name) })
        assertTrue(X509.pin(l[1]) == X509.pin(ca.certificate)); s.close()
    }
}
