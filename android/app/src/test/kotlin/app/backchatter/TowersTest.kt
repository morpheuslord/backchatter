package app.backchatter

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.sql.DriverManager

/** What is remembered about towers, on a real SQLite. */
class TowersTest {
    private class Lite(make: List<String> = Store.TABLES) : Db {
        val c = DriverManager.getConnection("jdbc:sqlite::memory:")!!.also { c -> make.forEach { c.createStatement().execute(it) } }
        private fun stmt(sql: String, args: Array<out Any?>) = c.prepareStatement(sql).also { s -> args.forEachIndexed { i, a -> s.setObject(i + 1, a) } }
        override fun all(sql: String, vararg args: Any?) = stmt(sql, args).use { s -> s.executeQuery().use { r -> buildList { while (r.next()) add((1..r.metaData.columnCount).associate { r.metaData.getColumnLabel(it) to r.getObject(it).let { x -> if (x is Int) x.toLong() else x } }) } } }
        override fun run(sql: String, vararg args: Any?) { stmt(sql, args).use { it.execute() } }
        override fun transact(work: () -> Unit) = work()
        fun columns(t: String) = all("PRAGMA table_info($t)").map { it["name"] as String }.toSet()
        fun seen(kind: String) = all("SELECT * FROM seen WHERE kind = ? ORDER BY key", kind)
    }
    private fun tower(cell: Long?, level: Int, own: Boolean = false, code: Int? = 7, ta: Int? = null, channel: Int = 1300) =
        mapOf("gen" to "4G", "own" to own, "mcc" to if (cell == null) null else "001", "mnc" to if (cell == null) null else "01", "area" to if (cell == null) null else 12, "cell" to cell, "code" to code, "channel" to channel, "band" to 3, "operator" to "Test", "level" to level, "ta" to ta)
    private val day = 86_400_000L; private val t0 = 1_800_000_000_000L

    @Test fun `two SIMs make one list, and a neighbour that is a tower in use isn't listed twice`() {
        val l = Towers.merge(listOf(tower(5, -90, own = true), tower(null, -100, code = 9), tower(5, -91), tower(null, -92), tower(6, -95, code = 8), tower(6, -95, own = true, code = 8), tower(null, -101, code = 9)))
        assertEquals(listOf("001-01-12-5", "4G 1300 9", "001-01-12-6"), l.map(Towers::id))
        assertEquals(listOf(true, false, true), l.map { it["own"] })
    }

    @Test fun `a tower keeps its first and last time, how often it was heard, and its best and last strength`() {
        val db = Lite()
        assertTrue(Towers.saw(db, tower(5, -90, ta = 6), t0, 10.0, 20.0)!!.second)
        // Still the same look: later and stronger, but not heard once more.
        assertFalse(Towers.saw(db, tower(5, -80), t0 + 60_000, 10.0, 20.0, again = true)!!.second)
        Towers.saw(db, tower(5, -110), t0 + day, null, null)
        // No strength given doesn't wipe the last one.
        Towers.saw(db, tower(5, -140), t0 + 2 * day, 10.01, 20.0)
        val r = db.seen("cell").single(); val d = JSONObject(r["data"] as String)
        assertEquals(listOf(t0, t0 + 2 * day, 3L, 10.01), listOf(r["first"], r["last"], r["n"], r["lat"]))
        assertEquals(listOf(-80, -110, "Test", 3), listOf(d.getInt("best"), d.getInt("level"), d.getString("operator"), d.getInt("band")))
        assertEquals(listOf<Any?>(6L, null), db.all("SELECT ta FROM place ORDER BY at").map { it["ta"] })
    }

    @Test fun `a neighbour without a number is kept apart, and joined only with one near by`() {
        val db = Lite()
        assertEquals("4G 1300 7", Towers.saw(db, tower(null, -100), t0, 10.0, 20.0)!!.first)
        assertEquals("4G 1300 7", Towers.saw(db, tower(null, -95), t0 + day, 10.02, 20.0)!!.first)
        // About 110 km on, the same channel and code are another neighbour. Each is found again.
        assertEquals("4G 1300 7#2", Towers.saw(db, tower(null, -99), t0 + day, 11.0, 20.0)!!.first)
        assertEquals("4G 1300 7#3", Towers.saw(db, tower(null, -99), t0 + day, 12.0, 20.0)!!.first)
        assertEquals("4G 1300 7#2", Towers.saw(db, tower(null, -99), t0 + 2 * day, 11.01, 20.0)!!.first)
        assertEquals("4G 1300 7", Towers.saw(db, tower(null, -99), t0 + 2 * day, 10.0, 20.0)!!.first)
        // Another code that starts the same is no relative, and nothing to tell it by is nothing to keep.
        assertEquals("4G 1300 77", Towers.saw(db, tower(null, -99, code = 77), t0, 10.0, 20.0)!!.first)
        assertNull(Towers.saw(db, tower(null, -99, code = null), t0, 10.0, 20.0))
        assertEquals(emptyList<Any>(), db.seen("cell"))
        assertEquals(4, db.seen("near").size)
    }

