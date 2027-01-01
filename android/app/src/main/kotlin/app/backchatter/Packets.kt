package app.backchatter

import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** One packet captured from the VPN, handed to [Packets.submit]. [bytes] is the IP header on, already cut to [kept]. */
class Grab(val run: String, val n: Int, val id: String, val app: String?, val host: String?, val us: Long, val len: Int, val bytes: ByteArray)

/** Sends one message out on the packets WebSocket and reads the answers. The wire seals and frames; this never does. */
interface PacketWire {
    /** What the server already has on disk for this run, asked once when the socket opens. -1 on an older server. */
    fun have(run: String): Int
    /** One message: [raw] is the line 1 JSON, a newline, then the packets back to back. */
    fun send(raw: ByteArray)
    /** The next answer, {"id","run","have","full"}. Blocks, and throws when the socket closes. */
    fun answer(): JSONObject
}

/**
 * The packets of the VPN on their way to the server. Each message is at most one second or 1 MB of packets, gzipped and
 * sealed by the wire. Line 1 is `{"run":"<uuid>","seq":17,"lost":0,"flows":[{"n":5,"id":"<uuid>","app":"...","host":"..."}]}`;
 * then, little-endian, for each packet: u32 flow number, u64 microseconds, u32 real length, u32 kept length, the bytes.
 *
 * `seq` counts 1, 2, 3 per run without holes. `lost` is how many packets were dropped since the last message, so a gap
 * shows and nothing goes silently. A flow is listed the first time it appears and again when its host becomes known.
 *
 * While the server can't be reached the packets stay in the `packet` table, oldest dropped first past a size limit and
 * after seven days. The answer `{"have":N}` means everything up to message N is on the server's disk, so it is deleted
 * here; `{"have":N,"full":true}` means the server is trimming its own disk, so keep sending. Re-sending is harmless.
 */
class Packets(private val db: Db) {
    private val lost = HashMap<String, Int>()
    private val frames = HashMap<Long, ByteArray>()
    private val seqLost = HashMap<Long, Int>()

    /** Keeps a captured packet. Never call this for Backchatter's own connections to the server. */
    fun submit(g: Grab, kept: Int = g.bytes.size) = db.transact {
        if (db.all("SELECT 1 FROM pflow WHERE run = ? AND n = ?", g.run, g.n).isEmpty())
            db.run("INSERT INTO pflow(run, n, id, app, host, announced) VALUES(?, ?, ?, ?, ?, 0)", g.run, g.n, g.id, g.app, g.host)
        else if (g.host != null) db.run("UPDATE pflow SET host = ? WHERE run = ? AND n = ? AND host IS NULL", g.host, g.run, g.n)
        db.run("INSERT INTO packet(run, seq, flow, us, len, kept, bytes, ok) VALUES(?, 0, ?, ?, ?, ?, ?, 0)", g.run, g.id, g.us, g.len, kept, g.bytes.copyOf(kept.coerceIn(0, g.bytes.size)))
    }

    /** The capturer dropped [n] packets it couldn't keep up with. They show as a gap in the next message. */
    fun dropped(run: String, n: Int) { if (n > 0) synchronized(lost) { lost[run] = (lost[run] ?: 0) + n } }

    /** The runs that still have packets waiting, oldest first. */
    fun runs(): List<String> = db.all("SELECT run, MIN(id) AS o FROM packet GROUP BY run ORDER BY o").map { it["run"] as String }

    /** Bytes of packets still waiting for this run. */
    fun bytes(run: String): Long = (db.all("SELECT COALESCE(SUM(kept), 0) AS n FROM packet WHERE run = ?", run).first()["n"] as Number).toLong()
    /** Packets still waiting for this run. */
    fun count(run: String): Int = (db.all("SELECT COUNT(*) AS n FROM packet WHERE run = ?", run).first()["n"] as Number).toInt()

    /** Drops the oldest packets of any run until no more than [limit] bytes wait in all. Returns how many went. */
    fun trim(limit: Long): Int {
        var over = (db.all("SELECT COALESCE(SUM(kept), 0) AS n FROM packet").first()["n"] as Number).toLong() - limit
        if (over <= 0) return 0
        var gone = 0
        for (r in db.all("SELECT id, kept FROM packet ORDER BY id LIMIT 100000")) {
            if (over <= 0) break
            db.run("DELETE FROM packet WHERE id = ?", r["id"]); over -= (r["kept"] as Number).toLong(); gone++
        }
        db.run("DELETE FROM pflow WHERE run NOT IN (SELECT DISTINCT run FROM packet)")
        // pseq is left in place, so message numbers keep rising even if a run's whole backlog had to be dropped.
        return gone
    }

    /** Everything up to message [have] is on the server's disk, so let it go here. */
    fun confirm(run: String, have: Int) { if (have > 0) db.run("DELETE FROM packet WHERE run = ? AND seq > 0 AND seq <= ?", run, have) }

