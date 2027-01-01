package app.backchatter

import app.backchatter.engine.KeyLog
import app.backchatter.engine.Packet
import app.backchatter.engine.Tls
import app.backchatter.engine.TlsFlow
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.net.InetAddress
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * Builds small captured flows, encrypts their records the way a real peer would, and checks that the flow decryptor
 * matches the client random, derives the keys and opens the application data. The end-to-end path covers reassembly,
 * handshake parsing, key derivation and AEAD, so it is a real match/derive vector, not a unit mock.
 */
class TlsFlowTest {
    private val client = InetAddress.getByName("10.0.0.2")
    private val server = InetAddress.getByName("203.0.113.9")
    private val cr = ByteArray(32) { (it + 1).toByte() }
    private val sr = ByteArray(32) { (it + 100).toByte() }
    private val master = ByteArray(48) { (it * 7 + 3).toByte() }

    // ---- record and packet building ----
    private fun record(type: Int, version: Int, body: ByteArray): ByteArray =
        byteArrayOf(type.toByte(), (version ushr 8).toByte(), version.toByte(), (body.size ushr 8).toByte(), body.size.toByte()) + body

    private fun clientHello(cipher: Int, tls13: Boolean): ByteArray {
        val b = ByteArrayOutputStream()
        b.write(byteArrayOf(0x03, 0x03)); b.write(cr); b.write(0)                    // version, random, sid len 0
        b.write(byteArrayOf(0, 2, (cipher ushr 8).toByte(), cipher.toByte()))        // cipher suites
        b.write(byteArrayOf(1, 0))                                                   // compression
        val ext = ByteArrayOutputStream()
        if (tls13) ext.write(byteArrayOf(0x00, 0x2b, 0, 3, 2, 0x03, 0x04))           // supported_versions list with 0x0304
        b.write(byteArrayOf((ext.size() ushr 8).toByte(), ext.size().toByte())); b.write(ext.toByteArray())
        val body = b.toByteArray()
        return record(22, 0x0301, byteArrayOf(1, 0, (body.size ushr 8).toByte(), body.size.toByte()) + body)
    }

    private fun serverHello(cipher: Int, tls13: Boolean): ByteArray {
        val b = ByteArrayOutputStream()
        b.write(byteArrayOf(0x03, 0x03)); b.write(sr); b.write(0)
        b.write(byteArrayOf((cipher ushr 8).toByte(), cipher.toByte())); b.write(0)
        val ext = ByteArrayOutputStream()
        if (tls13) ext.write(byteArrayOf(0x00, 0x2b, 0, 2, 0x03, 0x04))              // selected version 0x0304
        b.write(byteArrayOf((ext.size() ushr 8).toByte(), ext.size().toByte())); b.write(ext.toByteArray())
        val body = b.toByteArray()
        return record(22, 0x0303, byteArrayOf(2, 0, (body.size ushr 8).toByte(), body.size.toByte()) + body)
    }

    private fun gcm(key: ByteArray, nonce: ByteArray, aad: ByteArray, plain: ByteArray): ByteArray {
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
        c.updateAAD(aad); return c.doFinal(plain)
    }

    private fun seal12(key: ByteArray, fixedIv: ByteArray, seq: Long, type: Int, version: Int, plain: ByteArray): ByteArray {
        val explicit = ByteArray(8) { ((seq ushr (8 * (7 - it))) and 0xff).toByte() }
        val aad = ByteArray(13)
        for (i in 0 until 8) aad[7 - i] = ((seq ushr (8 * i)) and 0xff).toByte()
        aad[8] = type.toByte(); aad[9] = (version ushr 8).toByte(); aad[10] = version.toByte()
        aad[11] = (plain.size ushr 8).toByte(); aad[12] = plain.size.toByte()
        val ct = gcm(key, fixedIv + explicit, aad, plain)
        return record(type, version, explicit + ct)
    }

