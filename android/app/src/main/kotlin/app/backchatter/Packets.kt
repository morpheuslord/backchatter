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
    /** One message: [raw] is the line 1 JSON, a newline, then the packets back to back. Returns the message's id. */
    fun send(raw: ByteArray): String
    /** The next answer, {"id","run","have","full"} or {"id","error"}. Blocks, and throws when the socket closes. */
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
    // All touched only by the single sender thread (pump/batch/frame/confirm/trim). The drop count lives in the database
    // instead, so the capturer's dropped() and a restart don't race or forget it: in pseq.lost until a message takes it
    // along, then in a row of `packet` with no flow and no bytes ([gap]), which goes when that message is confirmed.
    private val frames = HashMap<Long, ByteArray>()
    // What each built message announced (flow id -> the announced level it reached): applied to pflow only once the
    // message is confirmed, so a message dropped before its answer doesn't leave a flow marked announced for good.
    private val announce = HashMap<Long, List<Pair<String, Int>>>()
    // The highest `have` the server has ever acknowledged for a run, in memory. When a reconnect answers less than this,
    // the server was restored from a backup (which holds no packets) and the run must start over, so its old messages
    // aren't marked received when they are really gone.
    private val acked = HashMap<String, Int>()
    // Old run id -> the fresh one it was restarted as. Written by restart() on the sender thread, read by the capturer
    // (Grabber) on its own thread, so it follows a restored run over to the fresh id instead of feeding the dead one.
    private val renamed = java.util.concurrent.ConcurrentHashMap<String, String>()

    /** The run a captured packet should go under now: the fresh run when [run] was restarted, following any chain. */
    fun live(run: String): String { var r = run; while (true) { val n = renamed[r] ?: return r; r = n } }

    /** Keeps a captured packet. Never call this for Backchatter's own connections to the server. */
    fun submit(g: Grab, kept: Int = g.bytes.size) = db.transact {
        if (db.all("SELECT 1 FROM pflow WHERE run = ? AND n = ?", g.run, g.n).isEmpty())
            db.run("INSERT INTO pflow(run, n, id, app, host, announced) VALUES(?, ?, ?, ?, ?, 0)", g.run, g.n, g.id, g.app, g.host)
        else if (g.host != null) db.run("UPDATE pflow SET host = ? WHERE run = ? AND n = ? AND host IS NULL", g.host, g.run, g.n)
        db.run("INSERT INTO packet(run, seq, flow, us, len, kept, bytes, ok) VALUES(?, 0, ?, ?, ?, ?, ?, 0)", g.run, g.id, g.us, g.len, kept, g.bytes.copyOf(kept.coerceIn(0, g.bytes.size)))
    }

    /** The capturer dropped [n] packets it couldn't keep up with. They show as a gap in the next message. */
    fun dropped(run: String, n: Int) = addLost(run, n)

    /** Records [n] more packets lost for [run] in the database, so it survives a restart and rides out to the server. */
    private fun addLost(run: String, n: Int) {
        if (n > 0) db.run("INSERT INTO pseq(run, seq, lost) VALUES(?, 0, ?) ON CONFLICT(run) DO UPDATE SET lost = COALESCE(lost, 0) + ?", run, n, n)
    }

    /** Notes in the database that message [seq] tells of [n] lost packets. */
    private fun gap(run: String, seq: Int, n: Int, us: Long) {
        if (n > 0) db.run("INSERT INTO packet(run, seq, flow, us, len, kept, bytes, ok) VALUES(?, ?, '', ?, ?, 0, NULL, 0)", run, seq, us, n)
    }

    /** The runs that still have packets waiting, oldest first, then those that only have a loss to tell of. */
    fun runs(): List<String> = (db.all("SELECT run, MIN(id) AS o FROM packet GROUP BY run ORDER BY o") + db.all("SELECT run FROM pseq WHERE lost > 0 ORDER BY rowid")).map { it["run"] as String }.distinct()

    /** Bytes of packets still waiting for this run. */
    fun bytes(run: String): Long = (db.all("SELECT COALESCE(SUM(kept), 0) AS n FROM packet WHERE run = ?", run).first()["n"] as Number).toLong()
    /** When the oldest packet that still waits was caught, in milliseconds. 0 when none waits. */
    fun oldest(): Long = (db.all("SELECT us FROM packet ORDER BY id LIMIT 1").firstOrNull()?.get("us") as Number?)?.toLong()?.div(1000) ?: 0
    /** Packets still waiting for this run. */
    fun count(run: String): Int = (db.all("SELECT COUNT(*) AS n FROM packet WHERE run = ? AND flow != ''", run).first()["n"] as Number).toInt()

    /** Drops the oldest packets of any run until no more than [limit] bytes wait in all. Returns how many went. */
    fun trim(limit: Long): Int {
        var over = (db.all("SELECT COALESCE(SUM(kept), 0) AS n FROM packet").first()["n"] as Number).toLong() - limit
        if (over <= 0) return 0
        var gone = 0; val byRun = HashMap<String, Int>()
        for (r in db.all("SELECT id, run, kept FROM packet WHERE flow != '' ORDER BY id LIMIT 100000")) {
            if (over <= 0) break
            db.run("DELETE FROM packet WHERE id = ?", r["id"]); over -= (r["kept"] as Number).toLong(); gone++
            (r["run"] as String).let { byRun[it] = (byRun[it] ?: 0) + 1 }
        }
        // A trimmed packet is a dropped packet: count it as lost per run, so a whole trimmed message still shows as a
        // gap and never vanishes silently. (Only trim knows which runs lost rows, so the count is attributed here.)
        for ((r, n) in byRun) addLost(r, n)
        db.run("DELETE FROM pflow WHERE run NOT IN (SELECT DISTINCT run FROM packet)")
        // pseq is left in place, so message numbers keep rising even if a run's whole backlog had to be dropped.
        return gone
    }

    /** Everything up to message [have] is on the server's disk, so let it go here, and free what held those messages.
     *  Returns the bytes of packets this call actually let go, so the sender can count what reached the server. */
    fun confirm(run: String, have: Int): Long {
        if (have <= 0) return 0
        if (have > (acked[run] ?: 0)) acked[run] = have
        val freed = (db.all("SELECT COALESCE(SUM(kept), 0) AS n FROM packet WHERE run = ? AND seq > 0 AND seq <= ?", run, have).first()["n"] as Number).toLong()
        db.run("DELETE FROM packet WHERE run = ? AND seq > 0 AND seq <= ?", run, have)
        val base = run.hashCode().toLong() shl 20
        // Now that the server has them, a flow those messages announced is really announced: advance pflow (never down).
        val ai = announce.entries.iterator()
        while (ai.hasNext()) {
            val e = ai.next()
            if (keyRun(e.key) == base && keySeq(e.key) in 1..have) {
                for ((f, v) in e.value) db.run("UPDATE pflow SET announced = ? WHERE run = ? AND id = ? AND COALESCE(announced, 0) < ?", v, run, f, v)
                ai.remove()
            }
        }
        // Drop the built bytes and the per-message state the moment they are confirmed, so neither grows without bound.
        frames.keys.removeAll { keyRun(it) == base && keySeq(it) in 1..have }
        return freed
    }

    /**
     * A server restored from a backup knows less than it already confirmed. Rather than telling it to skip messages it
     * really received, the run is abandoned: whatever packets are still on the phone move to a fresh run, numbered from
     * 1 again (seq 0 so [batch] renumbers), flows re-announced. Returns the fresh run id.
     */
    fun restart(run: String): String {
        val fresh = java.util.UUID.randomUUID().toString()
        db.transact {
            // What the old run still had to tell about lost packets goes along too.
            val lost = told(run) + (db.all("SELECT lost FROM pseq WHERE run = ?", run).firstOrNull()?.get("lost") as Number? ?: 0).toInt()
            db.run("DELETE FROM packet WHERE run = ? AND flow = ''", run)
            addLost(fresh, lost)
            db.run("UPDATE packet SET run = ?, seq = 0 WHERE run = ?", fresh, run)
            db.run("UPDATE pflow SET run = ?, announced = 0 WHERE run = ?", fresh, run)
            db.run("DELETE FROM pseq WHERE run = ?", run)
        }
        // The capturer still holds the old run id; this hands it over, so new packets land under the fresh run too.
        renamed[run] = fresh
        acked.remove(run)
        val base = run.hashCode().toLong() shl 20
        frames.keys.removeAll { keyRun(it) == base }
        announce.keys.removeAll { keyRun(it) == base }
        return fresh
    }

    /** The lost packets that this run's messages, or only message [seq], tell of and the server hasn't confirmed. */
    private fun told(run: String, seq: Int? = null): Int {
        val r = if (seq == null) db.all("SELECT SUM(len) AS n FROM packet WHERE run = ? AND flow = ''", run) else db.all("SELECT SUM(len) AS n FROM packet WHERE run = ? AND flow = '' AND seq = ?", run, seq)
        return (r.firstOrNull()?.get("n") as Number?)?.toInt() ?: 0
    }

    /**
     * A message the server answered with {"id","error"} can't be read, and re-sending won't help. Its packets go, and an
     * empty message keeps its number's place with the lost count, so the run stays whole. Returns that empty message.
     */
    fun drop(run: String, seq: Int, skipped: Int = 0): ByteArray {
        val n = (db.all("SELECT COUNT(*) AS n FROM packet WHERE run = ? AND seq = ? AND flow != ''", run, seq).first()["n"] as Number).toInt() + told(run, seq)
        val us = (db.all("SELECT MIN(us) AS u FROM packet WHERE run = ? AND seq = ?", run, seq).first()["u"] as Number?)?.toLong() ?: 0
        db.transact { db.run("DELETE FROM packet WHERE run = ? AND seq = ?", run, seq); gap(run, seq, n, us) }
        frames.remove(key(run, seq)); announce.remove(key(run, seq))
        return build(run, seq, emptyList(), n, JSONArray(), skipped)
    }

    /** The server refuses even the empty message in place of [seq]. The number is given up, its loss told by a later one. */
    private fun giveUp(run: String, seq: Int) = db.transact {
        val n = told(run, seq)
        db.run("DELETE FROM packet WHERE run = ? AND seq = ?", run, seq); addLost(run, n)
    }

    private fun key(run: String, seq: Int) = (run.hashCode().toLong() shl 20) or seq.toLong()
    private fun keyRun(k: Long) = k and 0xFFFFFL.inv()
    private fun keySeq(k: Long) = (k and 0xFFFFF).toInt()

    /** The message numbers still waiting for this run, lowest first. Already-batched ones keep their number. */
    fun waiting(run: String): List<Int> = db.all("SELECT DISTINCT seq FROM packet WHERE run = ? AND seq > 0 ORDER BY seq", run).map { (it["seq"] as Number).toInt() }

    /** Gives the oldest un-numbered packets the next message number, up to [maxBytes] or [spanUs]. The number, or 0. */
    fun batch(run: String, maxBytes: Int = 1 shl 20, spanUs: Long = 1_000_000): Int {
        val rows = db.all("SELECT id, us, kept FROM packet WHERE run = ? AND seq = 0 ORDER BY id LIMIT 20000", run)
        val lost = (db.all("SELECT lost FROM pseq WHERE run = ?", run).firstOrNull()?.get("lost") as Number?)?.toInt() ?: 0
        if (rows.isEmpty() && lost <= 0) return 0
        val first = rows.firstOrNull()?.get("us") as Long? ?: (System.currentTimeMillis() * 1000)
        var size = 0; val take = ArrayList<Long>()
        for (r in rows) {
            val k = (r["kept"] as Number).toInt()
            if (take.isNotEmpty() && (size + k > maxBytes || (r["us"] as Long) - first > spanUs)) break
            take += r["id"] as Long; size += k
        }
        val seq = ((db.all("SELECT seq FROM pseq WHERE run = ?", run).firstOrNull()?.get("seq") as Number?)?.toInt() ?: 0) + 1
        db.transact {
            // The packets dropped since the last message become this message's `lost`, then pseq.lost is drained by
            // that amount (not set to 0) so a drop the capturer records in the meantime is kept, not overwritten.
            val snap = (db.all("SELECT lost FROM pseq WHERE run = ?", run).firstOrNull()?.get("lost") as Number?)?.toInt() ?: 0
            db.run("INSERT INTO pseq(run, seq, lost) VALUES(?, ?, 0) ON CONFLICT(run) DO UPDATE SET seq = excluded.seq, lost = COALESCE(lost, 0) - ?", run, seq, snap)
            take.forEach { db.run("UPDATE packet SET seq = ? WHERE id = ?", seq, it) }
            gap(run, seq, snap, first)
        }
        return seq
    }

    /**
     * The message for one number: line 1 JSON, a newline, then the packets. Null when that number holds nothing.
     * A flow is listed the first time it appears and again when its host becomes known. [announceAll] re-lists every
     * flow of the run (used for the first message of a connection, since the server may never have stored an earlier
     * announcement). pflow is not marked here: [confirm] marks a flow announced only once its message is on the server.
     */
    fun frame(run: String, seq: Int, announceAll: Boolean = false, skipped: Int = 0): ByteArray? {
        frames[key(run, seq)]?.let { return it }
        val (gaps, rows) = db.all("SELECT flow, us, len, kept, bytes FROM packet WHERE run = ? AND seq = ? ORDER BY id", run, seq).partition { it["flow"] == "" }
        if (rows.isEmpty() && gaps.isEmpty()) return null
        val flows = JSONArray(); val marks = ArrayList<Pair<String, Int>>()
        for (f in rows.map { it["flow"] as String }.distinct()) {
            val p = db.all("SELECT n, id, app, host, announced FROM pflow WHERE run = ? AND id = ?", run, f).firstOrNull() ?: continue
            val was = (p["announced"] as Number?)?.toInt() ?: 0; val host = p["host"] as String?
            val want = if (host != null) 2 else 1
            val show = was == 0 || was == 1 && host != null
            if (show || announceAll) {
                flows.put(JSONObject().put("n", p["n"]).put("id", p["id"]).put("app", p["app"]).put("host", host))
                if (want > was) marks += f to want
            }
        }
        announce[key(run, seq)] = marks
        return build(run, seq, rows, gaps.sumOf { (it["len"] as Number).toInt() }, flows, skipped)
    }

    private fun build(run: String, seq: Int, rows: List<Map<String, Any?>>, lost: Int, flows: JSONArray, skipped: Int): ByteArray {
        // `skipped` tells the server the n messages right before this one were deleted unsent, so `have` moves past them.
        val line = JSONObject().put("run", run).put("seq", seq).put("lost", lost).put("flows", flows)
        if (skipped > 0) line.put("skipped", skipped)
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
    fun pump(run: String, wire: PacketWire, more: () -> Boolean = { true }, onSent: (Long) -> Unit = {}) {
        frames.clear()
        val h0 = wire.have(run)
        // A reconnect that answers less than the server already confirmed means it was restored from a backup (no
        // packets in one). Abandon the run rather than resend gone messages; the fresh run is drained on the next pass.
        if (h0 in 0 until (acked[run] ?: 0)) { restart(run); return }
        if (h0 > 0) {
            onSent(confirm(run, h0))
            // Never hand out a number the server already has, even if the count here was lost.
            db.run("INSERT INTO pseq(run, seq, lost) VALUES(?, ?, 0) ON CONFLICT(run) DO UPDATE SET seq = MAX(COALESCE(seq, 0), excluded.seq)", run, h0)
        }
        val inflight = LinkedHashMap<Int, Boolean>()
        val sent = HashSet<Int>()
        val seqOf = HashMap<String, Int>(); val skips = HashMap<Int, Int>()
        // Numbers already resent as an empty filler after an {"id","error"}. If the server also refuses the filler, we
        // must not resend it forever: close the connection and keep the rest for a later pass.
        val filled = HashSet<Int>()
        var last = h0.coerceAtLeast(0); var seen = -1; var idle = 0; var first = true
        while (more()) {
            while (inflight.size < 8) {
                val seq = waiting(run).firstOrNull { it !in sent } ?: batch(run).takeIf { it > 0 } ?: break
                // The messages between `last` and this one were deleted unsent (trimmed): tell the server to skip them.
                val skip = (seq - 1 - last).coerceAtLeast(0)
                val raw = frame(run, seq, first, skip) ?: run { sent += seq; continue }
                seqOf[wire.send(raw)] = seq; inflight[seq] = true; sent += seq; skips[seq] = skip; last = seq; first = false
            }
            if (inflight.isEmpty()) break
            val a = wire.answer()
            // One answer can confirm eight messages, so the other seven are still on their way when the next run starts.
            // They say nothing about this run: taking their number would delete packets the server never got.
            if (a.optString("run").let { it.isNotEmpty() && !it.equals(run, true) }) continue
            if (a.has("error") && a.optString("id").let { it.isNotEmpty() && it !in seqOf }) continue
            if (a.has("error")) {
                // {"id","error"}: that one message can't be read. Drop its packets, keep its number's place with an
                // empty message, and don't resend it. An error with no id ends the connection: keep all, reconnect.
                val seq = a.optString("id").takeIf { it.isNotEmpty() }?.let { seqOf.remove(it) } ?: throw java.io.IOException("The server ended the connection")
                inflight.remove(seq)
                // The filler itself was refused (e.g. the server can't unseal it). Resending it would spin; close and
                // keep everything else, to be tried on a later connection.
                if (seq in filled) { giveUp(run, seq); throw java.io.IOException("The server refused an empty message") }
                sent += seq; filled += seq
                seqOf[wire.send(drop(run, seq, skips[seq] ?: 0))] = seq; inflight[seq] = true
                continue
            }
            val have = a.optInt("have", -1)
            if (have >= 0) {
                onSent(confirm(run, have)); inflight.keys.retainAll { it > have }; sent.retainAll { it > have }; seqOf.values.retainAll { it > have }; skips.keys.retainAll { it > have }
                // If `have` won't move for STALL answers while messages still wait, the server is stuck behind a gap the
                // `skipped` didn't clear (an older server, or one wedged). The lost was recorded, so stop spinning and
                // let a later pass try rather than wedging the one sender thread.
                if (have > seen) { seen = have; idle = 0 } else if (inflight.isNotEmpty() && ++idle >= STALL) break
            }
        }
    }

    companion object {
        private const val STALL = 8

        /**
         * The hourly cleanup of what no packet needs any more. A run whose packets have all arrived may still be going
         * on, so its last number and its lost count stay: with numbers from 1 again the server would take new messages
         * for repeats, and they would be deleted here without being stored. The newest hundred runs are kept.
         */
        val CLEAN = listOf(
            "DELETE FROM pflow WHERE run NOT IN (SELECT DISTINCT run FROM packet)",
            "DELETE FROM pseq WHERE run NOT IN (SELECT DISTINCT run FROM packet) AND rowid NOT IN (SELECT rowid FROM pseq ORDER BY rowid DESC LIMIT 100)",
        )
    }
}