    private fun key(run: String, seq: Int) = (run.hashCode().toLong() shl 20) or seq.toLong()

    /** The message numbers still waiting for this run, lowest first. Already-batched ones keep their number. */
    fun waiting(run: String): List<Int> = db.all("SELECT DISTINCT seq FROM packet WHERE run = ? AND seq > 0 ORDER BY seq", run).map { (it["seq"] as Number).toInt() }

    /** Gives the oldest un-numbered packets the next message number, up to [maxBytes] or [spanUs]. The number, or 0. */
    fun batch(run: String, maxBytes: Int = 1 shl 20, spanUs: Long = 1_000_000): Int {
        val rows = db.all("SELECT id, us, kept FROM packet WHERE run = ? AND seq = 0 ORDER BY id LIMIT 20000", run)
        if (rows.isEmpty()) return 0
        val first = rows.first()["us"] as Long
        var size = 0; val take = ArrayList<Long>()
        for (r in rows) {
            val k = (r["kept"] as Number).toInt()
            if (take.isNotEmpty() && (size + k > maxBytes || (r["us"] as Long) - first > spanUs)) break
            take += r["id"] as Long; size += k
        }
        val seq = ((db.all("SELECT seq FROM pseq WHERE run = ?", run).firstOrNull()?.get("seq") as Number?)?.toInt() ?: 0) + 1
        db.transact { db.run("INSERT OR REPLACE INTO pseq(run, seq) VALUES(?, ?)", run, seq); take.forEach { db.run("UPDATE packet SET seq = ? WHERE id = ?", seq, it) } }
        synchronized(lost) { seqLost[key(run, seq)] = lost.remove(run) ?: 0 }
        return seq
    }

    /** The message for one number: line 1 JSON, a newline, then the packets. Null when that number holds nothing. */
    fun frame(run: String, seq: Int): ByteArray? {
        frames[key(run, seq)]?.let { return it }
        val rows = db.all("SELECT flow, us, len, kept, bytes FROM packet WHERE run = ? AND seq = ? ORDER BY id", run, seq)
        if (rows.isEmpty()) return null
        val flows = JSONArray()
        db.transact { for (f in rows.map { it["flow"] as String }.distinct()) {
            val p = db.all("SELECT n, id, app, host, announced FROM pflow WHERE run = ? AND id = ?", run, f).firstOrNull() ?: continue
            val was = (p["announced"] as Number?)?.toInt() ?: 0; val host = p["host"] as String?
            val show = was == 0 || was == 1 && host != null
            if (!show) continue
            flows.put(JSONObject().put("n", p["n"]).put("id", p["id"]).put("app", p["app"]).put("host", host))
            db.run("UPDATE pflow SET announced = ? WHERE run = ? AND id = ?", if (host != null) 2 else 1, run, f)
        } }
        val line = JSONObject().put("run", run).put("seq", seq).put("lost", seqLost[key(run, seq)] ?: 0).put("flows", flows)
        val out = ByteArrayOutputStream()
        out.write(line.toString().toByteArray()); out.write('\n'.code)
        val nums = db.all("SELECT n, id FROM pflow WHERE run = ?", run).associate { it["id"] as String to (it["n"] as Number).toInt() }
        for (r in rows) {
            val b = r["bytes"] as ByteArray? ?: ByteArray(0)
            out.write(ByteBuffer.allocate(20).order(ByteOrder.LITTLE_ENDIAN).putInt(nums[r["flow"]] ?: 0).putLong(r["us"] as Long).putInt((r["len"] as Number).toInt()).putInt(b.size).array())
            out.write(b)
        }
        return out.toByteArray().also { frames[key(run, seq)] = it }
    }

    /**
     * Sends every message that waits for this run and keeps going while new ones are batched, over [wire], with at most
     * 8 messages unanswered at once. Returns when nothing is left or the socket failed. [more] says whether to go on.
     */
    fun pump(run: String, wire: PacketWire, more: () -> Boolean = { true }) {
        frames.clear()
        wire.have(run).let { if (it > 0) confirm(run, it) }
        val inflight = LinkedHashMap<Int, Boolean>()
        val sent = HashSet<Int>()
        while (more()) {
            while (inflight.size < 8) {
                val seq = waiting(run).firstOrNull { it !in sent } ?: batch(run).takeIf { it > 0 } ?: break
                val raw = frame(run, seq) ?: run { sent += seq; continue }
                wire.send(raw); inflight[seq] = true; sent += seq
            }
            if (inflight.isEmpty()) break
            val a = wire.answer()
            val have = a.optInt("have", -1)
            if (have >= 0) { confirm(run, have); inflight.keys.retainAll { it > have } }
        }
    }
}
