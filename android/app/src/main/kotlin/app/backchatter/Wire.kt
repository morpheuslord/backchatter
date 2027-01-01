package app.backchatter

import app.backchatter.engine.Head
import app.backchatter.engine.Http
import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.io.DataInputStream
import java.io.IOException
import java.net.Socket
import java.net.URI
import java.security.SecureRandom
import java.util.Base64
import java.util.UUID

/** Where the server is. Only https, because the protocol allows nothing else. */
class Address private constructor(val url: String, val host: String, val port: Int, val tls: Boolean) {
    val shown get() = url.substringAfter("://")
    companion object {
        fun of(url: String, plain: Boolean = false): Address? = runCatching {
            val u = URI(url.trim().trimEnd('/'))
            val tls = u.scheme.equals("https", true)
            val host = u.host?.trim('[', ']')
            if ((tls || plain && u.scheme == "http") && !host.isNullOrEmpty() && u.rawUserInfo == null && u.rawPath.isNullOrEmpty() && u.rawQuery == null && u.rawFragment == null && u.port != 0 && u.port <= 65535)
                Address("${u.scheme.lowercase()}://${u.rawAuthority}", host, if (u.port > 0) u.port else if (tls) 443 else 80, tls) else null
        }.getOrNull()
    }
}

/** The pairing code as JSON. Takes what the QR code holds, or the address, code and key as the server's page shows them. */
fun pairing(text: String): org.json.JSONObject? {
    val t = text.trim().take(2000)
    runCatching { return org.json.JSONObject(t) }
    val url = Regex("https?://[^\\s,]+").find(t) ?: return null
    val words = Regex("[A-Za-z0-9_-]{16,}").findAll(t.removeRange(url.range)).map { it.value }.toList()
    val key = words.singleOrNull { it.length == 43 } ?: return null
    val code = words.singleOrNull { it.length == 22 } ?: return null
    return org.json.JSONObject().put("backchatter", 1).put("url", url.value).put("key", key).put("code", code)
}

/** The server answered, and it wasn't yes. */
class Turned(val status: Int, val why: String) : IOException("$status $why")

/** A LAN answer that carried no valid X-BC-Answer: it proves nothing, so the caller drops to the domain. */
class NotOurs : IOException("The answer on the home network couldn’t be proved")

/** The connection stood, and no answer came in time. */
class Silent : IOException("The server doesn’t answer")

