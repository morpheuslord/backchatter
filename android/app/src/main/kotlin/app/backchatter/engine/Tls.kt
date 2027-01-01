package app.backchatter.engine

import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec
import org.bouncycastle.crypto.modes.ChaCha20Poly1305
import org.bouncycastle.crypto.params.AEADParameters
import org.bouncycastle.crypto.params.KeyParameter

/**
 * The TLS key schedule and record decryption used to open captured packets with secrets from a key log. Pure, so it is
 * tested on its own against known vectors. Nothing here ever logs a key.
 *
 * TLS 1.2 (RFC 5246, RFC 5288/7905): the master secret and the two randoms give a key block through the PRF; each
 * AEAD record carries its own explicit nonce. TLS 1.3 (RFC 8446): a traffic secret gives the key and iv through
 * HKDF-Expand-Label, and the per-record nonce is the iv XOR the record sequence number.
 */
object Tls {
    /** An AEAD cipher suite we can open: its code, key length, whether it is ChaCha20, and the PRF/HKDF hash. */
    class Suite(val code: Int, val name: String, val keyLen: Int, val chacha: Boolean, val hash: String)

    private val SUITES = listOf(
        // TLS 1.3
        Suite(0x1301, "TLS_AES_128_GCM_SHA256", 16, false, "SHA-256"),
        Suite(0x1302, "TLS_AES_256_GCM_SHA384", 32, false, "SHA-384"),
        Suite(0x1303, "TLS_CHACHA20_POLY1305_SHA256", 32, true, "SHA-256"),
        // TLS 1.2 ECDHE AEAD
        Suite(0xC02B, "ECDHE_ECDSA_AES_128_GCM_SHA256", 16, false, "SHA-256"),
        Suite(0xC02C, "ECDHE_ECDSA_AES_256_GCM_SHA384", 32, false, "SHA-384"),
        Suite(0xC02F, "ECDHE_RSA_AES_128_GCM_SHA256", 16, false, "SHA-256"),
        Suite(0xC030, "ECDHE_RSA_AES_256_GCM_SHA384", 32, false, "SHA-384"),
        Suite(0xCCA8, "ECDHE_RSA_CHACHA20_POLY1305", 32, true, "SHA-256"),
        Suite(0xCCA9, "ECDHE_ECDSA_CHACHA20_POLY1305", 32, true, "SHA-256"),
        Suite(0x009C, "RSA_AES_128_GCM_SHA256", 16, false, "SHA-256"),
        Suite(0x009D, "RSA_AES_256_GCM_SHA384", 32, false, "SHA-384"),
    )
    private val BY_CODE = SUITES.associateBy { it.code }
    fun suite(code: Int): Suite? = BY_CODE[code]

    // ---- HMAC and hashing ----

    private fun hmac(hash: String, key: ByteArray, msg: ByteArray): ByteArray =
        Mac.getInstance(mac(hash)).apply { init(SecretKeySpec(if (key.isEmpty()) ByteArray(1) else key, mac(hash))) }.doFinal(msg)

    private fun mac(hash: String) = if (hash == "SHA-384") "HmacSHA384" else "HmacSHA256"
    private fun hashLen(hash: String) = if (hash == "SHA-384") 48 else 32

    // ---- TLS 1.2 PRF (RFC 5246 section 5) ----

    /** PRF(secret, label, seed) = P_hash(secret, label || seed), truncated to [n] bytes. */
    fun prf12(secret: ByteArray, label: String, seed: ByteArray, n: Int, hash: String): ByteArray {
        val ls = label.toByteArray(Charsets.US_ASCII) + seed
        val out = ByteArray(n)
        var a = hmac(hash, secret, ls)                                   // A(1)
        var at = 0
        while (at < n) {
            val block = hmac(hash, secret, a + ls)
            val take = minOf(block.size, n - at)
            block.copyInto(out, at, 0, take)
            at += take
            a = hmac(hash, secret, a)                                    // A(i+1)
        }
        return out
    }

    /** The two directions' AEAD key and fixed iv for a TLS 1.2 session. */
    class Keys12(val clientKey: ByteArray, val serverKey: ByteArray, val clientIv: ByteArray, val serverIv: ByteArray)

    /**
     * The key block for a TLS 1.2 AEAD suite. AEAD suites carry no MAC key, so the block is just the two write keys and
     * the two fixed ivs. For AES-GCM the iv is 4 bytes (RFC 5288); for ChaCha20-Poly1305 it is the whole 12-byte write
     * iv (RFC 7905), which there is no explicit per-record nonce. The seed for key expansion is server||client random.
     */
    fun keys12(master: ByteArray, clientRandom: ByteArray, serverRandom: ByteArray, suite: Suite): Keys12 {
        val fixedIv = if (suite.chacha) 12 else 4
        val need = suite.keyLen * 2 + fixedIv * 2
        val block = prf12(master, "key expansion", serverRandom + clientRandom, need, suite.hash)
        var o = 0
        val ck = block.copyOfRange(o, o + suite.keyLen); o += suite.keyLen
        val sk = block.copyOfRange(o, o + suite.keyLen); o += suite.keyLen
        val ci = block.copyOfRange(o, o + fixedIv); o += fixedIv
        val si = block.copyOfRange(o, o + fixedIv)
        return Keys12(ck, sk, ci, si)
    }

    // ---- TLS 1.3 key schedule (RFC 8446 section 7) ----

