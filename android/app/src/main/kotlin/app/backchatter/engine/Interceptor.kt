package app.backchatter.engine

import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong
import javax.net.ssl.SSLException
import javax.net.ssl.SSLParameters
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory
import kotlin.concurrent.thread

/** One request and its answer. Bodies are kept as sent, up to [Interceptor.KEEP] bytes. */
class Exchange(val id: Long, val at: Long, val uid: Int, val secure: Boolean, val host: String, val port: Int) {
    @Volatile var request = Head("", emptyList())
    @Volatile var requestBody = ByteArray(0)
    @Volatile var requestSize = 0L
    @Volatile var response: Head? = null
    @Volatile var responseBody = ByteArray(0)
    @Volatile var responseSize = 0L
    @Volatile var ms = 0L
    /** edited, dropped, resent, or why it failed. */
    @Volatile var note: String? = null
}

interface Sink {
    fun started(e: Exchange)
    fun finished(e: Exchange)
    /** The app or the server didn't accept the connection in the middle. The next one passes untouched. */
    fun refused(uid: Int, host: String, why: String)
}

/** A message waiting for the owner. [answer] gets the new text, or null to drop it. */
class Held(val id: Long, val exchange: Exchange, val response: Boolean, val text: String, val answer: CompletableFuture<ByteArray?>)

/**
 * Reads the traffic of one chosen app, by answering as the server with a certificate the owner installed.
 * The connection to the real server is checked as strictly as the app would have.
 */
