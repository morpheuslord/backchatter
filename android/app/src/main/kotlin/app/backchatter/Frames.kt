package app.backchatter

import org.json.JSONObject
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.zip.CRC32
import kotlin.concurrent.thread

/** One message between phone and board. The format is in firmware/PROTOCOL.md. */
class Frame(val type: Int, val seq: Int, val payload: ByteArray, /** All of it, unpacked: version, type, number, payload, checksum. */ val raw: ByteArray = ByteArray(0))

object Frames {
    const val COMMAND = 0x01; const val REPLY = 0x02; const val EVENT = 0x03; const val PACKET = 0x10; const val SAMPLES = 0x11; const val LOG = 0x7f
    const val VERSION = 1
    const val MOST = 4096
    private const val RAW = MOST + 8
    /** The longest a frame can be on the wire, without the zero that ends it. */
    const val WIRE = RAW + RAW / 254 + 1

    fun encode(type: Int, seq: Int, payload: ByteArray) = cobs(raw(type, seq, payload)) + 0

    fun raw(type: Int, seq: Int, payload: ByteArray): ByteArray {
        require(payload.size <= MOST) { "Too long for one frame" }
        val raw = byteArrayOf(VERSION.toByte(), type.toByte(), seq.toByte(), (seq shr 8).toByte()) + payload
        val crc = CRC32().apply { update(raw) }.value
        return raw + ByteArray(4) { (crc shr (8 * it)).toByte() }
    }

    /** Takes every zero out, so that a zero can only mean the end of a frame. */
    fun cobs(data: ByteArray): ByteArray {
        val out = ByteArray(data.size + data.size / 254 + 1)
        var code = 0; var at = 1; var run = 1
        for (b in data) {
            if (run == 255) { out[code] = -1; code = at++; run = 1 }
            if (b == 0.toByte()) { out[code] = run.toByte(); code = at++; run = 1 } else { out[at++] = b; run++ }
        }
        out[code] = run.toByte()
        return out.copyOf(at)
    }

    /** Null if it was damaged. */
    fun uncobs(b: ByteArray, n: Int): ByteArray? {
        val out = ByteArray(n); var i = 0; var o = 0
        while (i < n) {
            val code = b[i++].toInt() and 255
            if (code == 0 || i + code - 1 > n) return null
            repeat(code - 1) { out[o++] = b[i++] }
            if (code != 255 && i < n) out[o++] = 0
        }
        return out.copyOf(o)
    }
}

/**
 * Finds frames in whatever the cable brings. Keeps at most one frame's worth of bytes. What isn't a frame goes to [stray]:
 * a line of text with its text and bytes, anything else with its size and first bytes.
 */
class FrameReader(private val stray: (text: String?, size: Int, first: ByteArray) -> Unit = { _, _, _ -> }) {
    private val buf = ByteArray(Frames.WIRE)
    private var n = 0
    private var over = false
    private var last = -1
    /** Where the current line starts, and how much before it in this piece wasn't text. */
    private var line = 0
    private var odd = 0
    /** Some of this piece was text that is already told. */
    private var told = false
    /** A frame came through, so unreadable bytes are more likely part of the next one than another firmware's words. */
    private var known = false
    /** Pieces that weren't a frame, such as the text the chip prints while it starts. */
    var bad = 0L; private set
    /** Messages the board sent that never arrived, from the jumps in its numbering. */
    var lost = 0L; private set
    /** Whole, undamaged frames in a format this app doesn't know. */
    var foreign = 0L; private set

    fun push(b: ByteArray, size: Int, got: (Frame) -> Unit) {
        for (i in 0 until size) {
            if (b[i] != 0.toByte()) {
                if (n == buf.size) { tell(); n = 0; line = 0; over = true }
                buf[n++] = b[i]
                if (b[i] == '\n'.code.toByte()) line()
                continue
            }
            val len = n; val cut = over || told
            val f = if (cut || len == 0) null else open(len)
            if (len == 0 && !cut) continue
            if (f == null) { tell(); bad++ } else { known = true; if (f !== SKIP) got(f) }
            n = 0; line = 0; odd = 0; over = false; told = false
        }
    }