    @Test fun `neighbours never go to the server`() {
        val db = Lite(); val q = Queue(db); q.enable("cell")
        Towers.saw(db, tower(null, -100), t0, 10.0, 20.0); assertEquals(0, q.count())
        Towers.saw(db, tower(5, -100), t0, 10.0, 20.0); assertEquals(1, q.count())
    }

    @Test fun `places are one for each spot, with the strongest reading and its timing advance`() {
        val db = Lite()
        for (i in 0 until 50) Towers.place(db, "cell", "a", tower(5, -100 + i % 10, ta = i % 10), t0 + i * 700_000, 10.0, 20.0)
        Towers.place(db, "cell", "a", tower(5, -70, ta = 1), t0, 10.01, 20.0)
        assertEquals(51, db.all("SELECT * FROM place").size)
        assertEquals(setOf(-91L to 9L, -70L to 1L), Towers.places(db, "cell").map { it["level"] to it["ta"] }.toSet())
    }

    @Test fun `three months, then it goes`() {
        val db = Lite(); val now = t0 + 200 * day
        for ((i, age) in listOf(1L, 89L, 91L).withIndex()) { Towers.saw(db, tower(i.toLong(), -90), now - age * day, 10.0, 20.0); Towers.saw(db, tower(null, -90, code = 30 + i), now - age * day, 10.0, 20.0) }
        db.run("INSERT INTO seen(kind, key, last) VALUES('ble', 'x', ?)", now - 2 * day)
        Store.fade({ sql, before -> db.run(sql, before) }, now)
        assertEquals(listOf("001-01-12-0", "001-01-12-1"), db.seen("cell").map { it["key"] })
        assertEquals(2, db.seen("near").size); assertEquals(0, db.seen("ble").size); assertEquals(4, db.all("SELECT * FROM place").size)
    }

    @Test fun `an older database gets the new column and keeps its towers`() {
        val old = Store.TABLES.map { if (it.startsWith("CREATE TABLE place(")) it.replace(", ta INTEGER", "") else it }
        val db = Lite(old); assertFalse("ta" in db.columns("place"))
        db.run("INSERT INTO seen(kind, key, first, last, n, data) VALUES('cell', '001-01-12-5', ?, ?, 4, ?)", t0, t0 + day, """{"gen":"4G","cell":5,"operator":"Test"}""")
        db.run("INSERT INTO place(kind, key, at, lat, lon, level) VALUES('cell', '001-01-12-5', ?, 10.0, 20.0, -90)", t0)
        Store.grow({ db.run(it) }, db::columns); Store.grow({ db.run(it) }, db::columns)
        assertTrue("ta" in db.columns("place"))
        assertEquals(mapOf("level" to -90L, "ta" to null), db.all("SELECT level, ta FROM place").single())
        Towers.saw(db, tower(5, -85, ta = 3), t0 + 2 * day, 10.0, 20.0)
        db.seen("cell").single().let { assertEquals(listOf(t0, t0 + 2 * day, 5L), listOf(it["first"], it["last"], it["n"])) }
    }

    @Test fun `what earlier versions left in their results joins the history once`() {
        val db = Lite()
        fun run(at: Long, vararg t: Map<String, Any?>) = db.run("INSERT INTO run(tool, at, data) VALUES('cell', ?, ?)", at, JSONObject().put("lat", 10.0).put("lon", 20.0).put("towers", JSONArray(t.map { Tools.json(it) })).toString())
        db.run("INSERT INTO seen(kind, key, first, last, n, data) VALUES('cell', '001-01-12-5', ?, ?, 2, ?)", t0, t0 + day, """{"gen":"4G","cell":5}""")
        run(t0, tower(5, -80), tower(null, -100)); run(t0 + day, tower(5, -95), tower(null, -105), tower(null, -99, code = 9) + ("gone" to true), tower(77, -99))
        db.run("INSERT INTO run(tool, at, data) VALUES('cell', ?, 'broken')", t0)
        // Heard since the new version came, before the old results were read.
        Towers.saw(db, tower(null, -90), t0 + 9 * day, 10.0, 20.0)
        Towers.refill(db); Towers.refill(db)
        val (a, b) = db.seen("near")
        assertEquals(listOf("4G 1300 7", t0, t0 + 9 * day, 3L), listOf(a["key"], a["first"], a["last"], a["n"]))
        assertEquals(listOf(-90, -90), JSONObject(a["data"] as String).let { listOf(it.getInt("level"), it.getInt("best")) })
        assertEquals(listOf<Any?>("4G 1300 9", 1L, null), listOf(b["key"], b["n"], b["lat"]))
        // A tower that isn't kept any more doesn't come back. One that is gets its strengths.
        JSONObject(db.seen("cell").single()["data"] as String).let { assertEquals(listOf(-80, -95), listOf(it.getInt("best"), it.getInt("level"))) }
        Store.fade({ sql, before -> db.run(sql, before) }, t0 + 9 * day)
        assertEquals("the mark that it was done stays", 1, db.seen("nearfill").size)
    }
}