    /** HKDF-Expand (RFC 5869) over [hash]. */
    fun hkdfExpand(hash: String, prk: ByteArray, info: ByteArray, n: Int): ByteArray {
        val out = ByteArray(n)
        var t = ByteArray(0); var at = 0; var i = 1
        while (at < n) {
            t = hmac(hash, prk, t + info + i.toByte())
            val take = minOf(t.size, n - at)
            t.copyInto(out, at, 0, take); at += take; i++
        }
        return out
    }

    /** HKDF-Expand-Label(secret, label, context, length) with the "tls13 " prefix (RFC 8446 section 7.1). */
    fun expandLabel(hash: String, secret: ByteArray, label: String, context: ByteArray, n: Int): ByteArray {
        val full = "tls13 $label".toByteArray(Charsets.US_ASCII)
        val info = ByteArray(2 + 1 + full.size + 1 + context.size)
        info[0] = (n ushr 8).toByte(); info[1] = n.toByte()
        info[2] = full.size.toByte()
        full.copyInto(info, 3)
        var o = 3 + full.size
        info[o++] = context.size.toByte()
        context.copyInto(info, o)
        return hkdfExpand(hash, secret, info, n)
    }

    /** The key and 12-byte iv a TLS 1.3 traffic secret protects its records with. */
    class Keys13(val key: ByteArray, val iv: ByteArray)

    fun keys13(secret: ByteArray, suite: Suite): Keys13 =
        Keys13(expandLabel(suite.hash, secret, "key", ByteArray(0), suite.keyLen), expandLabel(suite.hash, secret, "iv", ByteArray(0), 12))

    // ---- AEAD record decryption ----

    /** The per-record nonce for TLS 1.3 and for the implicit part of TLS 1.2: the iv with the sequence number XORed into its tail. */
    fun nonce(iv: ByteArray, seq: Long): ByteArray {
        val n = iv.copyOf()
        for (i in 0 until 8) n[n.size - 1 - i] = (n[n.size - 1 - i].toInt() xor ((seq ushr (8 * i)).toInt() and 0xff)).toByte()
        return n
    }

    /**
     * Opens one AEAD record. [ct] is the ciphertext with its 16-byte tag at the end; [aad] is the additional data the
     * sender authenticated. Returns the plaintext, or null when the tag does not verify (wrong key, or not this record).
     */
    fun open(chacha: Boolean, key: ByteArray, nonce: ByteArray, aad: ByteArray, ct: ByteArray, off: Int = 0, len: Int = ct.size - off): ByteArray? = try {
        if (chacha) {
            // Bouncy Castle's ChaCha20-Poly1305 as a class, not a looked-up cipher name: same result as the platform
            // provider (checked against it on many messages), and a changed tag throws InvalidCipherTextException,
            // which the catch below turns into null. Avoids a getInstance("ChaCha20-Poly1305") string.
            val c = ChaCha20Poly1305()
            c.init(false, AEADParameters(KeyParameter(key), 128, nonce, aad))
            val out = ByteArray(c.getOutputSize(len))
            val n = c.processBytes(ct, off, len, out, 0)
            c.doFinal(out, n)
            out
        } else {
            val c = Cipher.getInstance("AES/GCM/NoPadding")
            c.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
            c.updateAAD(aad); c.doFinal(ct, off, len)
        }
    } catch (_: Exception) { null }

    /**
     * Opens one TLS 1.2 AEAD record fragment, with the seq/type/version/plaintext-length AAD both constructions share.
     *
     * AES-GCM (RFC 5288): the fragment is `explicit_nonce(8) || ciphertext || tag(16)`, and the nonce is the 4-byte
     * fixed iv followed by that explicit nonce.
     *
     * ChaCha20-Poly1305 (RFC 7905): there is NO explicit nonce, so the fragment is `ciphertext || tag(16)`, and the
     * 12-byte nonce is the 12-byte write iv XORed with the record sequence number (big-endian, left-padded to 12).
     */
    fun open12(suite: Suite, key: ByteArray, fixedIv: ByteArray, seq: Long, type: Int, version: Int, fragment: ByteArray): ByteArray? {
        val explicit = if (suite.chacha) 0 else 8
        if (fragment.size < explicit + 16) return null
        val nonce = if (suite.chacha) nonce(fixedIv, seq) else fixedIv + fragment.copyOfRange(0, 8)
        val plainLen = fragment.size - explicit - 16
        val aad = ByteArray(13)
        for (i in 0 until 8) aad[7 - i] = ((seq ushr (8 * i)) and 0xff).toByte()
        aad[8] = type.toByte(); aad[9] = (version ushr 8).toByte(); aad[10] = version.toByte()
        aad[11] = (plainLen ushr 8).toByte(); aad[12] = plainLen.toByte()
        return open(suite.chacha, key, nonce, aad, fragment, explicit, fragment.size - explicit)
    }

    /**
     * Opens one TLS 1.3 record. [record] is the whole record including its 5-byte header; the AAD is that header and
     * the nonce is the traffic iv XORed with [seq]. The returned plaintext still ends with its inner content type and
     * any padding; [innerType] strips them.
     */
    fun open13(suite: Suite, key: ByteArray, iv: ByteArray, seq: Long, record: ByteArray): ByteArray? {
        if (record.size < 5 + 16) return null
        val aad = record.copyOfRange(0, 5)
        return open(suite.chacha, key, nonce(iv, seq), aad, record, 5, record.size - 5)
    }

    /** The inner content type of a decrypted TLS 1.3 record and its content: the last non-zero byte is the type. */
    fun inner(plain: ByteArray): Pair<Int, ByteArray>? {
        var end = plain.size - 1
        while (end >= 0 && plain[end].toInt() == 0) end--
        if (end < 0) return null
        return (plain[end].toInt() and 0xff) to plain.copyOfRange(0, end)
    }
}