    /** Nothing came for a while. Another firmware may never send the zero that ends a piece. */
    fun idle() { if (!known && n > 0) { tell(); n = 0; line = 0; told = true } }

    /** A line ended. Text that starts a piece can't be a frame, because the second byte of a frame is its version. */
    private fun line() {
        if (readable(line, n) && (odd == 0 || !known)) {
            if (odd > 0) { stray(null, odd, buf.copyOf(minOf(line, HEAD))); odd = 0 }
            stray(String(buf, line, n - line), n - line, buf.copyOfRange(line, n))
            n = 0; line = 0; told = true
        } else { odd += n - line; line = n }
    }
    /** Hands on what is left of a piece that wasn't a frame. */
    private fun tell() {
        val rest = n - line; val text = (rest > 2 || told && odd == 0) && readable(line, n)
        if (!text) odd += rest
        if (odd > 0) stray(null, odd, buf.copyOf(minOf(n, HEAD)))
        if (text) stray(String(buf, line, rest), rest, buf.copyOfRange(line, n))
        odd = 0
    }
    private fun readable(from: Int, to: Int): Boolean { for (i in from until to) { val c = buf[i].toInt(); if (c !in 32..126 && c != 9 && c != 10 && c != 13 && c != 27) return false }; return to > from }

    private fun open(len: Int): Frame? {
        val raw = Frames.uncobs(buf, len) ?: return null
        if (raw.size < 8 || raw.size > Frames.MOST + 8) return null
        val end = raw.size - 4
        val crc = (0..3).fold(0L) { a, i -> a or ((raw[end + i].toLong() and 255) shl (8 * i)) }
        if (crc != CRC32().apply { update(raw, 0, end) }.value) return null
        if (raw[0].toInt() != Frames.VERSION) { foreign++; return SKIP }
        val seq = (raw[2].toInt() and 255) or ((raw[3].toInt() and 255) shl 8)
        // A large jump means the board restarted and counts from zero again.
        if (last >= 0) lost += ((seq - last - 1) and 0xffff).takeIf { it < 1000 } ?: 0
        last = seq
        return Frame(raw[1].toInt() and 255, seq, raw.copyOfRange(4, end), raw)
    }

    private companion object { const val HEAD = 64; val SKIP = Frame(-1, 0, ByteArray(0)) }
}

/** One radio frame the board heard. */
class Heard(val wifi: Boolean, val channel: Int, val rssi: Int, val cut: Boolean, val us: Long, val whole: Int, val data: ByteArray, /** True when the board sent this one itself. */ val sent: Boolean = false) {
    /** n for network upkeep, a for acknowledgements, d for data. */
    val kind: Char get() {
        val b = data.firstOrNull()?.toInt() ?: return 'n'
        return if (wifi) when (b shr 2 and 3) { 1 -> 'a'; 2 -> 'd'; else -> 'n' } else when (b and 7) { 1 -> 'd'; 2 -> 'a'; else -> 'n' }
    }

    companion object {
        fun of(p: ByteArray): Heard? {
            if (p.size < 16) return null
            fun u(i: Int) = p[i].toInt() and 255
            val n = u(14) or (u(15) shl 8)
            if (u(0) !in 1..2 || n != p.size - 16) return null
            return Heard(u(0) == 1, u(1), p[2].toInt(), u(3) and 1 == 1, (0..7).fold(0L) { a, i -> a or (u(4 + i).toLong() shl (8 * i)) }, maxOf(u(12) or (u(13) shl 8), n), p.copyOfRange(16, p.size), u(3) and 2 == 2)
        }
    }
}

/** The cable, or something that stands in for it. */
interface Wire {
    /** Waits up to [ms]. Returns 0 when nothing came and -1 when the cable is gone. */
    fun read(into: ByteArray, ms: Int): Int
    fun write(b: ByteArray)
    fun speed(baud: Int)
    /** Presses the board's reset button, over the cable. */
    fun restart() {}
    fun close()
}

