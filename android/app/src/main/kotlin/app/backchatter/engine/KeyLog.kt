package app.backchatter.engine

/**
 * Parses an NSS key log (the file SSLKEYLOGFILE produces, which Wireshark also reads) into the secrets for each TLS
 * session, keyed by its client random. Used to decrypt captured packets with keys a tester exported from one end of a
 * connection. The log is hostile input: every line is bounded and anything malformed is dropped, never thrown.
 *
 * Lines look like `LABEL <client_random, 64 hex> <secret hex>`. For TLS 1.2 the label is `CLIENT_RANDOM` and the
 * secret is the 48-byte master secret. For TLS 1.3 each [LABELS] line carries one traffic or handshake secret. Blank
 * lines, `#` comments and the old `RSA Session-ID` lines are skipped.
 */
object KeyLog {
    /** The TLS 1.3 secret names we keep, each a hash-length secret keyed by the client random. */
    val LABELS = setOf(
        "CLIENT_EARLY_TRAFFIC_SECRET",
        "CLIENT_HANDSHAKE_TRAFFIC_SECRET", "SERVER_HANDSHAKE_TRAFFIC_SECRET",
        "CLIENT_TRAFFIC_SECRET_0", "SERVER_TRAFFIC_SECRET_0",
        "EXPORTER_SECRET", "EARLY_EXPORTER_SECRET",
    )

    private const val MOST_BYTES = 64 shl 20      // an over-large file is cut here
    private const val MOST_LINES = 5_000_000      // and so is an absurd number of lines
    private const val MOST_SECRET = 256           // bytes; a real secret is 48 at most

    /** Everything known for one session. [master] is the TLS 1.2 master secret; [secrets] holds the TLS 1.3 labels. */
    class Entry {
        var master: ByteArray? = null
        val secrets = HashMap<String, ByteArray>()
        fun has() = master != null || secrets.isNotEmpty()
    }

    /** A parsed log, by client random written as 64 lowercase hex. */
    class Log(val byRandom: Map<String, Entry>) {
        val size get() = byRandom.size
        val tls12 get() = byRandom.values.count { it.master != null }
        val tls13 get() = byRandom.values.count { it.secrets.isNotEmpty() }
        fun entry(clientRandom: ByteArray): Entry? = byRandom[hex(clientRandom)]
        operator fun plus(other: Log): Log {
            val m = HashMap<String, Entry>(byRandom.mapValues { copy(it.value) })
            for ((r, e) in other.byRandom) {
                val into = m.getOrPut(r) { Entry() }
                e.master?.let { into.master = it }
                into.secrets.putAll(e.secrets)
            }
            return Log(m)
        }
        private fun copy(e: Entry) = Entry().also { it.master = e.master; it.secrets.putAll(e.secrets) }
    }

    fun parse(text: String): Log {
        val out = HashMap<String, Entry>()
        var lines = 0
        val cut = if (text.length > MOST_BYTES) text.substring(0, MOST_BYTES) else text
        for (raw in cut.lineSequence()) {
            if (++lines > MOST_LINES) break
            val line = raw.trim()
            if (line.isEmpty() || line[0] == '#') continue
            val parts = line.split(Regex("\\s+"))
            if (parts.size < 3) continue
            val label = parts[0]
            val random = parts[1].lowercase()
            val secretHex = parts[2]
            if (random.length != 64 || !isHex(random)) continue       // 32-byte client random, or skip (e.g. RSA lines)
            val secret = unhex(secretHex) ?: continue
            if (secret.size !in 16..MOST_SECRET) continue
            val entry = out.getOrPut(random) { Entry() }
            when (label) {
                "CLIENT_RANDOM" -> if (secret.size == 48) entry.master = secret
                in LABELS -> entry.secrets[label] = secret
                else -> {}                                            // unknown label, ignore
            }
        }
        out.values.removeAll { !it.has() }
        return Log(out)
    }

    fun hex(b: ByteArray): String = buildString(b.size * 2) { for (x in b) { val v = x.toInt() and 0xff; append(HEX[v ushr 4]); append(HEX[v and 0xf]) } }

    private val HEX = "0123456789abcdef".toCharArray()

    private fun isHex(s: String): Boolean { for (c in s) if (c !in '0'..'9' && c !in 'a'..'f' && c !in 'A'..'F') return false; return true }

    /** Bytes of an even-length hex string, or null when it is odd or holds a non-hex character. */
    fun unhex(s: String): ByteArray? {
        if (s.isEmpty() || s.length % 2 != 0) return null
        val out = ByteArray(s.length / 2)
        for (i in out.indices) {
            val hi = digit(s[i * 2]); val lo = digit(s[i * 2 + 1])
            if (hi < 0 || lo < 0) return null
            out[i] = ((hi shl 4) or lo).toByte()
        }
        return out
    }

    private fun digit(c: Char) = when (c) { in '0'..'9' -> c - '0'; in 'a'..'f' -> c - 'a' + 10; in 'A'..'F' -> c - 'A' + 10; else -> -1 }
}
