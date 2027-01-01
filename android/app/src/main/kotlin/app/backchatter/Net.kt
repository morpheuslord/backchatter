package app.backchatter

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.security.KeyStore
import java.security.cert.CertPathValidatorException
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLHandshakeException
import javax.net.ssl.SSLParameters
import javax.net.ssl.SSLPeerUnverifiedException
import javax.net.ssl.SSLSocket
import javax.net.ssl.TrustManagerFactory
import javax.net.ssl.X509TrustManager

/** Connections to the owner's server, over the real network and never through a VPN. */
object Net {
    /** Wi-Fi or a cable first. Mobile data only when it's allowed. */
    fun pick(c: Context, mobile: Boolean): Network? {
        val cm = c.getSystemService(ConnectivityManager::class.java)
        @Suppress("DEPRECATION") val all = cm.allNetworks.mapNotNull { n -> cm.getNetworkCapabilities(n)?.let { n to it } }
            .filter { (_, k) -> k.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) && k.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN) }
        val near = all.firstOrNull { (_, k) -> k.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || k.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) }
        return (near ?: if (mobile) all.firstOrNull() else null)?.first
    }

    /** Android's own certificates, plus those the owner added in Android's settings, for a server that makes its own. */
    private fun trust(own: BooleanArray?): X509TrustManager {
        fun of(k: KeyStore?) = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm()).run { init(k); trustManagers.first { it is X509TrustManager } as X509TrustManager }
        val system = of(null)
        return object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<X509Certificate>, type: String) = throw CertificateException("Not a server")
            override fun checkServerTrusted(chain: Array<X509Certificate>, type: String) {
                try { system.checkServerTrusted(chain, type) } catch (e: CertificateException) {
                    val mine = Certificate.others()
                    if (mine.isEmpty()) throw e
                    of(KeyStore.getInstance(KeyStore.getDefaultType()).apply { load(null); mine.forEachIndexed { i, x -> setCertificateEntry("$i", x) } }).checkServerTrusted(chain, type)
                    own?.set(0, true)
                }
            }
            override fun getAcceptedIssuers(): Array<X509Certificate> = system.acceptedIssuers
        }
    }

    /** Wi-Fi or a cable, where the server's home address can be reached. Mobile data can't, so it's never tried there. */
    fun local(c: Context, n: Network?): Boolean {
        n ?: return false
        val k = c.getSystemService(ConnectivityManager::class.java).getNetworkCapabilities(n) ?: return false
        return k.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || k.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
    }

    fun dial(c: Context, n: Network?, at: Address, own: BooleanArray? = null, connectMs: Int = 10_000): Socket {
        val network = n ?: throw IOException("This phone is offline")
        var last: IOException? = null
        for (ip in network.getAllByName(at.host).take(4)) {
            val s = network.socketFactory.createSocket()
            try {
                s.connect(InetSocketAddress(ip, at.port), connectMs)
                s.soTimeout = 20_000
                s.tcpNoDelay = true
                if (!at.tls) return s
                val ssl = SSLContext.getInstance("TLS").apply { init(null, arrayOf(trust(own)), null) }
                val t = ssl.socketFactory.createSocket(s, at.host, at.port, true) as SSLSocket
                val p = SSLParameters()
                p.endpointIdentificationAlgorithm = "HTTPS"
                t.sslParameters = p
                t.startHandshake()
                // Android skips the line above when the trust check is our own, which looks at the chain only. So the name is checked here.
                if (!javax.net.ssl.HttpsURLConnection.getDefaultHostnameVerifier().verify(at.host, t.session)) throw SSLPeerUnverifiedException(at.host)
                return t
            } catch (e: IOException) { runCatching { s.close() }; last = e; if (e is javax.net.ssl.SSLException) break }
        }
        throw last ?: java.net.UnknownHostException(at.host)
    }

    /** Whether a network is mobile data, so its use can be counted apart from Wi-Fi. */
    fun mobile(c: Context, n: Network?): Boolean {
        n ?: return false
        return c.getSystemService(ConnectivityManager::class.java).getNetworkCapabilities(n)?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true
    }

    /** What went wrong, in words the owner can act on. */
    fun why(e: Throwable): String = when {
        e is Cant -> e.message!!
        e is Turned -> when {
            "clock" in e.why -> "This phone’s clock is more than 10 minutes off. Check the time in Android’s settings."
            e.status == 401 -> "Your server doesn’t know this phone any more. Pair again."
            e.status == 409 -> "Confirm the six digits on the server too"
            e.status == 429 -> "The server asks for a pause. It goes on by itself."
            e.status in 300..399 -> "The address leads somewhere else. Check the domain your server uses."
            e.status == 404 -> "There is no Backchatter server at this address"
            e.status >= 500 -> "The server has a problem of its own (${e.status}). It goes on by itself."
            else -> "The server said no (${e.status})"
        }
        e is SSLPeerUnverifiedException -> "The server’s certificate is for another name"
        e is SSLHandshakeException && generateSequence(e as Throwable) { it.cause }.take(8).any { it is CertificateException || it is CertPathValidatorException } -> "This phone doesn’t trust the server’s certificate. If the server makes its own, add its root.crt in Android’s settings under Security, Install a certificate, CA certificate."
        e is javax.net.ssl.SSLException -> "No secure connection to the server"
        e is java.net.UnknownHostException -> "The server’s name can’t be found on this network"
        e is java.net.SocketTimeoutException || e is java.net.ConnectException || e is java.net.NoRouteToHostException -> "The server doesn’t answer. Is it on, and are you on the same network?"
        else -> "The connection to the server broke off"
    }
}