/** Questions and answers over a [Wire]. [log] hears everything that crosses it. [event], [packet] and [samples] run on the reading thread and must not ask anything. */
class Talk(private val wire: Wire, private val event: (JSONObject) -> Unit, private val packet: (Heard) -> Unit, private val gone: () -> Unit, private val samples: (Samples) -> Unit = {}, private val log: Serial? = null, start: Int = SLOW) {
    private val reader = FrameReader { text, size, first -> log?.stray(text, size, first) }
    private val waiting = ConcurrentHashMap<Int, ArrayBlockingQueue<JSONObject>>()
    private val id = AtomicInteger()
    private var seq = 0
    @Volatile private var open = true
    @Volatile var bytes = 0L; private set
    /** When the last good message came, by [System.nanoTime] in milliseconds. */
    @Volatile var heardAt = 0L; private set
    @Volatile var baud = start; private set
    private var tooFast = false
    val lost get() = reader.lost
    val foreign get() = reader.foreign

    init {
        if (start != SLOW) wire.speed(start)
        thread(name = "board", isDaemon = true) {
            val b = ByteArray(4096)
            while (open) {
                val n = try { wire.read(b, 300) } catch (_: Exception) { -1 }
                if (n < 0) { if (open) { close(); gone() }; break }
                bytes += n
                if (n == 0) reader.idle() else reader.push(b, n, ::take)
                log?.tick()
            }
        }
    }

    private fun take(f: Frame) {
        heardAt = now()
        log?.got(f)
        // A damaged or hostile message must not end the thread.
        runCatching {
            when (f.type) {
                Frames.REPLY -> JSONObject(String(f.payload)).let { waiting[it.getInt("id")]?.offer(it) }
                Frames.EVENT -> event(JSONObject(String(f.payload)))
                Frames.PACKET -> Heard.of(f.payload)?.let(packet)
                Frames.SAMPLES -> Samples.of(f.payload)?.let(samples)
            }
        }
    }

    /** Null when no answer came in time. */
    fun ask(op: String, args: Map<String, Any?> = emptyMap(), ms: Long = 1500): JSONObject? {
        if (!open) return null
        val n = id.incrementAndGet(); val q = ArrayBlockingQueue<JSONObject>(1)
        waiting[n] = q
        try {
            val body = JSONObject(args).put("id", n).put("op", op).toString().toByteArray()
            synchronized(this) {
                val raw = Frames.raw(Frames.COMMAND, seq++ and 0xffff, body)
                log?.sent(n, op, body.decodeToString(), raw)
                wire.write(Frames.cobs(raw) + 0)
            }
            return q.poll(ms, TimeUnit.MILLISECONDS)
        } catch (_: java.io.IOException) { return null } finally { waiting.remove(n) }
    }

    /** Opening the port can restart the board, so this asks until it answers. */
    fun hello(tries: Int = 10): JSONObject? { repeat(tries) { if (!open) return null; ask("hello", ms = 700)?.let { return it } }; return null }

    /** Radio captures need more than the first speed carries. If the faster one doesn't work, both sides go back. */
    fun faster(): Boolean {
        if (baud == FAST) return true
        if (tooFast) return false
        tooFast = true
        if (ask("link.baud", mapOf("baud" to FAST))?.optBoolean("ok") != true) return false
        Thread.sleep(20)
        if (runCatching { wire.speed(FAST) }.isSuccess) { baud = FAST; repeat(4) { if (ask("ping", ms = 400) != null) { tooFast = false; return true } } }
        slower()
        // The board goes back by itself after 3 seconds without a command it understands.
        Thread.sleep(1500)
        hello(3)
        return false
    }
    /** Restarts the chip and listens to the text it prints by itself, which comes at a slower speed. */
    fun startUp() { wire.speed(PLAIN); baud = PLAIN; wire.restart() }
    fun restart() { if (baud == FAST) slower(); wire.restart() }
    fun slower() { runCatching { wire.speed(SLOW) }; baud = SLOW }

    fun close() { open = false; runCatching { wire.close() } }

    companion object {
        const val SLOW = 921_600
        const val FAST = 2_000_000
        /** The speed of the chip itself and of most other firmware. */
        const val PLAIN = 115_200
        fun now() = System.nanoTime() / 1_000_000
    }
}
