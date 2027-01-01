package app.backchatter

import org.bouncycastle.crypto.AsymmetricCipherKeyPair
import org.bouncycastle.crypto.hpke.HPKE
import org.bouncycastle.crypto.params.X25519PrivateKeyParameters
import org.bouncycastle.crypto.params.X25519PublicKeyParameters
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.security.MessageDigest
import java.util.Base64
import java.util.UUID
import java.util.zip.GZIPInputStream
import java.util.zip.GZIPOutputStream

/** What the phone and the server wrap their messages in. The rules are in server/PROTOCOL.md. */
object Envelope {
    fun b64(b: ByteArray): String = Base64.getUrlEncoder().withoutPadding().encodeToString(b)
    fun unb64(s: String): ByteArray = Base64.getUrlDecoder().decode(s)
    fun sha256(vararg parts: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").run { parts.forEach(::update); digest() }
    fun hex(b: ByteArray) = b.joinToString("") { "%02x".format(it) }

    fun info(purpose: String, device: String, id: String, time: Long) = "backchatter/1 $purpose $device $id $time"
    fun signedText(purpose: String, device: String, id: String, time: Long, body: ByteArray) = "${info(purpose, device, id, time)} ${hex(sha256(body))}".toByteArray()

    private fun suite() = HPKE(HPKE.mode_base, HPKE.kem_X25519_SHA256, HPKE.kdf_HKDF_SHA256, HPKE.aead_CHACHA20_POLY1305)

    fun pair(secret: ByteArray): AsymmetricCipherKeyPair = X25519PrivateKeyParameters(secret, 0).let { AsymmetricCipherKeyPair(it.generatePublicKey(), it) }
    fun public(secret: ByteArray): ByteArray = X25519PrivateKeyParameters(secret, 0).generatePublicKey().encoded

    /** Only the owner of the key [to] can open it. [once] is for checking against fixed examples; otherwise a new key is made each time. */
    fun seal(plain: ByteArray, to: ByteArray, info: String, once: AsymmetricCipherKeyPair? = null): ByteArray {
        require(to.size == 32) { "Wrong key size" }
        val key = X25519PublicKeyParameters(to, 0)
        val c = if (once == null) suite().setupBaseS(key, info.toByteArray()) else suite().setupBaseS(key, info.toByteArray(), once)
        return c.encapsulation + c.seal(ByteArray(0), plain)
    }

    fun open(sealed: ByteArray, secret: ByteArray, info: String): ByteArray {
        if (sealed.size < 48) throw IOException("The answer is cut short")
        return try { suite().setupBaseR(sealed.copyOf(32), pair(secret), info.toByteArray()).open(ByteArray(0), sealed.copyOfRange(32, sealed.size)) }
        catch (e: Exception) { throw IOException("The answer isn’t meant for this phone", e) }
    }

    fun gzip(b: ByteArray): ByteArray = ByteArrayOutputStream(b.size / 3 + 64).also { o -> GZIPOutputStream(o).use { it.write(b) } }.toByteArray()

    /** Refuses anything that grows past [most]. */
    fun gunzip(b: ByteArray, most: Int): ByteArray = GZIPInputStream(ByteArrayInputStream(b)).use { i ->
        val out = ByteArrayOutputStream()
        val buf = ByteArray(16384)
        while (true) { val n = i.read(buf); if (n < 0) break; out.write(buf, 0, n); if (out.size() > most) throw IOException("The answer is too large") }
        out.toByteArray()
    }

    /** Both screens show these. A swapped key changes them. */
    fun digits(server: ByteArray, code: String, sign: ByteArray, seal: ByteArray): String {
        val parts = listOf("backchatter/1 pair".toByteArray(), server, code.toByteArray(), sign, seal)
        val h = sha256(*parts.flatMap { listOf(java.nio.ByteBuffer.allocate(4).putInt(it.size).array(), it) }.toTypedArray())
        return "%06d".format(java.util.Locale.ROOT, java.math.BigInteger(1, h.copyOf(8)).mod(java.math.BigInteger.valueOf(1_000_000)).toInt())
    }

    /** A UUIDv7 that is always the same for the same thing, so sending something twice is harmless. */
    fun uuid(at: Long, salt: String, name: String): String {
        val b = java.nio.ByteBuffer.wrap(sha256("$salt\n$name".toByteArray()))
        return UUID((at shl 16) or 0x7000L or (b.getShort().toLong() and 0xfff), (b.getLong() and 0x3fffffffffffffffL) or Long.MIN_VALUE).toString()
    }
}
