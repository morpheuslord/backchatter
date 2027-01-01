package app.backchatter

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.sql.DriverManager

/** The packets channel on a real SQLite: the message framing, the 8-unacked cap and the oldest-first trim. */
class PacketsTest {
    private class Lite : Db {
        val c = DriverManager.getConnection("jdbc:sqlite::memory:")!!.also { c -> Store.TABLES.forEach { c.createStatement().execute(it) } }
        private fun stmt(sql: String, args: Array<out Any?>) = c.prepareStatement(sql).also { s -> args.forEachIndexed { i, a -> s.setObject(i + 1, a) } }
        override fun all(sql: String, vararg args: Any?) = stmt(sql, args).use { s -> s.executeQuery().use { r -> buildList { while (r.next()) add((1..r.metaData.columnCount).associate { r.metaData.getColumnLabel(it) to r.getObject(it).let { x -> if (x is Int) x.toLong() else x } }) } } }
        override fun run(sql: String, vararg args: Any?) { stmt(sql, args).use { it.execute() } }
        override fun transact(work: () -> Unit) = work()
    }

    private val db = Lite(); private val pk = Packets(db)
    private val run = "7f1a2b3c-0000-7000-8000-000000000001"
    private fun grab(n: Int, id: String, host: String?, us: Long, size: Int = 40, app: String = "com.x") = Grab(run, n, id, app, host, us, size, ByteArray(size) { (n + it).toByte() })

    /** Parses a framed message back into its line 1 and its packets. */
    private fun parse(raw: ByteArray): Pair<JSONObject, List<IntArray>> {
        val nl = raw.indexOf('\n'.code.toByte())
        val line = JSONObject(String(raw, 0, nl))
        val out = ArrayList<IntArray>(); var p = nl + 1
        while (p < raw.size) {
            val b = ByteBuffer.wrap(raw, p, 20).order(ByteOrder.LITTLE_ENDIAN)
            val n = b.int; val us = b.long.toInt(); val len = b.int; val kept = b.int
            out += intArrayOf(n, us, len, kept); p += 20 + kept
        }
        return line to out
    }
    private fun ByteArray.indexOf(x: Byte): Int { for (i in indices) if (this[i] == x) return i; return -1 }

    @Test fun `line one and the binary layout are right, flows first then on the known host`() {
        pk.submit(grab(1, "flow-a", null, 0, 40))
        pk.submit(grab(2, "flow-b", "b.example", 10, 50))
        pk.dropped(run, 3)
        val seq = pk.batch(run)
        assertEquals(1, seq)
        val (line, pkts) = parse(pk.frame(run, seq)!!)
        assertEquals(run, line.getString("run")); assertEquals(1, line.getInt("seq")); assertEquals(3, line.getInt("lost"))
        val flows = line.getJSONArray("flows")
        assertEquals(2, flows.length())
        flows.getJSONObject(0).let { assertEquals(1, it.getInt("n")); assertEquals("flow-a", it.getString("id")); assertEquals("com.x", it.getString("app")); assertTrue(it.isNull("host")) }
        flows.getJSONObject(1).let { assertEquals(2, it.getInt("n")); assertEquals("b.example", it.getString("host")) }
        assertEquals(2, pkts.size)
        assertEquals(listOf(1, 0, 40, 40), pkts[0].toList())
        assertEquals(listOf(2, 10, 50, 50), pkts[1].toList())

        // A flow is marked announced only once its message reaches the server.
        pk.confirm(run, seq)
        // The next message: flow a's host is now known, so it is listed again; lost is back to zero.
        pk.submit(grab(1, "flow-a", "a.example", 2_000_000, 30))
        val seq2 = pk.batch(run)
        assertEquals(2, seq2)
        val (line2, _) = parse(pk.frame(run, seq2)!!)
        assertEquals(0, line2.getInt("lost"))
        assertEquals("flow a re-listed with its host", 1, line2.getJSONArray("flows").length())
        line2.getJSONArray("flows").getJSONObject(0).let { assertEquals(1, it.getInt("n")); assertEquals("a.example", it.getString("host")) }
    }