class Interceptor(
    private val ca: Ca,
    private val sink: Sink,
    /** Asked for every connection, so no caller can send a bank or health app through here. */
    private val may: (uid: Int) -> Boolean,
    private val trust: SSLSocketFactory = SSLSocketFactory.getDefault() as SSLSocketFactory,
    /** Sites that stay closed in any app, such as a bank opened in a browser. */
    private val never: (host: String) -> Boolean = { false },
    private val dial: (InetSocketAddress) -> Socket = { Socket().apply { connect(it, 15_000) } },
) {
    private class Origin(val uid: Int, val address: InetSocketAddress, val host: String?)

    private val listener = ServerSocket(0, 200, InetAddress.getByName("127.0.0.1"))
    val address = InetSocketAddress(listener.inetAddress, listener.localPort)
    private val origins = ConcurrentHashMap<Int, Origin>()
    private val ids = AtomicLong(System.currentTimeMillis() * 1000)
    private val pool = Executors.newCachedThreadPool { r -> Thread(r, "intercept").apply { isDaemon = true } }
    private val open = ConcurrentHashMap.newKeySet<Socket>()
    private val skip = ConcurrentHashMap.newKeySet<String>()
    /** "uid host" (and "uid ip") of apps that refused the certificate. Their later connections pass through unread. */
    private val refusedCerts = ConcurrentHashMap.newKeySet<String>()
    val held = ConcurrentHashMap<Long, Held>()
    /** Hosts whose messages wait for the owner. Empty text means every host, null means none. */
    @Volatile var hold: String? = null
    @Volatile var holdAnswers = false

    init { thread(name = "interceptor", isDaemon = true) { while (!listener.isClosed) { val s = try { listener.accept() } catch (_: IOException) { break }; pool.execute { serve(s) } } } }

    fun wants(uid: Int, port: Int, host: String?, ip: String) = may(uid) && (host == null || !never(host)) && (port in TLS || port in PLAIN) && "$uid ${host ?: ip}" !in skip && "$uid $ip" !in skip
    /** True when this app already refused the certificate for this server, so its later connections pass through unread. */
    fun refusedCert(uid: Int, host: String?, ip: String?) = (host != null && "$uid $host" in refusedCerts) || (ip != null && "$uid $ip" in refusedCerts)
    /** Says where the connection that will come from [localPort] was really going. */
    fun expect(localPort: Int, uid: Int, to: InetSocketAddress, host: String?) { origins[localPort] = Origin(uid, to, host) }

    fun close() {
        listener.close()
        held.values.forEach { it.answer.complete(null) }
        open.forEach { runCatching { it.close() } }
        pool.shutdownNow()
    }

    private fun serve(raw: Socket) {
        val o = origins.remove(raw.port)
        open += raw
        var client: Socket = raw
        var server: Socket? = null
        var host = o?.host ?: o?.address?.address?.hostAddress ?: ""
        try {
            if (o == null) return
            raw.tcpNoDelay = true
            raw.soTimeout = 120_000
            val secure = o.address.port in TLS
            if (secure) {
                val s = ca.context({ host = it }) { host }.socketFactory.createSocket(raw, null, raw.port, true) as SSLSocket
                s.useClientMode = false
                s.sslParameters = s.sslParameters.apply { applicationProtocols = arrayOf("http/1.1") }
                try { s.startHandshake() } catch (e: IOException) {
                    skip += "${o.uid} $host"
                    refusedCerts += "${o.uid} $host"
                    if (o.host == null) { skip += "${o.uid} ${o.address.address.hostAddress}"; refusedCerts += "${o.uid} ${o.address.address.hostAddress}" }
                    sink.refused(o.uid, host, "The app doesn’t accept the certificate")
                    return
                }
                client = s
            }
            val up = dial(o.address)
            open += up
            server = if (!secure) up else try { secure(up, host, o.address.port) } catch (e: SSLException) {
                skip += "${o.uid} $host"
                sink.refused(o.uid, host, "The server’s certificate isn’t valid: ${e.message}")
                return
            }
            server.soTimeout = 120_000
            val ci = BufferedInputStream(client.getInputStream(), 16384)
            val si = BufferedInputStream(server.getInputStream(), 16384)
            while (exchange(o, secure, host, ci, client.getOutputStream(), si, server.getOutputStream())) Unit
        } catch (_: IOException) {
        } finally {
            for (s in listOfNotNull(client, raw, server)) { runCatching { s.close() }; open -= s }
        }
    }

    private fun secure(raw: Socket, host: String, port: Int): SSLSocket {
        val s = trust.createSocket(raw, host, port, true) as SSLSocket
        // What isn't set here stays as the socket had it. Written out step by step, so that CodeQL sees the name being checked.
        val p = SSLParameters()
        p.applicationProtocols = arrayOf("http/1.1")
        p.endpointIdentificationAlgorithm = "HTTPS"
        s.sslParameters = p
        s.startHandshake()
        return s
    }

    private class Keep { val out = ByteArrayOutputStream(); val add = { b: ByteArray, n: Int -> if (out.size() < KEEP) out.write(b, 0, minOf(n, KEEP - out.size())) } }

    private fun holds(host: String) = hold?.let { it.isEmpty() || host.contains(it, true) } == true

    private fun exchange(o: Origin, secure: Boolean, tlsHost: String, ci: InputStream, co: OutputStream, si: InputStream, so: OutputStream): Boolean {
        val asked = Http.head(ci) ?: return false
        val host = if (secure) tlsHost else asked["Host"]?.substringBefore(':') ?: tlsHost
        val e = Exchange(ids.incrementAndGet(), System.currentTimeMillis(), o.uid, secure, host, o.address.port)
        // Only what can be unpacked here may come back.
        val upgrade = asked["Upgrade"] != null
        var h = if (asked["Accept-Encoding"] == null) asked else asked.with("Accept-Encoding", "gzip")
        e.request = h
        val kind = Http.requestBody(h)
        val sent = Keep()
        var closes = false
        try {
            if (holds(host) && (h.length ?: 0) < KEEP) {
                e.requestSize = Http.copy(kind, h, ci, null, sent.add)
                e.requestBody = sent.out.toByteArray()
                sink.started(e)
                val before = message(h.without("Transfer-Encoding"), e.requestBody)
                val after = wait(e, false, before) ?: run { e.note = "dropped"; return false }
                val (nh, body) = split(after)
                h = if (body.isEmpty() && kind == Http.Body.NONE) nh else nh.with("Content-Length", "${body.size}")
                if (!after.contentEquals(before)) e.note = "edited"
                e.request = h; e.requestBody = body; e.requestSize = body.size.toLong()
                so.write(h.toString().toByteArray(Charsets.ISO_8859_1)); so.write("\r\n".toByteArray()); so.write(body); so.flush()
            } else {
                sink.started(e)
                so.write(h.toString().toByteArray(Charsets.ISO_8859_1)); so.write("\r\n".toByteArray())
                if (kind == Http.Body.NONE) so.flush()
                if (h["Expect"] != null && kind != Http.Body.NONE) { so.flush(); co.write("HTTP/1.1 100 Continue\r\n\r\n".toByteArray()); co.flush() }
                e.requestSize = Http.copy(kind, h, ci, so, sent.add)
                e.requestBody = sent.out.toByteArray()
            }
            var r = Http.head(si) ?: run { e.note = "The server closed the connection"; return false }
            while (r.status == 100) r = Http.head(si) ?: return false
            e.response = r
            if (r.status == 101 && upgrade) {
                co.write((r.toString() + "\r\n").toByteArray(Charsets.ISO_8859_1)); co.flush()
                e.note = "Live connection, contents not read"
                sink.finished(e)
                tunnel(ci, co, si, so)
                return false
            }
            val got = Keep()
            val rk = Http.responseBody(r, h.method)
            closes = rk == Http.Body.UNTIL_CLOSE || r["Connection"].equals("close", true) || asked["Connection"].equals("close", true)
            if (holdAnswers && holds(host) && rk != Http.Body.UNTIL_CLOSE && (r.length ?: 0) < KEEP) {
                e.responseSize = Http.copy(rk, r, si, null, got.add)
                val body = Http.plain(got.out.toByteArray(), r["Content-Encoding"])
                val shown = r.without("Transfer-Encoding", "Content-Encoding")
                val before = message(shown, body)
                val after = wait(e, true, before) ?: run { e.note = "dropped"; return false }
                val (nh, nb) = split(after)
                if (!after.contentEquals(before)) e.note = "edited"
                e.response = nh; e.responseBody = nb
                co.write((if (rk == Http.Body.NONE) nh else nh.with("Content-Length", "${nb.size}")).toString().toByteArray(Charsets.ISO_8859_1)); co.write("\r\n".toByteArray()); co.write(nb); co.flush()
            } else {
                co.write((r.toString() + "\r\n").toByteArray(Charsets.ISO_8859_1))
                e.responseSize = Http.copy(rk, r, si, co, got.add)
                e.responseBody = got.out.toByteArray()
            }
            co.flush()
            return !closes
        } catch (x: IOException) {
            if (e.note == null) e.note = "Cut off"
            throw x
        } finally {
            e.ms = System.currentTimeMillis() - e.at
            if (e.request.first.isNotEmpty() && e.response?.status != 101) sink.finished(e)
        }
    }

    private fun wait(e: Exchange, response: Boolean, b: ByteArray): ByteArray? {
        val w = Held(ids.incrementAndGet(), e, response, String(b, Charsets.ISO_8859_1), CompletableFuture())
        held[w.id] = w
        sink.started(e)
        return try { w.answer.get(5, TimeUnit.MINUTES) } catch (_: Exception) { b } finally { held.remove(w.id) }
    }

    private fun tunnel(ci: InputStream, co: OutputStream, si: InputStream, so: OutputStream) {
        val t = pool.submit { runCatching { pipe(ci, so) } }
        runCatching { pipe(si, co) }
        t.cancel(true)
    }

    private fun pipe(i: InputStream, o: OutputStream) { val b = ByteArray(8192); while (true) { val n = i.read(b); if (n < 0) return; o.write(b, 0, n); o.flush() } }

    /** Sends one message by itself and reads the answer. */
    fun send(message: ByteArray, secure: Boolean, host: String, port: Int, uid: Int): Exchange {
        val (h0, body) = split(message)
        val h = h0.without("Transfer-Encoding").with("Connection", "close").let { if (it["Accept-Encoding"] == null) it else it.with("Accept-Encoding", "gzip") }
            .let { if (body.isEmpty() && it["Content-Length"] == null) it else it.with("Content-Length", "${body.size}") }
        val e = Exchange(ids.incrementAndGet(), System.currentTimeMillis(), uid, secure, host, port)
        e.request = h; e.requestBody = body; e.requestSize = body.size.toLong(); e.note = "resent"
        try {
            dial(InetSocketAddress(InetAddress.getByName(host), port)).use { raw ->
                raw.soTimeout = 30_000
                val s = if (secure) secure(raw, host, port) else raw
                s.getOutputStream().run { write(h.toString().toByteArray(Charsets.ISO_8859_1)); write("\r\n".toByteArray()); write(body); flush() }
                val i = BufferedInputStream(s.getInputStream())
                var r = Http.head(i) ?: throw IOException("The server closed the connection")
                while (r.status == 100) r = Http.head(i) ?: throw IOException("The server closed the connection")
                e.response = r
                val got = Keep()
                e.responseSize = Http.copy(Http.responseBody(r, h.method), r, i, null, got.add)
                e.responseBody = got.out.toByteArray()
            }
        } catch (x: IOException) { e.note = x.message ?: "Failed" }
        e.ms = System.currentTimeMillis() - e.at
        sink.finished(e)
        return e
    }

    companion object {
        const val KEEP = 2_000_000
        val TLS = setOf(443, 8443)
        val PLAIN = setOf(80, 8000, 8080)

        fun message(h: Head, body: ByteArray) = h.toString().toByteArray(Charsets.ISO_8859_1) + "\r\n".toByteArray() + body

        /** Splits edited text into its head and body. Accepts bare newlines in the head. */
        fun split(b: ByteArray): Pair<Head, ByteArray> {
            for (i in b.indices) {
                if (b[i] != '\n'.code.toByte()) continue
                val two = i + 1 < b.size && b[i + 1] == '\n'.code.toByte()
                val four = i + 2 < b.size && b[i + 1] == '\r'.code.toByte() && b[i + 2] == '\n'.code.toByte()
                if (two || four) return Head.parse(String(b, 0, i, Charsets.ISO_8859_1)) to b.copyOfRange(i + if (two) 2 else 3, b.size)
            }
            return Head.parse(String(b, Charsets.ISO_8859_1)) to ByteArray(0)
        }
    }
}
