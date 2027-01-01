package app.backchatter

import app.backchatter.engine.KeyLog
import app.backchatter.engine.Tls
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The NSS key-log parser and the TLS key schedule, against known vectors. No keys are printed. */
class KeyLogTest {
    private fun hex(s: String) = KeyLog.unhex(s.replace(" ", ""))!!

    private val CR = "a".repeat(64)
    private val MASTER = "b".repeat(96)                 // 48 bytes

    @Test fun `client_random line gives the tls 1_2 master`() {
        val log = KeyLog.parse("CLIENT_RANDOM $CR $MASTER\n")
        assertEquals(1, log.size); assertEquals(1, log.tls12); assertEquals(0, log.tls13)
        assertArrayEquals(hex(MASTER), log.entry(hex(CR))!!.master)
    }

    @Test fun `the five tls 1_3 labels are kept by client random`() {
        val s = "c".repeat(64)                           // 32-byte secret
        val text = buildString {
            for (l in listOf("CLIENT_HANDSHAKE_TRAFFIC_SECRET", "SERVER_HANDSHAKE_TRAFFIC_SECRET", "CLIENT_TRAFFIC_SECRET_0", "SERVER_TRAFFIC_SECRET_0", "EXPORTER_SECRET"))
                append("$l $CR $s\n")
        }
        val e = KeyLog.parse(text).entry(hex(CR))!!
        assertEquals(5, e.secrets.size)
        assertArrayEquals(hex(s), e.secrets["CLIENT_TRAFFIC_SECRET_0"])
    }

    @Test fun `comments, blanks, RSA lines and malformed lines are dropped, never thrown`() {
        val text = """
            # a comment
            RSA 0123 deadbeef
            CLIENT_RANDOM tooShort $MASTER
            CLIENT_RANDOM $CR notHexZZ
            CLIENT_RANDOM $CR b
            CLIENT_RANDOM ${"d".repeat(64)} $MASTER
            garbage line with no structure at all here
        """.trimIndent()
        val log = KeyLog.parse(text)
        assertEquals("only the one good CLIENT_RANDOM survives", 1, log.size)
        assertNull(log.entry(hex(CR)))
    }

    @Test fun `odd hex and absurd input are handled`() {
        assertNull(KeyLog.unhex("abc"))
        assertNull(KeyLog.unhex("zz"))
        assertTrue(KeyLog.parse("").byRandom.isEmpty())
        assertTrue(KeyLog.parse("CLIENT_RANDOM".repeat(100000)).byRandom.isEmpty())
    }

    // ---- TLS 1.2 PRF, the classic P_SHA256 "test label" vector ----
    @Test fun `tls 1_2 prf sha256 matches the known vector`() {
        val secret = hex("9bbe436ba940f017b17652849a71db35")
        val seed = hex("a0ba9f936cda311827a6f796ffd5198c")
        val want = hex(
            "e3f229ba727be17b8d12262055 7cd453c2aab21d07c3d495329b52d4e61edb5a6b301791e90d35c9c9a46b4e14baf9af0fa022f7077def17abfd3797c0564bab4fbc91666e9def9b97fce34f796789baa48082d122ee42c5a72e5a5110fff70187347b66"
        )
        assertArrayEquals(want, Tls.prf12(secret, "test label", seed, 100, "SHA-256"))
    }

    // ---- TLS 1.3 HKDF-Expand-Label, RFC 8448 server handshake key/iv ----
    @Test fun `tls 1_3 expand-label matches rfc 8448`() {
        val secret = hex("b67b7d690cc16c4e75e54213cb2d37b4e9c912bcded9105d42befd59d391ad38")
        val suite = Tls.suite(0x1301)!!
        val keys = Tls.keys13(secret, suite)
        assertArrayEquals(hex("3fce516009c21727d0f2e4e86ee403bc"), keys.key)
        assertArrayEquals(hex("5d313eb2671276ee13000b30"), keys.iv)
    }
}
