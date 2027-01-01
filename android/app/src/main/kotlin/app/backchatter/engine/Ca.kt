package app.backchatter.engine

import org.bouncycastle.asn1.x500.X500Name
import org.bouncycastle.asn1.x509.AlgorithmIdentifier
import org.bouncycastle.asn1.x509.BasicConstraints
import org.bouncycastle.asn1.x509.ExtendedKeyUsage
import org.bouncycastle.asn1.x509.Extension
import org.bouncycastle.asn1.x509.GeneralName
import org.bouncycastle.asn1.x509.GeneralNames
import org.bouncycastle.asn1.x509.KeyPurposeId
import org.bouncycastle.asn1.x509.KeyUsage
import org.bouncycastle.asn1.x9.X9ObjectIdentifiers
import org.bouncycastle.cert.X509v3CertificateBuilder
import org.bouncycastle.cert.jcajce.JcaX509ExtensionUtils
import org.bouncycastle.cert.jcajce.JcaX509v3CertificateBuilder
import org.bouncycastle.operator.ContentSigner
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.math.BigInteger
import java.net.Socket
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.Principal
import java.security.PrivateKey
import java.security.PublicKey
import java.security.SecureRandom
import java.security.Signature
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.security.spec.ECGenParameterSpec
import java.util.Collections
import java.util.Date
import javax.net.ssl.ExtendedSSLSession
import javax.net.ssl.KeyManager
import javax.net.ssl.SNIHostName
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLEngine
import javax.net.ssl.SSLSocket
import javax.net.ssl.X509ExtendedKeyManager

/** The one certificate authority of this phone. Its key signs, and is never read, so it can stay in secure hardware. */
class Ca(private val key: PrivateKey, val certificate: X509Certificate) {
    private val leaf: KeyPair = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
    private val made: MutableMap<String, X509Certificate> = Collections.synchronizedMap(object : LinkedHashMap<String, X509Certificate>(64, .75f, true) {
        override fun removeEldestEntry(e: Map.Entry<String, X509Certificate>) = size > 500
    })

    /** A certificate for one server name, valid no longer than the authority. */
    fun forHost(host: String): X509Certificate = made.getOrPut(host) {
        val b = builder(X500Name(certificate.subjectX500Principal.name), X500Name("CN=" + host.take(60).replace(Regex("[^A-Za-z0-9.*:-]"), "")), leaf.public, Date(System.currentTimeMillis() - DAY), certificate.notAfter)
        b.addExtension(Extension.subjectAlternativeName, false, GeneralNames(GeneralName(if (host.contains(':') || host.matches(IP)) GeneralName.iPAddress else GeneralName.dNSName, host)))
        b.addExtension(Extension.basicConstraints, true, BasicConstraints(false))
        b.addExtension(Extension.keyUsage, true, KeyUsage(KeyUsage.digitalSignature))
        b.addExtension(Extension.extendedKeyUsage, false, ExtendedKeyUsage(KeyPurposeId.id_kp_serverAuth))
        b.addExtension(Extension.authorityKeyIdentifier, false, JcaX509ExtensionUtils().createAuthorityKeyIdentifier(certificate))
        sign(b, key)
    }

    /** Answers a TLS handshake as whichever server the app asked for. [fallback] is used when it named none. */
    fun context(asked: (String) -> Unit = {}, fallback: () -> String): SSLContext = SSLContext.getInstance("TLS").apply { init(arrayOf<KeyManager>(Keys(asked, fallback)), null, null) }

    private inner class Keys(private val asked: (String) -> Unit, private val fallback: () -> String) : X509ExtendedKeyManager() {
        private fun name(s: Any?): String = ((s as? ExtendedSSLSession)?.requestedServerNames?.firstOrNull() as? SNIHostName)?.asciiName?.also(asked) ?: fallback()
        private fun fits(type: String?) = type == null || type == "EC" || type == "EC_EC" || type.contains("ECDSA")
        override fun chooseServerAlias(type: String?, issuers: Array<out Principal>?, socket: Socket?) = if (fits(type)) name((socket as? SSLSocket)?.handshakeSession) else null
        override fun chooseEngineServerAlias(type: String?, issuers: Array<out Principal>?, engine: SSLEngine?) = if (fits(type)) name(engine?.handshakeSession) else null
        override fun getCertificateChain(alias: String) = arrayOf(forHost(alias), certificate)
        override fun getPrivateKey(alias: String): PrivateKey = leaf.private
        override fun getServerAliases(type: String?, issuers: Array<out Principal>?) = arrayOf(fallback())
        override fun getClientAliases(type: String?, issuers: Array<out Principal>?): Array<String>? = null
        override fun chooseClientAlias(types: Array<out String>?, issuers: Array<out Principal>?, socket: Socket?): String? = null
    }

    companion object {
        private const val DAY = 86_400_000L
        private val IP = Regex("\\d{1,3}(\\.\\d{1,3}){3}")

        /** A new authority for [days] days, signed with [pair], which may live in the Android Keystore. */
        fun create(pair: KeyPair, days: Int = 7, now: Long = System.currentTimeMillis()): X509Certificate {
            val name = X500Name("CN=Backchatter on this phone")
            val b = builder(name, name, pair.public, Date(now - DAY), Date(now + days * DAY))
            b.addExtension(Extension.basicConstraints, true, BasicConstraints(0))
            b.addExtension(Extension.keyUsage, true, KeyUsage(KeyUsage.keyCertSign or KeyUsage.cRLSign))
            b.addExtension(Extension.subjectKeyIdentifier, false, JcaX509ExtensionUtils().createSubjectKeyIdentifier(pair.public))
            return sign(b, pair.private)
        }

        private fun builder(issuer: X500Name, subject: X500Name, key: PublicKey, from: Date, to: Date): X509v3CertificateBuilder =
            JcaX509v3CertificateBuilder(issuer, BigInteger(120, SecureRandom()).setBit(119), from, to, subject, key)

        private fun sign(b: X509v3CertificateBuilder, key: PrivateKey): X509Certificate {
            val out = ByteArrayOutputStream()
            val der = b.build(object : ContentSigner {
                override fun getAlgorithmIdentifier() = AlgorithmIdentifier(X9ObjectIdentifiers.ecdsa_with_SHA256)
                override fun getOutputStream() = out
                override fun getSignature(): ByteArray = Signature.getInstance("SHA256withECDSA").run { initSign(key); update(out.toByteArray()); sign() }
            }).encoded
            return CertificateFactory.getInstance("X.509").generateCertificate(ByteArrayInputStream(der)) as X509Certificate
        }
    }
}