    @Test fun `a batch holds at most one second or one megabyte`() {
        for (i in 0 until 5) pk.submit(grab(1, "f", null, i * 300_000L, 40)) // 0, .3s .. 1.2s
        val seq = pk.batch(run)
        val (_, pkts) = parse(pk.frame(run, seq)!!)
        assertEquals("only the packets within one second", 4, pkts.size)
    }

    private class Wire(val pk: Packets) : PacketWire {
        val sent = ArrayList<JSONObject>()
        var firstAnswerAfter = -1
        override fun have(run: String) = 0
        override fun send(raw: ByteArray): String { val nl = raw.indexOfFirst { it == '\n'.code.toByte() }; sent += JSONObject(String(raw, 0, nl)); return "id${sent.size}" }
        override fun answer(): JSONObject { if (firstAnswerAfter < 0) firstAnswerAfter = sent.size; return JSONObject().put("have", 1_000_000) }
    }

    @Test fun `no more than eight messages wait for an answer`() {
        for (i in 0 until 20) pk.submit(grab(1, "f", "h", i * 2_000_000L, 40)) // each its own second
        val wire = Wire(pk)
        pk.pump(run, wire)
        assertEquals("the cap before the first answer", 8, wire.firstAnswerAfter)
        assertEquals("all twenty go in the end", 20, wire.sent.size)
        assertEquals("nothing is left once the server confirms", 0, pk.count(run))
    }

    @Test fun `the oldest packets are dropped first past the size limit`() {
        for (i in 0 until 10) pk.submit(grab(1, "f", "h", i.toLong(), 100))
        assertEquals(1000L, pk.bytes(run))
        val gone = pk.trim(350)
        assertEquals(7, gone)
        assertEquals(300L, pk.bytes(run))
        // The three newest are the ones that stayed.
        val left = db.all("SELECT us FROM packet ORDER BY us").map { (it["us"] as Number).toInt() }
        assertEquals(listOf(7, 8, 9), left)
    }

    @Test fun `a confirmed message is let go and numbers keep rising`() {
        pk.submit(grab(1, "f", "h", 0, 40)); val s1 = pk.batch(run)
        pk.confirm(run, s1)
        assertEquals(0, pk.count(run))
        pk.submit(grab(1, "f", "h", 2_000_000, 40)); val s2 = pk.batch(run)
        assertEquals("the number rose rather than repeating", 2, s2)
    }

    @Test fun `confirm returns the kept bytes it let go, and zero once they are gone`() {
        pk.submit(grab(1, "f", "h", 0, 40)); pk.submit(grab(1, "f", "h", 1000, 60)) // same second, one message of 100 bytes
        val s = pk.batch(run)
        assertEquals("the bytes reaching the server", 100L, pk.confirm(run, s))
        assertEquals("nothing left to count the second time", 0L, pk.confirm(run, s))
    }

    @Test fun `pump reports each confirmed message's bytes exactly once`() {
        for (i in 0 until 5) pk.submit(grab(1, "f", "h", i * 2_000_000L, 40)) // five packets, five one-packet messages
        var sent = 0L
        pk.pump(run, Wire(pk), onSent = { sent += it })
        assertEquals("every kept byte counted once", 200L, sent)
        assertEquals(0, pk.count(run))
    }

    private fun size(name: String) = Packets::class.java.getDeclaredField(name).apply { isAccessible = true }.get(pk).let { (it as Map<*, *>).size }

    /** Bug 2: a message re-sent on a new connection still names its flows, because marking waits for the confirm. */
    @Test fun `a message resent after a reconnect still carries its flow names`() {
        pk.submit(grab(5, "flow-z", "z.example", 0, 40, app = "com.z"))
        assertEquals(1, pk.batch(run))
        // First connection: the message goes out, but the socket drops before any answer, so nothing is confirmed.
        val drop = object : PacketWire {
            var sent = 0
            override fun have(run: String) = 0
            override fun send(raw: ByteArray): String { sent++; return "id$sent" }
            override fun answer(): JSONObject = throw java.io.IOException("closed")
        }
        runCatching { pk.pump(run, drop) }
        assertEquals(1, drop.sent)
        // Second connection: the server still has nothing, so the resent first message lists the flow with its names.
        val ok = object : PacketWire {
            val sent = ArrayList<ByteArray>()
            override fun have(run: String) = 0
            override fun send(raw: ByteArray): String { sent += raw; return "id${sent.size}" }
            override fun answer(): JSONObject = JSONObject().put("have", 1_000_000)
        }
        pk.pump(run, ok)
        val flows = parse(ok.sent.first()).first.getJSONArray("flows")
        assertEquals("the resent message still names its flow", 1, flows.length())
        flows.getJSONObject(0).let { assertEquals("com.z", it.getString("app")); assertEquals("z.example", it.getString("host")) }
    }

