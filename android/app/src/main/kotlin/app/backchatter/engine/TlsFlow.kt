package app.backchatter.engine

/**
 * Opens one captured connection with the secrets from a [KeyLog]. Given the raw IP packets of a flow it reassembles
 * the two TCP byte streams, reads the TLS handshake for the client random, matches it against the log, and decrypts
 * the application records. Everything is bounded and parse-safe: captured bytes are hostile and a malformed stream
 * ends the attempt with a reason, never a crash. QUIC (TLS over UDP) is detected and reported as not yet covered.
 */
object TlsFlow {
    private const val MOST_STREAM = 8 shl 20        // reassembled bytes kept per direction
    private const val MOST_RECORDS = 20_000

    const val NO_CLIENT_RANDOM = "The key log has no secret for this connection’s client random"
    const val UNSUPPORTED = "The cipher isn’t one Backchatter can open yet"
    const val QUIC = "This is QUIC, which Backchatter can’t decrypt yet"
    const val NOT_TLS = "This connection isn’t TLS"
    const val NO_HELLO = "The start of the handshake wasn’t captured"
    const val TLS13_KEYS = "The key log is missing this TLS 1.3 session’s traffic secrets"
    const val KEY_UPDATE_STOP = "Backchatter stopped after a key change (KeyUpdate)"

    /** What came of one connection. */
    class Result(
        val tls: Boolean,
        val version: String?,
        val cipher: String?,
        val matched: Boolean,
        val reason: String?,
        val records: Int,
        val bytes: Int,
        val clientRandom: String?,
        val host: String?,
    ) {
        fun map(): Map<String, Any?> = mapOf(
            "tls" to tls, "version" to version, "cipher" to cipher, "matched" to matched, "reason" to reason,
            "records" to records, "bytes" to bytes, "clientRandom" to clientRandom, "host" to host,
        )
    }

    private fun fail(reason: String, tls: Boolean = true, v: String? = null, c: String? = null, cr: String? = null, host: String? = null) =
        Result(tls, v, c, false, reason, 0, 0, cr, host)

    /** [quic] true for a UDP flow; its packets aren't TCP and carry QUIC, which this can't open. */
    fun look(packets: List<ByteArray>, log: KeyLog.Log, quic: Boolean): Result {
        if (quic) return fail(QUIC, tls = true)
        val dirs = streams(packets) ?: return fail(NOT_TLS, tls = false)
        val a = records(dirs.first)
        val b = records(dirs.second)
        // The side that sent a ClientHello is the client; the other is the server.
        val aHello = clientHello(a)
        val bHello = clientHello(b)
        val client: List<Rec>; val server: List<Rec>; val ch: Hello
        when {
            aHello != null -> { client = a; server = b; ch = aHello }
            bHello != null -> { client = b; server = a; ch = bHello }
            else -> return fail(if (a.isEmpty() && b.isEmpty()) NOT_TLS else NO_HELLO, tls = a.isNotEmpty() || b.isNotEmpty())
        }
        val sh = serverHello(server) ?: return fail(NO_HELLO, cr = KeyLog.hex(ch.random), host = ch.host)
        val suite = Tls.suite(sh.cipher)
        val version = if (sh.tls13) "1.3" else "1.2"
        if (suite == null) return fail(UNSUPPORTED, v = version, c = "0x%04X".format(sh.cipher), cr = KeyLog.hex(ch.random), host = ch.host)
        val entry = log.entry(ch.random) ?: return fail(NO_CLIENT_RANDOM, v = version, c = suite.name, cr = KeyLog.hex(ch.random), host = ch.host)

        return if (sh.tls13) openTls13(client, server, suite, entry, ch, sh)
        else openTls12(client, server, suite, entry, ch, sh)
    }

    // ---- TLS 1.2 ----

    private fun openTls12(client: List<Rec>, server: List<Rec>, suite: Tls.Suite, entry: KeyLog.Entry, ch: Hello, sh: Hello): Result {
        val master = entry.master ?: return fail(NO_CLIENT_RANDOM, v = "1.2", c = suite.name, cr = KeyLog.hex(ch.random), host = ch.host)
        val keys = Tls.keys12(master, ch.random, sh.random, suite)
        var records = 0; var bytes = 0
        for ((recs, key, iv) in listOf(Triple(client, keys.clientKey, keys.clientIv), Triple(server, keys.serverKey, keys.serverIv))) {
            var seq = -1L                                      // -1 until the ChangeCipherSpec turns encryption on
            for (r in recs) {
                if (r.type == 20) { seq = 0; continue }        // ChangeCipherSpec
                if (seq < 0) continue                          // still plaintext handshake
                val plain = Tls.open12(suite, key, iv, seq, r.type, r.version, r.body)
                seq++
                if (plain != null && r.type == 23) { records++; bytes += plain.size }
            }
        }
        return Result(true, "1.2", suite.name, records > 0, if (records > 0) null else "The keys matched but no application data was decrypted", records, bytes, KeyLog.hex(ch.random), ch.host)
    }

    // ---- TLS 1.3 ----