    private fun chacha(key: ByteArray, nonce: ByteArray, aad: ByteArray, plain: ByteArray): ByteArray {
        val c = Cipher.getInstance("ChaCha20-Poly1305")
        c.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "ChaCha20"), IvParameterSpec(nonce))
        c.updateAAD(aad); return c.doFinal(plain)
    }

    /** Seals a TLS 1.2 ChaCha20-Poly1305 record (RFC 7905): no explicit nonce, nonce = iv XOR seq, AAD length = plain. */
    private fun sealChaCha12(key: ByteArray, iv: ByteArray, seq: Long, type: Int, version: Int, plain: ByteArray): ByteArray {
        val aad = ByteArray(13)
        for (i in 0 until 8) aad[7 - i] = ((seq ushr (8 * i)) and 0xff).toByte()
        aad[8] = type.toByte(); aad[9] = (version ushr 8).toByte(); aad[10] = version.toByte()
        aad[11] = (plain.size ushr 8).toByte(); aad[12] = plain.size.toByte()
        return record(type, version, chacha(key, Tls.nonce(iv, seq), aad, plain))
    }

    private fun seal13(key: ByteArray, iv: ByteArray, seq: Long, innerType: Int, content: ByteArray): ByteArray {
        val plain = content + innerType.toByte()
        val len = plain.size + 16
        val aad = byteArrayOf(23, 0x03, 0x03, (len ushr 8).toByte(), len.toByte())
        val ct = gcm(key, Tls.nonce(iv, seq), aad, plain)
        return record(23, 0x0303, ct)
    }

    private fun pkt(from: InetAddress, fp: Int, to: InetAddress, tp: Int, seq: Int, body: ByteArray): ByteArray =
        Packet.tcp(from, fp, to, tp, seq, 1, 24, 65535, body)

    // ---- TLS 1.2 end to end ----
    @Test fun `tls 1_2 flow is matched, derived and decrypted both ways`() {
        val suite = Tls.suite(0xC02F)!!
        val keys = Tls.keys12(master, cr, sr, suite)
        val req = "GET / HTTP/1.1\r\nHost: x\r\n\r\n".toByteArray()
        val resp = "HTTP/1.1 200 OK\r\n\r\nhi".toByteArray()
        val cstream = clientHello(0xC02F, false) +
            record(20, 0x0303, byteArrayOf(1)) +
            seal12(keys.clientKey, keys.clientIv, 0, 22, 0x0303, ByteArray(16) { 0x14 }) +
            seal12(keys.clientKey, keys.clientIv, 1, 23, 0x0303, req)
        val sstream = serverHello(0xC02F, false) +
            record(20, 0x0303, byteArrayOf(1)) +
            seal12(keys.serverKey, keys.serverIv, 0, 22, 0x0303, ByteArray(16) { 0x14 }) +
            seal12(keys.serverKey, keys.serverIv, 1, 23, 0x0303, resp)
        val packets = listOf(pkt(client, 44000, server, 443, 1000, cstream), pkt(server, 443, client, 44000, 5000, sstream))
        val log = KeyLog.parse("CLIENT_RANDOM ${KeyLog.hex(cr)} ${KeyLog.hex(master)}\n")

        val r = TlsFlow.look(packets, log, quic = false)
        assertTrue(r.reason, r.matched)
        assertEquals("1.2", r.version)
        assertEquals("ECDHE_RSA_AES_128_GCM_SHA256", r.cipher)
        assertEquals("one application record each way", 2, r.records)
        assertEquals(req.size + resp.size, r.bytes)
    }

    // ---- TLS 1.3 end to end, with the handshake-then-application key switch ----
    @Test fun `tls 1_3 flow switches from handshake to application keys and decrypts`() {
        val suite = Tls.suite(0x1301)!!
        val chs = ByteArray(32) { 0x11 }; val shs = ByteArray(32) { 0x22 }
        val cts = ByteArray(32) { 0x33 }; val sts = ByteArray(32) { 0x44 }
        val cKeyH = Tls.keys13(chs, suite); val cKeyA = Tls.keys13(cts, suite)
        val sKeyH = Tls.keys13(shs, suite); val sKeyA = Tls.keys13(sts, suite)
        val resp = "HTTP/1.1 200 OK".toByteArray()
        val cstream = clientHello(0x1301, true) +
            record(20, 0x0303, byteArrayOf(1)) +
            seal13(cKeyH.key, cKeyH.iv, 0, 22, ByteArray(20) { 0x14 }) +           // client Finished (handshake)
            seal13(cKeyA.key, cKeyA.iv, 0, 23, "GET /".toByteArray())              // client app data
        val sstream = serverHello(0x1301, true) +
            record(20, 0x0303, byteArrayOf(1)) +
            seal13(sKeyH.key, sKeyH.iv, 0, 22, ByteArray(30) { 0x0b }) +           // EncryptedExtensions/Cert (handshake)
            seal13(sKeyH.key, sKeyH.iv, 1, 22, ByteArray(20) { 0x14 }) +           // server Finished (handshake)
            seal13(sKeyA.key, sKeyA.iv, 0, 23, resp)                               // server app data
        val packets = listOf(pkt(client, 44000, server, 443, 1000, cstream), pkt(server, 443, client, 44000, 5000, sstream))
        val log = KeyLog.Log(
            mapOf(KeyLog.hex(cr) to KeyLog.Entry().apply {
                secrets["CLIENT_HANDSHAKE_TRAFFIC_SECRET"] = chs; secrets["SERVER_HANDSHAKE_TRAFFIC_SECRET"] = shs
                secrets["CLIENT_TRAFFIC_SECRET_0"] = cts; secrets["SERVER_TRAFFIC_SECRET_0"] = sts
            })
        )
        val r = TlsFlow.look(packets, log, quic = false)
        assertTrue(r.reason, r.matched)
        assertEquals("1.3", r.version)
        assertEquals("one app record each way, handshake records skipped", 2, r.records)
        assertEquals("GET /".length + resp.size, r.bytes)
    }

    // ---- TLS 1.2 ChaCha20-Poly1305 (RFC 7905): right nonce and AAD, no explicit nonce ----
    @Test fun `tls 1_2 chacha20 flow (0xCCA8) is decrypted with the rfc 7905 nonce and aad`() {
        val suite = Tls.suite(0xCCA8)!!
        val keys = Tls.keys12(master, cr, sr, suite)
        assertEquals("chacha write iv is the whole 12-byte nonce", 12, keys.clientIv.size)
        val req = "GET / HTTP/1.1\r\nHost: x\r\n\r\n".toByteArray()
        val resp = "HTTP/1.1 200 OK\r\n\r\nhi".toByteArray()
        val cstream = clientHello(0xCCA8, false) +
            record(20, 0x0303, byteArrayOf(1)) +
            sealChaCha12(keys.clientKey, keys.clientIv, 0, 22, 0x0303, ByteArray(16) { 0x14 }) +
            sealChaCha12(keys.clientKey, keys.clientIv, 1, 23, 0x0303, req)
        val sstream = serverHello(0xCCA8, false) +
            record(20, 0x0303, byteArrayOf(1)) +
            sealChaCha12(keys.serverKey, keys.serverIv, 0, 22, 0x0303, ByteArray(16) { 0x14 }) +
            sealChaCha12(keys.serverKey, keys.serverIv, 1, 23, 0x0303, resp)
        val packets = listOf(pkt(client, 44000, server, 443, 1000, cstream), pkt(server, 443, client, 44000, 5000, sstream))
        val log = KeyLog.parse("CLIENT_RANDOM ${KeyLog.hex(cr)} ${KeyLog.hex(master)}\n")

        val r = TlsFlow.look(packets, log, quic = false)
        assertTrue(r.reason, r.matched)
        assertEquals("1.2", r.version)
        assertEquals("ECDHE_RSA_CHACHA20_POLY1305", r.cipher)
        assertEquals("one application record each way", 2, r.records)
        assertEquals(req.size + resp.size, r.bytes)
    }

    // ---- TLS 1.3 KeyUpdate: records after it open under the next traffic secret ----
    @Test fun `a record after a KeyUpdate opens with the updated traffic secret`() {
        val suite = Tls.suite(0x1301)!!
        val shs = ByteArray(32) { 0x22 }; val sts = ByteArray(32) { 0x44 }
        val sKeyH = Tls.keys13(shs, suite); val sKeyA = Tls.keys13(sts, suite)
        val next = Tls.expandLabel(suite.hash, sts, "traffic upd", ByteArray(0), sts.size)   // application_traffic_secret_1
        val sKeyU = Tls.keys13(next, suite)
        val before = "before update".toByteArray(); val after = "after update".toByteArray()
        val keyUpdate = byteArrayOf(24, 0, 0, 1, 0)                                           // handshake type 24, len 1, update_not_requested
        val cstream = clientHello(0x1301, true)
        val sstream = serverHello(0x1301, true) +
            record(20, 0x0303, byteArrayOf(1)) +
            seal13(sKeyH.key, sKeyH.iv, 0, 22, ByteArray(20) { 0x14 }) +                      // server Finished (handshake)
            seal13(sKeyA.key, sKeyA.iv, 0, 23, before) +                                     // app data, old secret
            seal13(sKeyA.key, sKeyA.iv, 1, 22, keyUpdate) +                                  // KeyUpdate, old secret
            seal13(sKeyU.key, sKeyU.iv, 0, 23, after)                                        // app data, updated secret
        val packets = listOf(pkt(client, 44000, server, 443, 1000, cstream), pkt(server, 443, client, 44000, 5000, sstream))
        val log = KeyLog.Log(mapOf(KeyLog.hex(cr) to KeyLog.Entry().apply {
            secrets["SERVER_HANDSHAKE_TRAFFIC_SECRET"] = shs; secrets["SERVER_TRAFFIC_SECRET_0"] = sts
        }))
        val r = TlsFlow.look(packets, log, quic = false)
        assertTrue(r.reason, r.matched)
        assertEquals("both app records open, across the key change", 2, r.records)
        assertEquals(before.size + after.size, r.bytes)
    }

    @Test fun `a KeyUpdate we can't follow gives the reason rather than failing silently`() {
        val suite = Tls.suite(0x1301)!!
        val shs = ByteArray(32) { 0x22 }; val sts = ByteArray(32) { 0x44 }
        val sKeyH = Tls.keys13(shs, suite); val sKeyA = Tls.keys13(sts, suite)
        val wrong = Tls.keys13(ByteArray(32) { 0x55 }, suite)                                 // not the derived secret
        val keyUpdate = byteArrayOf(24, 0, 0, 1, 0)
        val cstream = clientHello(0x1301, true)
        val sstream = serverHello(0x1301, true) +
            record(20, 0x0303, byteArrayOf(1)) +
            seal13(sKeyH.key, sKeyH.iv, 0, 22, ByteArray(20) { 0x14 }) +
            seal13(sKeyA.key, sKeyA.iv, 0, 23, "before".toByteArray()) +
            seal13(sKeyA.key, sKeyA.iv, 1, 22, keyUpdate) +
            seal13(wrong.key, wrong.iv, 0, 23, "unreadable".toByteArray())                    // encrypted with a secret we can't derive
        val packets = listOf(pkt(client, 44000, server, 443, 1000, cstream), pkt(server, 443, client, 44000, 5000, sstream))
        val log = KeyLog.Log(mapOf(KeyLog.hex(cr) to KeyLog.Entry().apply {
            secrets["SERVER_HANDSHAKE_TRAFFIC_SECRET"] = shs; secrets["SERVER_TRAFFIC_SECRET_0"] = sts
        }))
        val r = TlsFlow.look(packets, log, quic = false)
        assertEquals(TlsFlow.KEY_UPDATE_STOP, r.reason)
    }

    // ---- unmatched reasons ----
    @Test fun `a client random absent from the log is reported, not crashed`() {
        val packets = listOf(pkt(client, 44000, server, 443, 1000, clientHello(0xC02F, false)), pkt(server, 443, client, 44000, 5000, serverHello(0xC02F, false)))
        val r = TlsFlow.look(packets, KeyLog.Log(emptyMap()), quic = false)
        assertFalse(r.matched)
        assertEquals(TlsFlow.NO_CLIENT_RANDOM, r.reason)
        assertEquals("1.2", r.version)
        assertEquals(KeyLog.hex(cr), r.clientRandom)
    }

    @Test fun `an unsupported cipher is reported`() {
        val packets = listOf(pkt(client, 44000, server, 443, 1000, clientHello(0x0005, false)), pkt(server, 443, client, 44000, 5000, serverHello(0x0005, false)))
        val r = TlsFlow.look(packets, KeyLog.Log(emptyMap()), quic = false)
        assertFalse(r.matched)
        assertEquals(TlsFlow.UNSUPPORTED, r.reason)
    }

    @Test fun `quic is reported as not covered`() {
        val r = TlsFlow.look(emptyList(), KeyLog.Log(emptyMap()), quic = true)
        assertFalse(r.matched)
        assertEquals(TlsFlow.QUIC, r.reason)
    }

    @Test fun `tls 1_3 without traffic secrets is reported`() {
        val packets = listOf(pkt(client, 44000, server, 443, 1000, clientHello(0x1301, true)), pkt(server, 443, client, 44000, 5000, serverHello(0x1301, true)))
        val log = KeyLog.Log(mapOf(KeyLog.hex(cr) to KeyLog.Entry().apply { secrets["EXPORTER_SECRET"] = ByteArray(32) }))
        val r = TlsFlow.look(packets, log, quic = false)
        assertFalse(r.matched)
        assertEquals(TlsFlow.TLS13_KEYS, r.reason)
    }
}