    /** Bug 3: over a long run where confirms keep arriving, the in-memory state per message stays small. */
    @Test fun `frames and announce stay bounded as confirms arrive`() {
        for (i in 0 until 1500) pk.submit(grab(1, "f", "h", i * 2_000_000L, 40)) // each its own one-second message
        val wire = object : PacketWire {
            var got = 0; var peak = 0
            override fun have(run: String) = 0
            override fun send(raw: ByteArray): String { got++; return "id$got" }
            override fun answer(): JSONObject { peak = maxOf(peak, size("frames"), size("announce")); return JSONObject().put("have", got) }
        }
        pk.pump(run, wire)
        assertTrue("every message went", wire.got >= 1500)
        assertEquals("all confirmed", 0, pk.count(run))
        assertTrue("the per-message state never grew past the in-flight window, was ${wire.peak}", wire.peak <= 16)
        assertEquals("nothing is left behind once confirmed", 0, size("frames") + size("announce"))
    }

    /** Bug 4: a trim counts the packets it drops as lost, in the database, so a restart still reports the gap. */
    @Test fun `trimmed packets are counted lost and survive a restart`() {
        for (i in 0 until 10) pk.submit(grab(1, "f", "h", i * 2_000_000L, 100))
        assertEquals(7, pk.trim(350))
        assertEquals("the drop is recorded per run", 7L, (db.all("SELECT lost FROM pseq WHERE run = ?", run).first()["lost"] as Number).toLong())
        val after = Packets(db) // a restart keeps only what the database holds
        val seq = after.batch(run)
        assertEquals("the gap rides out in the next message", 7, parse(after.frame(run, seq)!!).first.getInt("lost"))
        val seq2 = after.batch(run)
        assertEquals("and is drained, not counted twice", 0, parse(after.frame(run, seq2)!!).first.getInt("lost"))
    }

    /** Bug 5: when a numbered message was trimmed away, the server can't confirm past the hole; the phone must not spin. */
    @Test fun `the phone advances past a hole instead of stalling`() {
        pk.submit(grab(1, "f", "h", 0, 200)); assertEquals(1, pk.batch(run))
        pk.submit(grab(1, "f", "h", 2_000_000, 40)); assertEquals(2, pk.batch(run))
        assertEquals("message one is dropped whole, leaving a hole", 1, pk.trim(40))
        assertEquals("the hole is recorded as lost", 1L, (db.all("SELECT lost FROM pseq WHERE run = ?", run).first()["lost"] as Number).toLong())
        val stuck = object : PacketWire {
            var answers = 0
            override fun have(run: String) = 0
            override fun send(raw: ByteArray) = "id"
            override fun answer(): JSONObject { if (++answers > 100) throw IllegalStateException("pump never stopped"); return JSONObject().put("have", 0) }
        }
        pk.pump(run, stuck) // returns rather than spinning forever on a have that can't move
        assertTrue("pump gave up on the stuck server, answers was ${stuck.answers}", stuck.answers in 1..50)
    }

