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

/** One paired server: signs, seals and reads its answers. Knows nothing about Android, so it can be tried anywhere. */
class Peer(
    val at: Address, private val device: String, private val server: ByteArray, private val secret: ByteArray,
    private val sign: (ByteArray) -> ByteArray, private val dial: (Address) -> Socket, private val now: () -> Long = System::currentTimeMillis,
) {
    private fun signed(purpose: String, id: String, time: Long, body: ByteArray) = listOf(
        "X-BC-Device" to device, "X-BC-Id" to id, "X-BC-Time" to "$time", "X-BC-Signature" to Envelope.b64(sign(Envelope.signedText(purpose, device, id, time, body))),
    )

    /** Returns the server's receipt and how many bytes went out. */
    fun batch(lines: List<String>): Pair<String, Int> {
        val id = UUID.randomUUID().toString(); val t = now()
        val body = Envelope.seal(Envelope.gzip(lines.joinToString("\n").toByteArray()), server, Envelope.info("batch", device, id, t))
        if (body.size > MOST) throw Turned(413, "Too large")
        return String(call(at, dial, "POST", "/ingest/v1/batches", signed("batch", id, t, body), body, 4 shl 20)) to body.size
    }

    /** The parts of a file that the server lacks. None when it has all of it. */
    fun file(sha: String, parts: Int): List<Int> {
        val o = org.json.JSONObject(String(call(at, dial, "GET", "/ingest/v1/files/$sha", signed("file:$sha", UUID.randomUUID().toString(), now(), ByteArray(0)), null, 50_000)))
        return if (o.getBoolean("known")) missing(o, parts) else List(parts) { it }
    }

    /** Sends one part. Returns the ones that are still missing. */
    fun part(sha: String, n: Int, size: Long, parts: Int, b: ByteArray): List<Int> {
        val id = UUID.randomUUID().toString(); val t = now()
        val body = Envelope.seal(b, server, Envelope.info("part:$sha:$n", device, id, t))
        return missing(org.json.JSONObject(String(call(at, dial, "PUT", "/ingest/v1/files/$sha/$n?size=$size&parts=$parts", signed("part:$sha:$n", id, t, body), body, 50_000))), parts)
    }

    private fun missing(o: org.json.JSONObject, parts: Int): List<Int> {
        if (o.getBoolean("complete")) return emptyList()
        val l = o.getJSONArray("missing").let { a -> List(a.length()) { a.getInt(it) } }.distinct()
        if (l.isEmpty() || l.any { it !in 0 until parts }) throw IOException("The server’s answer can’t be read")
        return l
    }

    /** sessions, tags or approvals. */
    fun ask(what: String): String {
        val id = UUID.randomUUID().toString(); val t = now()
        val got = call(at, dial, "GET", "/ingest/v1/$what", signed(what, id, t, ByteArray(0)), null, 8 shl 20)
        return String(Envelope.gunzip(Envelope.open(got, secret, Envelope.info("re:$what", device, id, t)), 24 shl 20))
    }

    fun approve(ident: String, number: Int?): String {
        require(ident.length <= 80 && ident.all { it.isLetterOrDigit() && it.code < 128 || it == '-' || it == '_' }) { "Odd id" }
        val body = "{\"number\":$number}".toByteArray()
        return String(call(at, dial, "POST", "/ingest/v1/approvals/$ident", signed("approve:$ident", UUID.randomUUID().toString(), now(), body), body, 20_000))
    }

    /** Opens the live copy. */
    fun live(): Live {
        val (s, i) = upgrade("/ingest/v1/live", "live")
        return Live(s, i)
    }

    /** Opens the packets channel, framed like the live copy but with the purpose "packets". */
    fun openPackets(): PacketLink {
        val (s, i) = upgrade("/ingest/v1/packets", "packets")
        return PacketLink(Live(s, i))
    }

    /** What the server already keeps on disk for a run, or 0 when it has none or is too old to answer. */
    fun packetsHave(run: String): Int {
        require(Regex("[0-9a-fA-F-]{1,64}").matches(run)) { "Odd run" }
        val id = UUID.randomUUID().toString(); val t = now()
        return try { org.json.JSONObject(String(call(at, dial, "GET", "/ingest/v1/packets/$run", signed("packets:$run", id, t, ByteArray(0)), null, 50_000))).optInt("have", 0) }
        catch (_: Turned) { 0 }
    }

    private fun upgrade(path: String, purpose: String): Pair<Socket, DataInputStream> {
        val s = dial(at)
        try {
            s.soTimeout = 30_000
            val key = Base64.getEncoder().encodeToString(ByteArray(16).also(SecureRandom()::nextBytes))
            s.getOutputStream().write(head("GET", path, at, signed(purpose, UUID.randomUUID().toString(), now(), ByteArray(0)) + listOf("Upgrade" to "websocket", "Connection" to "Upgrade", "Sec-WebSocket-Version" to "13", "Sec-WebSocket-Key" to key)))
            val i = s.getInputStream().buffered()
            val h = Http.head(i) ?: throw IOException("The server hung up")
            if (h.status != 101) throw Turned(h.status, "No channel")
            val want = Base64.getEncoder().encodeToString(java.security.MessageDigest.getInstance("SHA-1").digest((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").toByteArray()))
            if (h["Sec-WebSocket-Accept"] != want || h["Sec-WebSocket-Extensions"] != null) throw IOException("The server answered with something else")
            return s to DataInputStream(i)
        } catch (e: Exception) { runCatching { s.close() }; throw e }
    }

    /** A small WebSocket client. One message out, one answer back. */
    inner class Live(private val s: Socket, private val i: DataInputStream) : Closeable {
        private val random = SecureRandom()

        /** Sends one batch and waits for its answer. No lines means a sign of life. Returns the answer and the size. */
        fun send(lines: List<String>): Pair<String, Int> {
            val id = UUID.randomUUID().toString(); val t = now()
            val body = Envelope.seal(Envelope.gzip(lines.joinToString("\n").toByteArray()), server, Envelope.info("live", device, id, t))
            if (body.size > MOST) throw Turned(413, "Too large")
            val head = "{\"id\":\"$id\",\"time\":$t,\"sig\":\"${Envelope.b64(sign(Envelope.signedText("live", device, id, t, body)))}\"}".toByteArray()
            frame(2, byteArrayOf((head.size shr 8).toByte(), head.size.toByte()) + head + body)
            return text().also { if (id !in it && "\"error\"" !in it) throw IOException("The server sent something unreadable") } to body.size
        }

        /** Sends one already-built message under [purpose] and does not wait. For a channel that answers out of order. */
        fun post(purpose: String, raw: ByteArray) {
            val id = UUID.randomUUID().toString(); val t = now()
            val body = Envelope.seal(Envelope.gzip(raw), server, Envelope.info(purpose, device, id, t))
            if (body.size > MOST) throw Turned(413, "Too large")
            val head = "{\"id\":\"$id\",\"time\":$t,\"sig\":\"${Envelope.b64(sign(Envelope.signedText(purpose, device, id, t, body)))}\"}".toByteArray()
            frame(2, byteArrayOf((head.size shr 8).toByte(), head.size.toByte()) + head + body)
        }

        /** Reads the next message as text, blocking. Throws when the socket closes. */
        fun read(): String = text()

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
        override fun have(run: String) = packetsHave(run)
        override fun send(raw: ByteArray) = ws.post("packets", raw)
        override fun answer() = org.json.JSONObject(ws.read())
    }

    companion object {
        /** The server takes no batch larger than this. */
        const val MOST = 8 shl 20

        private fun head(method: String, path: String, at: Address, headers: List<Pair<String, String>>): ByteArray {
            val name = if (':' in at.host) "[${at.host}]" else at.host
            return (Head("$method $path HTTP/1.1", listOf("Host" to (if (at.port == if (at.tls) 443 else 80) name else "$name:${at.port}"), "User-Agent" to "Backchatter") + headers).toString() + "\r\n").toByteArray()
        }

        /** One request on its own connection. Follows no redirects, and refuses an answer larger than [most]. */
        fun call(at: Address, dial: (Address) -> Socket, method: String, path: String, headers: List<Pair<String, String>>, body: ByteArray?, most: Int): ByteArray = dial(at).use { s ->
            s.soTimeout = 60_000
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
            if (h.status != 200) throw Turned(h.status, Regex("\"detail\"\\s*:\\s*\"([^\"\\\\]{1,200})\"").find(out.toString("UTF-8"))?.groupValues?.get(1) ?: "")
            out.toByteArray()
        }
    }
}
