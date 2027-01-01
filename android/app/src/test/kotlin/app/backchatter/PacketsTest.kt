package app.backchatter

import org.json.JSONObject
import org.junit.Assert.assertEquals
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
        override fun send(raw: ByteArray) { val nl = raw.indexOfFirst { it == '\n'.code.toByte() }; sent += JSONObject(String(raw, 0, nl)) }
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
}