    /** Fix 7a: a message deleted unsent is announced as `skipped` on the next one, so the server moves `have` past it. */
    @Test fun `a trimmed message tells the server to skip it`() {
        pk.submit(grab(1, "f", "h", 0, 200)); assertEquals(1, pk.batch(run))
        pk.submit(grab(1, "f", "h", 2_000_000, 40)); assertEquals(2, pk.batch(run))
        assertEquals("message one is dropped whole", 1, pk.trim(40))
        val wire = object : PacketWire {
            val lines = ArrayList<JSONObject>()
            override fun have(run: String) = 0
            override fun send(raw: ByteArray): String { val nl = raw.indexOfFirst { it == '\n'.code.toByte() }; lines += JSONObject(String(raw, 0, nl)); return "id${lines.size}" }
            override fun answer(): JSONObject = JSONObject().put("have", lines.last().getInt("seq"))
        }
        pk.pump(run, wire)
        assertEquals("then one that tells of the loss", listOf(2, 3), wire.lines.map { it.getInt("seq") }); assertEquals(1, wire.lines[1].getInt("lost"))
        val m = wire.lines[0]
        assertEquals(2, m.getInt("seq"))
        assertEquals("the one deleted message before it is skipped", 1, m.getInt("skipped"))
        assertEquals("the server confirmed past the hole", 0, pk.count(run))
    }

    /** Fix 7b: a restored server knows less than it confirmed, so the run starts over under a fresh id, numbered from 1. */
    @Test fun `a backwards have starts a fresh run`() {
        pk.submit(grab(1, "f", "h", 0, 40)); assertEquals(1, pk.batch(run))
        pk.pump(run, object : PacketWire {
            override fun have(run: String) = 0
            override fun send(raw: ByteArray) = "id"
            override fun answer(): JSONObject = JSONObject().put("have", 1) // the server reaches message one
        })
        assertEquals("the confirmed message is gone", 0, pk.count(run))
        pk.submit(grab(1, "f", "h", 2_000_000, 40)); assertEquals(2, pk.batch(run))
        pk.pump(run, object : PacketWire {
            override fun have(run: String) = 0 // now it answers less than it had confirmed: it was restored
            override fun send(raw: ByteArray) = "id"
            override fun answer(): JSONObject = JSONObject().put("have", 0)
        })
        assertEquals("nothing is left under the old run", 0, pk.count(run))
        val fresh = pk.runs().single()
        assertTrue("a new run id", fresh != run)
        assertEquals("the leftover packet moved to it", 1, pk.count(fresh))
        assertEquals("and is numbered from scratch", 1, pk.batch(fresh))
    }

    /** Fix 2: a refusal (have() throws) ends the attempt and must NOT be mistaken for a backwards have and restart. */
    @Test fun `a refused have does not restart the run`() {
        pk.submit(grab(1, "f", "h", 0, 40)); assertEquals(1, pk.batch(run))
        pk.confirm(run, 1) // acked = 1; a refusal that returned 0 would once have looked like a backwards have
        pk.submit(grab(1, "f", "h", 2_000_000, 40)); assertEquals(2, pk.batch(run))
        val refusing = object : PacketWire {
            override fun have(run: String): Int = throw java.io.IOException("503")
            override fun send(raw: ByteArray) = "id"
            override fun answer(): JSONObject = throw IllegalStateException("nothing should be sent after a refused have")
        }
        assertThrows(java.io.IOException::class.java) { pk.pump(run, refusing) }
        assertEquals("the run is left in place, not abandoned", listOf(run), pk.runs())
        assertEquals("its packet waits for a later pass", 1, pk.count(run))
    }

    /** Fix 3: when the server also refuses the empty filler, the phone closes rather than resending it forever. */
    @Test fun `a refused filler closes the connection instead of looping`() {
        pk.submit(grab(1, "f", "h", 0, 40)); assertEquals(1, pk.batch(run))
        val wire = object : PacketWire {
            var sends = 0
            override fun have(run: String) = 0
            override fun send(raw: ByteArray): String { if (++sends > 50) throw IllegalStateException("pump kept resending the filler"); return "id$sends" }
            override fun answer(): JSONObject = JSONObject().put("id", "id$sends").put("error", "can’t unseal it")
        }
        assertThrows(java.io.IOException::class.java) { pk.pump(run, wire) }
        assertTrue("the real message then one filler, then it stopped, sends was ${wire.sends}", wire.sends in 2..3)
        assertEquals("the unreadable message's packet is gone, the connection closed", 0, pk.count(run))
    }