    private fun openTls13(client: List<Rec>, server: List<Rec>, suite: Tls.Suite, entry: KeyLog.Entry, ch: Hello, sh: Hello): Result {
        val cTraffic = entry.secrets["CLIENT_TRAFFIC_SECRET_0"]
        val sTraffic = entry.secrets["SERVER_TRAFFIC_SECRET_0"]
        if (cTraffic == null && sTraffic == null) return fail(TLS13_KEYS, v = "1.3", c = suite.name, cr = KeyLog.hex(ch.random), host = ch.host)
        var records = 0; var bytes = 0; var stoppedAtUpdate = false
        val sides = listOf(
            client to listOfNotNull(entry.secrets["CLIENT_HANDSHAKE_TRAFFIC_SECRET"], cTraffic),
            server to listOfNotNull(entry.secrets["SERVER_HANDSHAKE_TRAFFIC_SECRET"], sTraffic),
        )
        for ((recs, secrets) in sides) {
            if (secrets.isEmpty()) continue
            // A ladder of traffic secrets for this direction: the handshake and application secrets from the log, then
            // a secret appended for each KeyUpdate this side sends ("traffic upd" from the one before). The keys follow.
            val ladder = secrets.toMutableList()
            val epochs = ladder.map { Tls.keys13(it, suite) }.toMutableList()
            var epoch = 0; var seq = 0L; var sawUpdate = false
            for (r in recs) {
                if (r.type != 23) continue                     // only real records are protected; skip CCS etc.
                var plain = Tls.open13(suite, epochs[epoch].key, epochs[epoch].iv, seq, header(r))
                if (plain == null && epoch + 1 < epochs.size) { epoch++; seq = 0; plain = Tls.open13(suite, epochs[epoch].key, epochs[epoch].iv, seq, header(r)) }
                if (plain == null) {
                    // After a KeyUpdate we've followed, a record that still won't open is a change we can't follow: stop
                    // and say so rather than failing silently. Before any KeyUpdate this is just a record we can't read.
                    if (sawUpdate) { stoppedAtUpdate = true; break }
                    seq++; continue
                }
                seq++
                val inner = Tls.inner(plain) ?: continue
                when {
                    inner.first == 23 -> { records++; bytes += inner.second.size }
                    inner.first == 22 && keyUpdate(inner.second) -> {
                        // The next application traffic secret for this direction (RFC 8446 section 7.2); records after
                        // the KeyUpdate use it, from sequence zero. Advance again on each further KeyUpdate.
                        val next = Tls.expandLabel(suite.hash, ladder.last(), "traffic upd", ByteArray(0), ladder.last().size)
                        ladder += next; epochs += Tls.keys13(next, suite)
                        epoch = epochs.size - 1; seq = 0; sawUpdate = true
                    }
                }
            }
        }
        val reason = when {
            stoppedAtUpdate -> KEY_UPDATE_STOP
            records > 0 -> null
            else -> "The keys matched but no application data was decrypted"
        }
        return Result(true, "1.3", suite.name, records > 0, reason, records, bytes, KeyLog.hex(ch.random), ch.host)
    }

    /** True when a decrypted handshake fragment holds a KeyUpdate (handshake type 24). Bounded, parse-safe. */
    private fun keyUpdate(hs: ByteArray): Boolean {
        var i = 0
        while (i + 4 <= hs.size) {
            val type = hs[i].toInt() and 0xff
            if (type == 24) return true
            val len = ((hs[i + 1].toInt() and 0xff) shl 16) or ((hs[i + 2].toInt() and 0xff) shl 8) or (hs[i + 3].toInt() and 0xff)
            i += 4 + len
        }
        return false
    }

    private fun header(r: Rec): ByteArray {
        val h = ByteArray(5 + r.body.size)
        h[0] = r.type.toByte(); h[1] = (r.version ushr 8).toByte(); h[2] = r.version.toByte()
        h[3] = (r.body.size ushr 8).toByte(); h[4] = r.body.size.toByte()
        r.body.copyInto(h, 5)
        return h
    }

    // ---- Records ----

    class Rec(val type: Int, val version: Int, val body: ByteArray)

    /** The TLS records in a reassembled stream, stopping at the first header that can't be a record. Bounded. */
    fun records(stream: ByteArray): List<Rec> {
        val out = ArrayList<Rec>()
        var i = 0
        while (i + 5 <= stream.size && out.size < MOST_RECORDS) {
            val type = stream[i].toInt() and 0xff
            val version = ((stream[i + 1].toInt() and 0xff) shl 8) or (stream[i + 2].toInt() and 0xff)
            val len = ((stream[i + 3].toInt() and 0xff) shl 8) or (stream[i + 4].toInt() and 0xff)
            if (type !in 20..23 || version ushr 8 != 3 || len > 16640 || i + 5 + len > stream.size) break
            out += Rec(type, version, stream.copyOfRange(i + 5, i + 5 + len))
            i += 5 + len
        }
        return out
    }

    // ---- Handshake ----

    class Hello(val random: ByteArray, val cipher: Int, val tls13: Boolean, val host: String?)

