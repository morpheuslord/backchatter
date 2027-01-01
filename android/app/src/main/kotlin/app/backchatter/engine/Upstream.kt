package app.backchatter.engine

import java.io.BufferedInputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import kotlin.concurrent.thread

/**
 * Sends one chosen app's connections to an upstream HTTP proxy, such as Burp, instead of reading them here.
 * For each connection it opens a CONNECT tunnel to the proxy and relays the bytes untouched, so the proxy does
 * its own man in the middle. If the proxy can't be reached, or refuses the tunnel, the connection is dropped and
 * nothing slips past to the real server.
 *
 * It holds a local listener the forwarder redirects to, the same way [Interceptor] does.
 */
class Upstream(
    /** Where the proxy listens, the address and port the owner typed. */
    val proxy: InetSocketAddress,
    /** Asked for every connection, so only the chosen target is sent on. */
    private val may: (uid: Int) -> Boolean,
    /** A connection the proxy couldn't take, with the server it was going to and why. */
    private val onRefused: (host: String, why: String) -> Unit = { _, _ -> },
    private val dial: (InetSocketAddress) -> Socket = { Socket().apply { connect(it, CONNECT_TIMEOUT) } },
) {
    private class Origin(val uid: Int, val address: InetSocketAddress, val host: String?)

    private val listener = ServerSocket(0, 200, InetAddress.getByName("127.0.0.1"))
    val address = InetSocketAddress(listener.inetAddress, listener.localPort)
    private val origins = ConcurrentHashMap<Int, Origin>()
    private val pool = Executors.newCachedThreadPool { r -> Thread(r, "burp").apply { isDaemon = true } }
    private val open = ConcurrentHashMap.newKeySet<Socket>()

    init { thread(name = "upstream", isDaemon = true) { while (!listener.isClosed) { val s = try { listener.accept() } catch (_: IOException) { break }; pool.execute { serve(s) } } } }

    /** Only the chosen target is sent on; every port goes, since the proxy tunnels plain and secure alike. */
    fun wants(uid: Int, @Suppress("UNUSED_PARAMETER") port: Int, @Suppress("UNUSED_PARAMETER") host: String?, @Suppress("UNUSED_PARAMETER") ip: String) = may(uid)

    /** Says where the connection that will come from [localPort] was really going. */
    fun expect(localPort: Int, uid: Int, to: InetSocketAddress, host: String?) { origins[localPort] = Origin(uid, to, host) }

    fun close() {
        listener.close()
        open.forEach { runCatching { it.close() } }
        pool.shutdownNow()
    }

    private fun serve(raw: Socket) {
        val o = origins.remove(raw.port)
        open += raw
        val host = o?.host ?: o?.address?.address?.hostAddress ?: ""
        var up: Socket? = null
        try {
            if (o == null) return
            raw.tcpNoDelay = true
            raw.soTimeout = TIMEOUT
            // Dial the proxy, never the real server: if this fails, the connection simply dies here.
            up = try { dial(proxy) } catch (e: IOException) { onRefused(host, "Burp can’t be reached"); return }
            open += up
            up.tcpNoDelay = true
            up.soTimeout = TIMEOUT
            up.getOutputStream().apply { write(connect(o.host ?: o.address.address.hostAddress ?: "", o.address.port)); flush() }
            val si = BufferedInputStream(up.getInputStream(), 8192)
            val reply = try { Http.head(si) } catch (_: IOException) { null }
            if (reply == null || !accepts(reply.status)) { onRefused(host, why(reply?.status ?: 0)); return }
            tunnel(BufferedInputStream(raw.getInputStream(), 16384), raw.getOutputStream(), si, up.getOutputStream())
        } catch (_: IOException) {
        } finally {
            for (s in listOfNotNull(raw, up)) { runCatching { s.close() }; open -= s }
        }
    }

    private fun tunnel(ci: InputStream, co: OutputStream, si: InputStream, so: OutputStream) {
        val back = pool.submit { runCatching { pipe(si, co) } }
        runCatching { pipe(ci, so) }
        back.cancel(true)
    }

    private fun pipe(i: InputStream, o: OutputStream) { val b = ByteArray(16384); while (true) { val n = i.read(b); if (n < 0) return; o.write(b, 0, n); o.flush() } }

    companion object {
        private const val TIMEOUT = 120_000
        const val CONNECT_TIMEOUT = 10_000

        /** Whether the proxy took the tunnel. Only a 2xx answer counts, so anything else fails closed. */
        fun accepts(status: Int) = status in 200..299

        /** Burp is an HTTP proxy, so it can tunnel TCP and nothing else. Its UDP is dropped, not let around it. */
        fun carries(protocol: Int) = protocol == TCP

        /** A bare IPv6 literal: hex groups and colons, maybe an embedded IPv4. Used to decide whether to bracket it. */
        private val IPV6 = Regex("[0-9A-Fa-f:.]{2,45}")

        /** A plain-word reason the tunnel didn't open, for the screen. */
        fun why(status: Int) = when {
            status == 0 -> "Burp didn’t answer the request"
            status == 407 -> "Burp asked for a proxy password"
            status in 400..499 -> "Burp refused the request ($status)"
            else -> "Burp couldn’t reach the server ($status)"
        }

        /**
         * The CONNECT request that opens a tunnel. The host comes from the network, so CR, LF and spaces are
         * dropped to keep it to one safe line. An IPv6 literal keeps its colons and is wrapped in [brackets]
         * (RFC 7230); a name or IPv4 has any stray colon stripped, since there a colon belongs only before the port.
         */
        fun connect(host: String, port: Int): ByteArray {
            val clean = host.filter { it.code in 0x21..0x7e }.take(253)
            val h = if (clean.contains(':') && IPV6.matches(clean)) "[$clean]"
                    else clean.filter { it != ':' }.ifEmpty { "0.0.0.0" }
            val p = port.coerceIn(1, 65535)
            return "CONNECT $h:$p HTTP/1.1\r\nHost: $h:$p\r\n\r\n".toByteArray(Charsets.ISO_8859_1)
        }

        /** A quick check that something is listening where the owner said, for the screen. */
        fun reachable(host: String, port: Int, timeout: Int = CONNECT_TIMEOUT): Boolean = runCatching {
            Socket().use { it.connect(InetSocketAddress(InetAddress.getByName(host), port), timeout); true }
        }.getOrDefault(false)
    }
}