    /** Fix 7c: {"id","error"} means a message can't be read; its packets go and an empty filler keeps its number's place. */
    @Test fun `a message the server can't read is not resent`() {
        pk.submit(grab(1, "f", "h", 0, 40)); assertEquals(1, pk.batch(run))
        pk.submit(grab(1, "f", "h", 2_000_000, 40)); assertEquals(2, pk.batch(run))
        val wire = object : PacketWire {
            val raws = ArrayList<ByteArray>(); val ids = ArrayList<String>(); var errored = false
            override fun have(run: String) = 0
            override fun send(raw: ByteArray): String { raws += raw; val id = "id${raws.size}"; ids += id; return id }
            override fun answer(): JSONObject = if (!errored) { errored = true; JSONObject().put("id", ids.first()).put("error", "can’t read it") } else JSONObject().put("have", 1_000_000)
        }
        pk.pump(run, wire)
        val seq1 = wire.raws.map { parse(it) }.filter { it.first.getInt("seq") == 1 }
        assertEquals("seq 1: once for real, once as an empty filler, never its packets again", 2, seq1.size)
        assertEquals("the real message carried its packet", 1, seq1.first().second.size)
        assertEquals("the filler carries no packets", 0, seq1.last().second.size)
        assertEquals("and reports the dropped packet as lost", 1, seq1.last().first.getInt("lost"))
        assertEquals("the unreadable message is gone, not left to resend", 0, pk.count(run))
    }

    /** A server that keeps what it is sent, and like the real one takes a number it already has for a repeat. */
    private class Keeper : PacketWire {
        val kept = LinkedHashMap<Int, Int>(); private val asked = ArrayDeque<String>()
        private fun upTo(): Int { var n = 0; while (n + 1 in kept) n++; return n }
        override fun have(run: String) = upTo()
        override fun send(raw: ByteArray): String {
            val nl = raw.indexOfFirst { it == '\n'.code.toByte() }
            kept.putIfAbsent(JSONObject(String(raw, 0, nl)).getInt("seq"), raw.size - nl - 1)
            return "id${kept.size}".also { asked += it }
        }
        override fun answer(): JSONObject = JSONObject().put("id", asked.removeFirst()).put("have", upTo())
    }

    /** Until 1.0.0 the hourly cleanup forgot the last number when nothing waited, and the next hour was lost. */
    @Test fun `packets still arrive after the hourly cleanup found nothing waiting`() {
        val server = Keeper()
        for (i in 0 until 5) pk.submit(grab(1, "f", "h", i * 2_000_000L))
        pk.pump(run, server)
        assertEquals(5, server.kept.size); assertEquals(0, pk.count(run))
        Packets.CLEAN.forEach { db.run(it) }
        for (i in 5 until 8) pk.submit(grab(1, "f", "h", i * 2_000_000L))
        pk.pump(run, server)
        assertEquals("all eight are on the server", 8, server.kept.size)
        assertEquals(0, pk.count(run))
    }

    @Test fun `a lost count outlives the cleanup`() {
        pk.submit(grab(1, "f", "h", 0)); val server = Keeper(); pk.pump(run, server)
        pk.dropped(run, 3)
        Packets.CLEAN.forEach { db.run(it) }
        pk.submit(grab(1, "f", "h", 2_000_000)); val n = pk.batch(run)
        assertEquals(3, parse(pk.frame(run, n)!!).first.getInt("lost"))
    }

    /** A phone whose number was already forgotten goes on where the server is. */
    @Test fun `numbers go on from what the server has`() {
        val server = Keeper(); for (n in 1..4) server.kept[n] = 60
        pk.submit(grab(1, "f", "h", 0)); pk.pump(run, server)
        assertEquals(setOf(1, 2, 3, 4, 5), server.kept.keys)
    }

    @Test fun `the cleanup keeps the numbers of the last hundred runs only`() {
        for (i in 1..150) db.run("INSERT INTO pseq(run, seq, lost) VALUES(?, 1, 0)", "r$i")
        Packets.CLEAN.forEach { db.run(it) }
        val left = db.all("SELECT run FROM pseq").map { it["run"] }
        assertEquals(100, left.size); assertTrue("r150" in left); assertTrue("r50" !in left)
    }

