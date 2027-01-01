package app.backchatter

import app.backchatter.engine.Ca
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.spec.ECGenParameterSpec
import java.util.Base64

class HuntTest {
    private val pair = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
    private val cert = Ca.create(pair)
    private val der = cert.encoded

    private fun run(path: String, d: ByteArray): List<Find> { val fs = ArrayList<Find>(); Hunt { fs += it }.blob(path, d); return fs }

    @Test fun findsDerCertAnywhere() {
        // A certificate buried in surrounding bytes is found by its structure, not a name.
        val d = ByteArray(64) { 0x7f } + der + ByteArray(64) { 0x11 }
        val f = run("blob.bin", d)
        assertTrue("a cert is found", f.any { it.kind == "cert" })
        assertEquals(Hunt.sha(der), f.first { it.kind == "cert" }.id)
    }

    @Test fun findsPemCert() {
        val pem = "-----BEGIN CERTIFICATE-----\n" + Base64.getMimeEncoder(64, "\n".toByteArray()).encodeToString(der) + "\n-----END CERTIFICATE-----\n"
        assertTrue(run("a.pem", pem.toByteArray()).any { it.kind == "cert" })
    }

    @Test fun findsXoredCert() {
        // Some apps hide a certificate by XORing every byte. The verdict says how it was found.
        val x = der.copyOf(); for (i in x.indices) x[i] = (x[i].toInt() xor 0x5a).toByte()
        val f = run("hidden", ByteArray(40) + x + ByteArray(40))
        assertTrue("xored cert found", f.any { it.kind == "cert" && it.how.contains("xor") })
    }

    @Test fun findsPinAndStoreHeader() {
        val pin = "backup-pins: sha256/" + "A".repeat(43) + "=\n"
        assertTrue(run("net.txt", pin.toByteArray()).any { it.kind == "pin" })
        val jks = byteArrayOf(0xFE.toByte(), 0xED.toByte(), 0xFE.toByte(), 0xED.toByte()) + ByteArray(40)
        assertEquals("JKS", run("keys.bks", jks).first { it.kind == "store" }.title)
    }

    @Test fun confirmsPinByReverseLookup() {
        // A raw public-key hash embedded in a bundle is matched back to a certificate we hold.
        val spki = MessageDigest.getInstance("SHA-256").digest(cert.publicKey.encoded).joinToString("") { "%02x".format(it) }
        val needle = Base64.getEncoder().encodeToString(spki.chunked(2).map { it.toInt(16).toByte() }.toByteArray()).trimEnd('=')
        val fs = ArrayList<Find>(); Hunt { fs += it }.lookup("bundle", ("noise$needle noise").toByteArray(), mapOf(spki to "Example CA"))
        assertTrue(fs.any { it.kind == "match" && it.title == "Example CA" })
    }

    @Test fun skipsSignatureFilesAndSmallBlobs() {
        assertTrue(run("x", ByteArray(8)).isEmpty())
    }

    @Test fun verdictSeparatesTheThreeCases() {
        assertEquals("read", Decrypt.verdictOf(3, 1, 0, 0, flutter = false, native = false, copy = true)["job"])
        Decrypt.verdictOf(0, 0, 0, 0, flutter = false, native = false, copy = false).let { assertEquals("wait", it["job"]); assertTrue((it["detail"] as String).contains("Install")) }
        assertEquals("The app kept its traffic closed.", Decrypt.verdictOf(0, 0, 5, 0, flutter = true, native = true, copy = true)["title"])
        Decrypt.verdictOf(0, 0, 5, 0, flutter = false, native = false, copy = true).let { assertEquals("wait", it["job"]); assertTrue((it["detail"] as String).contains("not a fault")) }
        assertEquals("stop", Decrypt.verdictOf(0, 0, 0, 2, flutter = false, native = false, copy = true)["job"])
    }
}