    /** The plaintext handshake bytes of a stream: the fragments of type-22 records up to the first other record. */
    private fun handshake(recs: List<Rec>): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        for (r in recs) { if (r.type != 22) break; if (out.size() < 1 shl 20) out.write(r.body) }
        return out.toByteArray()
    }

    private fun clientHello(recs: List<Rec>): Hello? {
        val h = handshake(recs)
        if (h.size < 4 || (h[0].toInt() and 0xff) != 1) return null
        return parseHello(h, client = true)
    }

    private fun serverHello(recs: List<Rec>): Hello? {
        val h = handshake(recs)
        if (h.size < 4 || (h[0].toInt() and 0xff) != 2) return null
        return parseHello(h, client = false)
    }

    /** Reads random, chosen cipher (server hello), TLS 1.3 flag and SNI from a Client/ServerHello message. Bounded. */
    private fun parseHello(h: ByteArray, client: Boolean): Hello? {
        return try {
            var p = 4                                          // handshake type(1) + length(3)
            p += 2                                             // legacy_version
            if (p + 32 > h.size) return null
            val random = h.copyOfRange(p, p + 32); p += 32
            val sidLen = h[p].toInt() and 0xff; p += 1 + sidLen
            var cipher = 0
            if (client) { val n = u16(h, p); p += 2 + n } else { cipher = u16(h, p); p += 2 }
            p += if (client) { 1 + (h[p].toInt() and 0xff) } else 1   // compression methods / method
            var tls13 = false; var host: String? = null
            if (p + 2 <= h.size) {
                val extTotal = u16(h, p); p += 2
                val end = minOf(h.size, p + extTotal)
                while (p + 4 <= end) {
                    val ext = u16(h, p); val len = u16(h, p + 2); p += 4
                    if (p + len > end) break
                    // In a ServerHello supported_versions is the single selected version; 0x0304 means TLS 1.3.
                    when (ext) {
                        0x002b -> if (!client && len >= 2 && u16(h, p) == 0x0304) tls13 = true
                        0x0000 -> if (client) host = sni(h, p, len)
                    }
                    p += len
                }
            }
            Hello(random, cipher, tls13, host)
        } catch (_: Exception) { null }
    }

    private fun sni(h: ByteArray, at: Int, len: Int): String? = try {
        // server_name_list: list_len(2), name_type(1), name_len(2), name
        if (len < 5) null else {
            val nameLen = u16(h, at + 3)
            if (at + 5 + nameLen > h.size || nameLen <= 0 || nameLen > 255) null
            else String(h, at + 5, nameLen, Charsets.US_ASCII)
        }
    } catch (_: Exception) { null }

    private fun u16(b: ByteArray, o: Int) = ((b[o].toInt() and 0xff) shl 8) or (b[o + 1].toInt() and 0xff)

    // ---- Reassembly ----

    /** The two directions' reassembled TCP byte streams, or null when the packets aren't usable TCP. */
    private fun streams(packets: List<ByteArray>): Pair<ByteArray, ByteArray>? {
        val byDir = LinkedHashMap<String, ArrayList<Seg>>()
        for (raw in packets) {
            val pk = runCatching { Packet.parse(raw, raw.size) }.getOrNull() ?: continue
            if (pk.protocol != TCP) continue
            val payLen = pk.payloadLength
            if (payLen <= 0) continue
            val key = "${pk.src.hostAddress}:${pk.srcPort}>${pk.dst.hostAddress}:${pk.dstPort}"
            byDir.getOrPut(key) { ArrayList() }.add(Seg(pk.seq.toLong() and 0xffffffffL, raw.copyOfRange(pk.payload, pk.length)))
        }
        if (byDir.isEmpty()) return null
        val dirs = byDir.values.toList()
        val first = assemble(dirs[0])
        val second = if (dirs.size > 1) assemble(dirs[1]) else ByteArray(0)
        return first to second
    }

    private class Seg(val seq: Long, val data: ByteArray)

    /** Orders segments by 32-bit sequence (wrap-aware), drops overlap and retransmits, and stops at a gap. */
    private fun assemble(segs: List<Seg>): ByteArray {
        if (segs.isEmpty()) return ByteArray(0)
        val seqs = segs.map { it.seq }.distinct().sorted()
        // The stream starts after the largest gap between consecutive sequence numbers (handles a 32-bit wrap).
        var base = seqs[0]; var widest = (seqs[0] + (1L shl 32)) - seqs.last()
        for (i in 1 until seqs.size) { val gap = seqs[i] - seqs[i - 1]; if (gap > widest) { widest = gap; base = seqs[i] } }
        val sorted = segs.sortedBy { (it.seq - base) and 0xffffffffL }
        val out = java.io.ByteArrayOutputStream()
        var next = 0L
        for (s in sorted) {
            val off = (s.seq - base) and 0xffffffffL
            if (off > next) break                              // a gap: stop, the rest can't be parsed in order
            val skip = (next - off).toInt()
            if (skip >= s.data.size) continue                  // fully a retransmit
            out.write(s.data, skip, s.data.size - skip)
            next += s.data.size - skip
            if (out.size() > MOST_STREAM) break
        }
        return out.toByteArray()
    }
}