    /** One server for all runs. With [deaf] the phone can't read the answers, as 1.0.0 couldn't over the domain. */
    private class Shelf(val deaf: Boolean = false) : PacketWire {
        val kept = HashMap<String, java.util.TreeSet<Int>>(); private val asked = ArrayDeque<Pair<String, String>>(); private var n = 0
        override fun have(run: String): Int { var k = 0; while (k + 1 in kept[run].orEmpty()) k++; return k }
        override fun send(raw: ByteArray): String {
            val o = JSONObject(String(raw, 0, raw.indexOfFirst { it == '\n'.code.toByte() }))
            kept.getOrPut(o.getString("run")) { java.util.TreeSet() } += o.getInt("seq")
            return "id${++n}".also { asked += it to o.getString("run") }
        }
        override fun answer(): JSONObject { if (deaf) throw java.io.IOException("unreadable"); val (id, r) = asked.removeFirst(); return JSONObject().put("id", id).put("have", have(r)) }
    }
    private val later = "7f1a2b3c-0000-7000-8000-000000000002"
    private fun twoRuns() {
        for (i in 0 until 40) pk.submit(grab(1, "f", "h", i * 2_000_000L))
        while (pk.batch(run) > 0) Unit // numbered, then the app is stopped and opened again: new objects, the same database
        for (i in 40 until 45) pk.submit(Grab(later, 1, "g", "com.x", "h", i * 2_000_000L, 40, ByteArray(40)))
    }
    private fun pass(p: Packets, w: PacketWire) { for (r in p.runs()) p.pump(r, w) }

    @Test fun `packets kept before and after the app was stopped all arrive in one pass`() {
        twoRuns(); val server = Shelf(); val again = Packets(db)
        pass(again, server)
        assertEquals(40, server.kept[run]!!.size); assertEquals(5, server.kept[later]!!.size); assertTrue(again.runs().isEmpty())
    }

    /** What 1.0.0 did: eight messages a pass, and the packets from after the restart wait behind all others. None is lost. */
    @Test fun `with unreadable answers the later run waits its turn and is not lost`() {
        twoRuns(); val server = Shelf(deaf = true); val again = Packets(db); var passes = 0
        while (again.runs().isNotEmpty() && passes < 50) { runCatching { pass(again, server) }; passes++; if (passes == 4) { assertEquals(null, server.kept[later]); assertEquals(5, again.count(later)) } }
        assertEquals(40, server.kept[run]!!.size); assertEquals(5, server.kept[later]!!.size); assertTrue("$passes", passes in 6..8)
    }

    @Test fun `it knows since when packets wait`() {
        assertEquals(0L, pk.oldest())
        pk.submit(grab(1, "f", "h", 5_000_000)); pk.submit(grab(1, "f", "h", 9_000_000))
        assertEquals(5_000L, pk.oldest())
        pk.pump(run, Keeper()); assertEquals(0L, pk.oldest())
    }

    /** The real server answers a whole batch of messages with the same `have`, and names the run in each answer. */
    private class Batching : PacketWire {
        val kept = HashMap<String, java.util.TreeSet<Int>>(); val lost = HashMap<String, Int>()
        private val asked = ArrayList<Pair<String, String>>(); private val ready = ArrayDeque<JSONObject>(); private var n = 0
        override fun have(run: String): Int { var k = 0; while (k + 1 in kept[run].orEmpty()) k++; return k }
        override fun send(raw: ByteArray): String {
            val o = JSONObject(String(raw, 0, raw.indexOfFirst { it == '\n'.code.toByte() })); val r = o.getString("run")
            if (kept.getOrPut(r) { java.util.TreeSet() }.add(o.getInt("seq"))) lost[r] = (lost[r] ?: 0) + o.getInt("lost")
            return "id${++n}".also { asked += it to r }
        }
        override fun answer(): JSONObject {
            if (ready.isEmpty()) { asked.forEach { (id, r) -> ready += JSONObject().put("id", id).put("run", r).put("have", have(r)) }; asked.clear() }
            return ready.removeFirst()
        }
    }