/** One paired server: signs, seals and reads its answers. Knows nothing about Android, so it can be tried anywhere. */
class Peer(
    val at: Address, private val device: String, private val server: ByteArray, private val secret: ByteArray,
    private val sign: (ByteArray) -> ByteArray, private val dial: (Address, Int) -> Socket, private val now: () -> Long = System::currentTimeMillis,
    /** The home address to try first when it's known and the phone is on the local network, else null. */
    private val lan: Address? = null,
) {
    /** The shared key that proves a plain-http answer came from this server. Derived once, kept in memory only. */
    private val answerKey: ByteArray by lazy { Envelope.answerKey(secret, server, device) }

    /** The home address first, then the domain. Over the domain TLS proves the server; over home the X-BC-Answer does. */
    private fun routes() = if (lan != null && silent[lan.url]?.let { System.nanoTime() - it < SILENT_NS } != true) listOf(lan, at) else listOf(at)

    /** Something at the home address took the connection and then said nothing. Waiting for it every time would hold all
     *  sending up, so for a few minutes only the domain is used. */
    private fun note(e: Exception) { if (e is Silent && lan != null) silent[lan.url] = System.nanoTime() }

    private fun signed(purpose: String, id: String, time: Long, body: ByteArray) = listOf(
        "X-BC-Device" to device, "X-BC-Id" to id, "X-BC-Time" to "$time", "X-BC-Signature" to Envelope.b64(sign(Envelope.signedText(purpose, device, id, time, body))),
    )

    /**
     * One signed request whose plain-JSON answer is proved by its X-BC-Answer. Home first, then the domain. Over home a
     * missing or wrong proof, any 401, and in fact every answer but a proved 200 is treated as "not this server" and
     * drops to the domain, so a home answer can never refuse the phone or get it removed. Over the domain TLS is enough.
     */
    private fun fetch(purpose: String, method: String, path: String, id: String, time: Long, body: ByteArray?, most: Int): ByteArray {
        val headers = signed(purpose, id, time, body ?: ByteArray(0))
        val routes = routes()
        var last: IOException? = null
        for ((k, at) in routes.withIndex()) {
            val home = at === lan; val more = k < routes.lastIndex
            try {
                val r = exchange(at, dial, method, path, headers, body, most, if (home) HOME_CONNECT else 10_000, if (home) homeAnswer else 60_000)
                if (home) {
                    if (r.status != 200 || !Envelope.answerOk(r.answer, answerKey, purpose, device, id, time, r.status, r.body)) throw NotOurs()
                    return r.body
                }
                if (r.status != 200) throw Turned(r.status, detail(r.body))
                return r.body
            } catch (e: IOException) { last = e; if (home && more) { note(e); continue } else throw e }
        }
        throw last ?: IOException("The server doesn’t answer")
    }

    /** Returns the server's receipt and how many bytes went out. */
    fun batch(lines: List<String>): Pair<String, Int> {
        val id = UUID.randomUUID().toString(); val t = now()
        val body = Envelope.seal(Envelope.gzip(lines.joinToString("\n").toByteArray()), server, Envelope.info("batch", device, id, t))
        if (body.size > MOST) throw Turned(413, "Too large")
        return String(fetch("batch", "POST", "/ingest/v1/batches", id, t, body, 4 shl 20)) to body.size
    }

    /** The parts of a file that the server lacks. None when it has all of it. */
    fun file(sha: String, parts: Int): List<Int> {
        val o = org.json.JSONObject(String(fetch("file:$sha", "GET", "/ingest/v1/files/$sha", UUID.randomUUID().toString(), now(), null, 50_000)))
        return if (o.getBoolean("known")) missing(o, parts) else List(parts) { it }
    }

    /** Sends one part. Returns the ones that are still missing. */
    fun part(sha: String, n: Int, size: Long, parts: Int, b: ByteArray): List<Int> {
        val id = UUID.randomUUID().toString(); val t = now()
        val body = Envelope.seal(b, server, Envelope.info("part:$sha:$n", device, id, t))
        return missing(org.json.JSONObject(String(fetch("part:$sha:$n", "PUT", "/ingest/v1/files/$sha/$n?size=$size&parts=$parts", id, t, body, 50_000))), parts)
    }

    private fun missing(o: org.json.JSONObject, parts: Int): List<Int> {
        if (o.getBoolean("complete")) return emptyList()
        val l = o.getJSONArray("missing").let { a -> List(a.length()) { a.getInt(it) } }.distinct()
        if (l.isEmpty() || l.any { it !in 0 until parts }) throw IOException("The server’s answer can’t be read")
        return l
    }

    /**
     * sessions, tags or approvals. The answer is a sealed envelope with no X-BC-Answer, so it can't be proved on the
     * home network; it always goes over the domain, where TLS proves the server.
     */
    fun ask(what: String): String {
        val id = UUID.randomUUID().toString(); val t = now()
        val got = call(at, dial, "GET", "/ingest/v1/$what", signed(what, id, t, ByteArray(0)), null, 8 shl 20)
        return String(Envelope.gunzip(Envelope.open(got, secret, Envelope.info("re:$what", device, id, t)), 24 shl 20))
    }

    fun approve(ident: String, number: Int?): String {
        require(ident.length <= 80 && ident.all { it.isLetterOrDigit() && it.code < 128 || it == '-' || it == '_' }) { "Odd id" }
        val body = "{\"number\":$number}".toByteArray()
        return String(fetch("approve:$ident", "POST", "/ingest/v1/approvals/$ident", UUID.randomUUID().toString(), now(), body, 20_000))
    }

    /**
     * Opens the live copy. Home first, then proved by a sign-of-life whose MAC must check out. A home copy that can't
     * be opened or proved drops to the domain, so it can never refuse or remove the phone.
     */
    fun live(): Live {
        val (s, i, home) = upgrade("/ingest/v1/live", "live", skipHome = false)
        val live = Live(s, i, home)
        if (!home) return live.also { it.send(emptyList()) }
        try { live.send(emptyList()); live.proven(); return live } catch (e: Exception) { if (e is java.net.SocketTimeoutException) note(Silent()); runCatching { live.close() } }
        val (s2, i2, _) = upgrade("/ingest/v1/live", "live", skipHome = true)
        return Live(s2, i2, false).also { it.send(emptyList()) }
    }

    /**
     * Opens the packets channel, framed like the live copy but with the purpose "packets". Home first, then proved by an
     * empty sign-of-life whose MAC must check out, exactly as [live] does once. A home device that takes the connection
     * but can't prove itself drops to the domain, so it can never hold up the packets or take them over.
     */
    fun openPackets(): PacketLink {
        val (s, i, home) = upgrade("/ingest/v1/packets", "packets", skipHome = false)
        val live = Live(s, i, home); val link = PacketLink(live)
        if (!home) return link
        try { link.beat(); live.proven(); return link } catch (e: Exception) { if (e is java.net.SocketTimeoutException) note(Silent()); runCatching { link.close() } }
        val (s2, i2, _) = upgrade("/ingest/v1/packets", "packets", skipHome = true)
        return PacketLink(Live(s2, i2, false))
    }

    /**
     * What the server already keeps on disk for a run. A proved 200 gives the number (0 when the server has none). A
     * refusal (503, 429, any non-200) or an unproved home answer (NotOurs) THROWS, so the caller ends the attempt and
     * reconnects rather than mistaking a refusal for a backwards `have` and abandoning the run (see Packets.pump).
     */
    fun packetsHave(run: String): Int {
        require(Regex("[0-9a-fA-F-]{1,64}").matches(run)) { "Odd run" }
        val id = UUID.randomUUID().toString(); val t = now()
        return org.json.JSONObject(String(fetch("packets:$run", "GET", "/ingest/v1/packets/$run", id, t, null, 50_000))).optInt("have", 0)
    }

    /**
     * Opens the channel at [path]. Home first when it's known, unless [skipHome]; if opening the home copy fails, the
     * domain follows. Returns the socket, the stream and whether it is the home network (where answers carry a MAC).
     */
    private fun upgrade(path: String, purpose: String, skipHome: Boolean): Triple<Socket, DataInputStream, Boolean> {
        val routes = if (skipHome) listOf(at) else routes()
        var err: Exception? = null
        for ((k, at) in routes.withIndex()) {
            val home = at === lan; val more = k < routes.lastIndex
            // The home dial sits inside the try, so that a home address that doesn't answer (any Wi-Fi but home) falls
            // back to the domain instead of the exception escaping. fetch() already does this.
            var s: Socket? = null
            try {
                val sock = dial(at, if (home) HOME_CONNECT else 10_000).also { s = it }
                sock.soTimeout = if (home) homeAnswer else 30_000
                val key = Base64.getEncoder().encodeToString(ByteArray(16).also(SecureRandom()::nextBytes))
                sock.getOutputStream().write(head("GET", path, at, signed(purpose, UUID.randomUUID().toString(), now(), ByteArray(0)) + listOf("Upgrade" to "websocket", "Connection" to "Upgrade", "Sec-WebSocket-Version" to "13", "Sec-WebSocket-Key" to key, "X-BC-Mac" to "1")))
                val i = sock.getInputStream().buffered()
                val h = Http.head(i) ?: throw IOException("The server hung up")
                if (h.status != 101) throw Turned(h.status, "No channel")
                val want = Base64.getEncoder().encodeToString(java.security.MessageDigest.getInstance("SHA-1").digest((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").toByteArray()))
                if (h["Sec-WebSocket-Accept"] != want || h["Sec-WebSocket-Extensions"] != null) throw IOException("The server answered with something else")
                return Triple(sock, DataInputStream(i), home)
            } catch (e: Exception) {
                runCatching { s?.close() }; err = e
                if (home && more) { if (s != null && e is java.net.SocketTimeoutException) note(Silent()); continue } else throw e
            }
        }
        throw err ?: IOException("The server doesn’t answer")
    }

    /** A small WebSocket client. One message out, one answer back. Over [home] every answer must carry the MAC. */
    inner class Live(private val s: Socket, private val i: DataInputStream, val home: Boolean) : Closeable {
        private val random = SecureRandom()

        /** Sends one batch and waits for its answer. No lines means a sign of life. Returns the answer and the size. */
        fun send(lines: List<String>): Pair<String, Int> {
            val id = UUID.randomUUID().toString(); val t = now()
            val body = Envelope.seal(Envelope.gzip(lines.joinToString("\n").toByteArray()), server, Envelope.info("live", device, id, t))
            if (body.size > MOST) throw Turned(413, "Too large")
            val head = "{\"id\":\"$id\",\"time\":$t,\"sig\":\"${Envelope.b64(sign(Envelope.signedText("live", device, id, t, body)))}\"}".toByteArray()
            frame(2, byteArrayOf((head.size shr 8).toByte(), head.size.toByte()) + head + body)
            return proved("live", id, t, text()).also { if (id !in it && "\"error\"" !in it) throw IOException("The server sent something unreadable") } to body.size
        }

        /** Sends one already-built message under [purpose] and does not wait. Returns its id and time. */
        fun post(purpose: String, raw: ByteArray): Pair<String, Long> {
            val id = UUID.randomUUID().toString(); val t = now()
            val body = Envelope.seal(Envelope.gzip(raw), server, Envelope.info(purpose, device, id, t))
            if (body.size > MOST) throw Turned(413, "Too large")
            val head = "{\"id\":\"$id\",\"time\":$t,\"sig\":\"${Envelope.b64(sign(Envelope.signedText(purpose, device, id, t, body)))}\"}".toByteArray()
            frame(2, byteArrayOf((head.size shr 8).toByte(), head.size.toByte()) + head + body)
            return id to t
        }

        /** It is our server, so from now on it may take its time. */
        fun proven() { s.soTimeout = 30_000 }

        /** The next answer exactly as it arrived, MAC and all. */
        fun raw(): String = text()

        /**
         * Strips and, on the home network, checks the MAC of a live answer for the message with [id]/[time]. An answer
         * that is only JSON is the server's own error over the domain, but proves nothing over the home network.
         */
        fun proved(purpose: String, id: String, time: Long, text: String): String {
            val json = Envelope.openMac(text, answerKey, purpose, device, id, time)
            if (home) return json ?: throw NotOurs()
            return json ?: text
        }

        private fun frame(op: Int, b: ByteArray) {
            val o = ByteArrayOutputStream(b.size + 14)
            o.write(0x80 or op)
            when { b.size < 126 -> o.write(0x80 or b.size); b.size < 65536 -> { o.write(0x80 or 126); o.write(b.size shr 8); o.write(b.size) }; else -> { o.write(0x80 or 127); for (k in 7 downTo 0) o.write((b.size.toLong() shr (8 * k)).toInt()) } }
            val mask = ByteArray(4).also(random::nextBytes)
            o.write(mask)
            o.write(ByteArray(b.size) { (b[it].toInt() xor mask[it and 3].toInt()).toByte() })
            synchronized(s) { s.getOutputStream().run { write(o.toByteArray()); flush() } }
        }

        private fun text(): String {
            val out = ByteArrayOutputStream()
            var started = false
            val end = System.nanoTime() + 60_000_000_000
            while (true) {
                if (System.nanoTime() > end) throw IOException("The server took too long")
                val a = i.readUnsignedByte(); val b = i.readUnsignedByte()
                val op = a and 15; val last = a and 0x80 != 0
                if (a and 0x70 != 0 || b and 0x80 != 0) throw IOException("The server sent something unreadable")
                val n = when (val x = b and 127) { 126 -> i.readUnsignedShort().toLong(); 127 -> i.readLong(); else -> x.toLong() }
                if (n < 0 || n + out.size() > 4 shl 20 || op >= 8 && (n > 125 || !last)) throw IOException("The server’s answer is too large")
                val body = ByteArray(n.toInt()).also(i::readFully)
                when (op) {
                    8 -> { val code = if (body.size >= 2) (body[0].toInt() and 255 shl 8) or (body[1].toInt() and 255) else 0; throw if (code == 4401) Turned(401, "Not paired") else IOException("The server closed the live copy") }
                    9 -> frame(10, body)
                    10 -> Unit
                    1, 2, 0 -> { if ((op == 0) != started) throw IOException("The server sent something unreadable"); out.write(body); started = !last; if (last) return out.toString("UTF-8") }
                    else -> throw IOException("The server sent something unreadable")
                }
            }
        }

        override fun close() { runCatching { frame(8, byteArrayOf(3, 0xe8.toByte())) }; runCatching { s.close() } }
    }

    /** The packets channel over one [Live] socket: messages out under the purpose "packets", answers read as they come. */
    inner class PacketLink(private val ws: Live) : PacketWire, Closeable by ws {
        /** The time of each message still waiting for an answer, by its id, to check the MAC of the answer it gets. */
        private val sentAt = java.util.concurrent.ConcurrentHashMap<String, Long>()

        override fun have(run: String) = packetsHave(run)
        /** An empty envelope as a sign of life, proved like any other answer. Over home a bad MAC throws NotOurs. */
        fun beat() { send(ByteArray(0)); answer() }
        override fun send(raw: ByteArray): String { val (id, t) = ws.post("packets", raw); sentAt[id] = t; return id }
        override fun answer(): org.json.JSONObject {
            val raw = ws.raw()
            val dot = raw.indexOf('.')
            // A proved answer is {base64url-mac}.{json}; a bare-JSON error begins with `{` (and may hold a dot).
            val json = if (dot > 0 && !raw.startsWith("{")) raw.substring(dot + 1) else raw
            val o = org.json.JSONObject(json)
            val t = sentAt.remove(o.optString("id"))
            if (ws.home && (t == null || ws.proved("packets", o.optString("id"), t, raw) != json)) throw NotOurs()
            return o
        }
    }

    companion object {
        /** The server takes no batch larger than this. */
        const val MOST = 8 shl 20
        /** A short connect on the home network, so falling back to the domain is quick when nothing answers there. */
        const val HOME_CONNECT = 1500
        /** How long a home address that took the connection may stay quiet. Only tests change it. */
        internal var homeAnswer = 15_000
        private const val SILENT_NS = 5 * 60_000_000_000L
        private val silent = java.util.concurrent.ConcurrentHashMap<String, Long>()

        /** The status, the body, and the X-BC-Answer header, if any, of one answer. */
        class Resp(val status: Int, val body: ByteArray, val answer: String?)

        private fun head(method: String, path: String, at: Address, headers: List<Pair<String, String>>): ByteArray {
            val name = if (':' in at.host) "[${at.host}]" else at.host
            return (Head("$method $path HTTP/1.1", listOf("Host" to (if (at.port == if (at.tls) 443 else 80) name else "$name:${at.port}"), "User-Agent" to "Backchatter") + headers).toString() + "\r\n").toByteArray()
        }

        /** The "detail" an error carries, for the owner to read. */
        fun detail(body: ByteArray): String = Regex("\"detail\"\\s*:\\s*\"([^\"\\\\]{1,200})\"").find(String(body))?.groupValues?.get(1) ?: ""

        /** One request on its own connection. Follows no redirects, and refuses an answer larger than [most]. */
        fun exchange(at: Address, dial: (Address, Int) -> Socket, method: String, path: String, headers: List<Pair<String, String>>, body: ByteArray?, most: Int, connectMs: Int, answerMs: Int = 60_000): Resp = dial(at, connectMs).use { s -> try {
            s.soTimeout = answerMs
            val extra = if (body == null) emptyList() else listOf("Content-Length" to "${body.size}")
            s.getOutputStream().run { write(head(method, path, at, headers + extra + ("Connection" to "close"))); body?.let(::write); flush() }
            val end = System.nanoTime() + 180_000_000_000
            val i = s.getInputStream().buffered()
            var h = Http.head(i) ?: throw IOException("The server hung up")
            var early = 0
            while (h.status in 100..199) { if (++early > 5) throw IOException("The server sent something unreadable"); h = Http.head(i) ?: throw IOException("The server hung up") }
            if (!h.first.startsWith("HTTP/1.") || h.status !in 200..599 || (h.length ?: 0) !in 0..most.toLong()) throw IOException("The server’s answer is too large or unreadable")
            val out = ByteArrayOutputStream()
            try {
                Http.copy(Http.responseBody(h, method), h, i, null) { b, n -> if (out.size() + n > most || System.nanoTime() > end) throw IOException("The server’s answer is too large"); out.write(b, 0, n) }
            } catch (e: NumberFormatException) { throw IOException("The server sent something unreadable") }
            Resp(h.status, out.toByteArray(), h["X-BC-Answer"])
        } catch (e: java.net.SocketTimeoutException) { throw Silent() } }

        /** Like [exchange], but the answer must be 200 or it throws. For the domain and for pairing, never the home network. */
        fun call(at: Address, dial: (Address, Int) -> Socket, method: String, path: String, headers: List<Pair<String, String>>, body: ByteArray?, most: Int, connectMs: Int = 10_000): ByteArray {
            val r = exchange(at, dial, method, path, headers, body, most, connectMs)
            if (r.status != 200) throw Turned(r.status, detail(r.body))
            return r.body
        }
    }
}