    @Test fun `answers left over from one run don't confirm the next`() {
        for (i in 0 until 20) pk.submit(grab(1, "f", "h", i * 2_000_000L))
        for (i in 20 until 40) pk.submit(Grab(later, 1, "g", "com.x", "h", i * 2_000_000L, 40, ByteArray(40)))
        while (pk.batch(later) > 0) Unit // numbered already, as after a broken connection
        val server = Batching(); pass(pk, server)
        assertEquals(20, server.kept[run]!!.size)
        assertEquals("nothing of the second run was deleted unsent", 20, server.kept[later]!!.size)
        assertEquals(0, pk.count(later))
    }

    @Test fun `an error for a message of another run doesn't end this one`() {
        pk.submit(grab(1, "f", "h", 0))
        val w = object : PacketWire {
            var old = true
            override fun have(run: String) = 0
            override fun send(raw: ByteArray) = "mine"
            override fun answer(): JSONObject = if (old) { old = false; JSONObject().put("id", "older").put("error", "can’t read it") } else JSONObject().put("have", 1)
        }
        pk.pump(run, w); assertEquals(0, pk.count(run))
    }

    @Test fun `a lost count outlives a restart after the message got its number`() {
        pk.submit(grab(1, "f", "h", 0)); pk.dropped(run, 5); val n = pk.batch(run)
        assertEquals(5, parse(Packets(db).frame(run, n)!!).first.getInt("lost"))
        val server = Batching(); Packets(db).pump(run, server); assertEquals(5, server.lost[run])
        assertTrue("told once", pk.runs().isEmpty())
    }

    @Test fun `a lost count goes along to the fresh run`() {
        pk.submit(grab(1, "f", "h", 0)); pk.dropped(run, 5); pk.batch(run); pk.dropped(run, 2)
        val fresh = pk.restart(run); val server = Batching(); pk.pump(fresh, server)
        assertEquals(7, server.lost[fresh]); assertEquals(setOf(1), server.kept[fresh])
    }

    @Test fun `a run trimmed to nothing still tells what was lost`() {
        for (i in 0 until 4) pk.submit(grab(1, "f", "h", i * 2_000_000L))
        assertEquals(4, pk.trim(0)); assertEquals(listOf(run), pk.runs())
        val server = Batching(); pass(pk, server)
        assertEquals(4, server.lost[run]); assertTrue(pk.runs().isEmpty())
    }

    @Test fun `the empty message in place of an unreadable one keeps its lost count and its skips, also after a reconnect`() {
        pk.submit(grab(1, "f", "h", 0, 200)); pk.batch(run)
        pk.submit(grab(1, "f", "h", 2_000_000, 40)); pk.batch(run); pk.trim(40)
        val lines = ArrayList<JSONObject>()
        val w = object : PacketWire {
            override fun have(run: String) = 0
            override fun send(raw: ByteArray): String { lines += JSONObject(String(raw, 0, raw.indexOfFirst { it == '\n'.code.toByte() })); return "id${lines.size}" }
            override fun answer(): JSONObject = if (lines.size == 2) JSONObject().put("id", "id1").put("error", "can’t read it") else throw java.io.IOException("closed")
        }
        runCatching { pk.pump(run, w) }
        assertEquals(listOf(2, 3, 2), lines.map { it.getInt("seq") }) // two, the loss of one, and the empty two
        lines[2].let { assertEquals(2, it.getInt("seq")); assertEquals(1, it.getInt("lost")); assertEquals(1, it.getInt("skipped")) }
        assertEquals("kept until it is confirmed", 1, parse(Packets(db).frame(run, 2)!!).first.getInt("lost"))
    }

    @Test fun `a refused empty message gives its lost count to a later one`() {
        pk.submit(grab(1, "f", "h", 0))
        val no = object : PacketWire { var n = 0
            override fun have(run: String) = 0
            override fun send(raw: ByteArray) = "id${++n}"
            override fun answer(): JSONObject = JSONObject().put("id", "id$n").put("error", "no") }
        runCatching { pk.pump(run, no) }
        assertEquals(1L, (db.all("SELECT lost FROM pseq WHERE run = ?", run).first()["lost"] as Number).toLong())
        assertEquals(0, pk.count(run))
    }
}
