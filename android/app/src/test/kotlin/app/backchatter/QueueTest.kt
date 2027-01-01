package app.backchatter

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.net.Socket
import java.security.KeyPairGenerator
import java.security.Signature
import java.security.spec.ECGenParameterSpec
import java.sql.DriverManager

/** The queue on a real SQLite, with the app's own tables. */
class QueueTest {
    private class Lite : Db {
        val c = DriverManager.getConnection("jdbc:sqlite::memory:")!!.also { c -> Store.TABLES.forEach { c.createStatement().execute(it) } }
        private fun stmt(sql: String, args: Array<out Any?>) = c.prepareStatement(sql).also { s -> args.forEachIndexed { i, a -> s.setObject(i + 1, a) } }
        override fun all(sql: String, vararg args: Any?) = stmt(sql, args).use { s -> s.executeQuery().use { r -> buildList { while (r.next()) add((1..r.metaData.columnCount).associate { r.metaData.getColumnLabel(it) to r.getObject(it).let { x -> if (x is Int) x.toLong() else x } }) } } }
        override fun run(sql: String, vararg args: Any?) { stmt(sql, args).use { it.execute() } }
        override fun transact(work: () -> Unit) = work()
        fun put(t: String, vararg v: Pair<String, Any?>) = run("INSERT OR REPLACE INTO $t(${v.joinToString { it.first }}) VALUES(${v.joinToString { "?" }})", *v.map { it.second }.toTypedArray())
    }

    private val t0 = System.currentTimeMillis() - 3_600_000
    private val db = Lite(); private val q = Queue(db)
    private val keep = ByteArray(32) { 7 }
    private fun maker(contents: Boolean = true, round: Boolean = false, around: Around = Around()) = q.Maker("ph_0123456789ab", "salt", if (contents) Envelope.public(keep) else null, around, round, true)
    private fun flow(id: Long, ended: Long, at: Long = t0 + id, pkg: String = "com.example.a") = db.put("flow", "id" to id, "at" to at, "ended" to ended, "pkg" to pkg, "proto" to 6, "ip" to "192.0.2.1", "port" to 443, "host" to "x.tracker.io", "up" to 10, "down" to 20, "failed" to 0, "blocked" to 0)
    private fun next() = maker().next(1000, 1_000_000, false)
    private fun recs(l: List<Ref> = next()) = l.flatMap { it.lines }.map { JSONObject(it.second) }

    /** One of everything the app keeps. */
    private fun fill() {
        db.put("app", "pkg" to "com.example.a", "label" to "A", "version" to "2", "signer" to "AA", "installer" to null, "system" to 0, "seen" to t0, "removed" to 0)
        db.put("change", "pkg" to "com.example.a", "at" to t0 + 500, "kind" to "version", "was" to "1", "now" to "2")
        db.put("server", "pkg" to "com.example.a", "host" to "x.tracker.io", "first" to t0, "last" to t0, "n" to 1, "up" to 1, "down" to 1)
        db.put("capture", "id" to t0, "name" to "Night", "start" to t0, "ended" to t0 + 60_000, "pkgs" to "[\"com.example.a\"]", "minutes" to 1, "how" to "stopped", "packets" to 1, "steps" to "[{\"k\":\"open\",\"a\":\"com.example.a\",\"n\":30},{\"k\":\"lock\",\"n\":120},{\"k\":\"mark\",\"a\":\"Paid\"}]")
        db.put("mark", "capture" to t0, "at" to t0 + 5000, "label" to "Mine"); db.put("mark", "capture" to t0, "at" to t0 + 9000, "label" to "Paid")
        db.put("gap", "capture" to t0, "at" to t0 + 20_000, "until" to t0 + 25_000, "why" to "No network")
        db.put("usage", "capture" to t0, "at" to t0 + 1000, "pkg" to "com.example.a", "what" to "open"); db.put("usage", "capture" to t0, "at" to t0 + 8000, "pkg" to "", "what" to "off")
        flow(1, t0 + 400); flow(2, t0 + 900, t0 + 800)
        db.put("http", "id" to 5, "at" to t0 + 900, "pkg" to "com.example.a", "host" to "x.tracker.io", "method" to "POST", "path" to "/a?token=abc&m=me@example.com", "status" to 200, "type" to "application/json", "up" to 1, "down" to 2, "ms" to 3,
            "qh" to "POST /a HTTP/1.1\r\nAuthorization: Bearer verysecret\r\nContent-Type: application/json\r\n", "qb" to "{\"password\":\"hunter2\",\"mail\":\"me@example.com\"}".toByteArray(), "rh" to "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\n", "rb" to byteArrayOf(1, 2, 3))
        db.put("personal", "http" to 5, "at" to t0, "kind" to "Location")
        db.put("seen", "kind" to "cell", "key" to "234-15-7-99", "last" to t0, "data" to "{\"gen\":\"4G\",\"mcc\":\"234\",\"mnc\":\"15\",\"area\":7,\"cell\":99,\"operator\":\"Op\"}")
        for (i in 0..2) db.put("place", "kind" to "cell", "key" to "234-15-7-99", "at" to t0 / 600_000 * 600_000 + i, "lat" to 51.48167, "lon" to -0.01456, "level" to -90)
        db.put("seen", "kind" to "wifi", "key" to "aa:bb:cc:dd:ee:ff", "last" to t0, "data" to "{\"ssid\":\"Cafe\",\"channel\":6,\"band\":\"6 GHz\",\"security\":\"Open\"}")
        db.put("place", "kind" to "wifi", "key" to "aa:bb:cc:dd:ee:ff", "at" to t0, "lat" to 51.47, "lon" to -0.02, "level" to -60)
        db.put("seen", "kind" to "ble", "key" to "11:22:33:44:55:66", "last" to t0, "data" to "{}"); db.put("place", "kind" to "ble", "key" to "11:22:33:44:55:66", "at" to t0, "lat" to 1.0, "lon" to 1.0, "level" to -50)
        db.put("run", "id" to 1, "tool" to "sat", "at" to t0, "state" to "ok", "result" to "No spoofing", "data" to "{\"sats\":[{\"sys\":\"GPS\",\"id\":7,\"az\":10.5,\"el\":40,\"db\":33.1,\"used\":true},{\"sys\":\"NavIC\",\"id\":2,\"db\":30}],\"lat\":51.47,\"lon\":-0.02,\"accuracy\":4.2}")
        db.put("run", "id" to 2, "tool" to "ble", "at" to t0, "state" to "ok", "result" to "3 near", "data" to "{}")
        db.put("run", "id" to 3, "tool" to "posture", "at" to t0, "state" to "ok", "result" to "Nothing to fix", "data" to "{\"checks\":[]}")
        db.put("run", "id" to 4, "tool" to "aux", "at" to t0, "state" to "ok", "result" to "Done", "data" to "{\"op\":\"wifi.capture\",\"name\":\"\",\"ms\":9000,\"file\":\"a.pcap\",\"frames\":3,\"args\":{\"channel\":6}}")
        db.put("finding", "key" to "cell:234-15-7-99", "tool" to "cell", "first" to t0, "last" to t0, "state" to "stop", "title" to "Tower 99 looks odd", "detail" to "d", "advice" to "a")
        db.put("finding", "key" to "ble:1", "tool" to "ble", "first" to t0, "last" to t0, "state" to "stop", "title" to "Tag", "detail" to "d", "advice" to "a")
        db.put("tag", "id" to "0193f0c2-0000-7000-8000-000000000009", "name" to "Door", "type" to "url", "ndef" to byteArrayOf(1, 2), "made" to t0, "changed" to t0, "rev" to 3, "lock" to 0, "written" to 1)
    }

    @Test fun `history and new rows are queued, for the chosen kinds only`() {
        flow(1, t0 + 5)
        q.enable("net")
        flow(2, 0); assertEquals("an open connection waits until it ends", 1, q.count())
        flow(2, t0 + 9); flow(3, 0); db.run("UPDATE flow SET ended = at WHERE ended = 0")
        assertEquals(listOf("flow:1", "flow:2", "flow:3"), next().map { it.id })
        fill(); assertEquals(setOf("net"), q.counts().keys)
        q.disable("net"); flow(9, t0 + 9); assertEquals(0, q.count())
    }

    @Test fun `bluetooth is never sent`() {
        Queue.GROUPS.forEach(q::enable); fill()
        assertFalse(recs().any { "11:22:33" in it.toString() || it.getJSONObject("body").optString("tool") == "ble" || it.getJSONObject("body").optString("title") == "Tag" })
        assertNull(Queue.group("ble.seen"))
    }

    @Test fun `each kind has the fields of the protocol`() {
        fill(); Queue.GROUPS.forEach(q::enable)
        val l = recs(); val by = l.groupBy { it.getString("kind") }
        assertEquals(setOf("app", "app.change", "server", "flow", "http", "session", "app.use", "tower.seen", "wifi.seen", "sat.seen", "sat.fix", "tool.run", "board.job", "finding", "tower.alert", "nfc.tag"), by.keys)
        assertEquals("one reading of a tower in ten minutes", 1, by["tower.seen"]!!.size)
        by["tower.seen"]!![0].let { assertEquals("LTE", it.getJSONObject("body").getString("radio")); assertEquals(-90, it.getJSONObject("body").getInt("dbm")); assertEquals(51.48167, it.getJSONObject("place").getDouble("lat"), 0.0) }
        // Fix 7: the band rides along, so the server tells 6 GHz networks from 5 GHz ones.
        by["wifi.seen"]!![0].let { assertEquals("6 GHz", it.getJSONObject("body").getString("band")); assertEquals("aa:bb:cc:dd:ee:ff", it.getJSONObject("body").getString("bssid")) }
        by["flow"]!!.sortedBy { it.getLong("at") }.map { it.getJSONObject("body").getString("version") }.let { assertEquals("the version it had then", listOf("1", "2"), it) }
        val s = by["session"]!![0]
        assertTrue(by["flow"]!!.all { it.getString("session") == s.getString("id") } && by["app.use"]!!.size == 2)
        assertEquals(listOf("open", "lock", "mark", "mark", "stop"), s.getJSONObject("body").getJSONArray("steps").let { a -> List(a.length()) { a.getJSONObject(it).getString("type") } })
        assertEquals("no_network", s.getJSONObject("body").getJSONObject("quality").getJSONArray("gaps").getJSONObject(0).getString("reason"))
        assertEquals(1, by["sat.seen"]!![0].getJSONObject("body").getJSONArray("sats").length())
        by["nfc.tag"]!![0].let { assertEquals("0193f0c2-0000-7000-8000-000000000009", it.getString("id")); assertEquals(3, it.getInt("rev")); assertEquals("AQI=", it.getJSONObject("body").getString("ndef")) }
        assertEquals(1000, JSONObject(maker(round = true).next(1000, 1_000_000, false).first { it.id.startsWith("cell") }.lines[0].second).getJSONObject("place").getInt("rounded_m"))
    }

    @Test fun `recordings wait beside the records, and only finished ones`() {
        q.enable("radio"); q.enable("packets")
        db.put("capture", "id" to 9, "start" to t0, "ended" to 0, "packets" to 1); db.put("capture", "id" to 8, "start" to t0, "ended" to t0 + 1)
        db.put("run", "id" to 7, "tool" to "aux", "at" to t0, "state" to "ok", "result" to "x", "data" to "{\"op\":\"wifi.survey\",\"found\":[{\"name\":\"\\\"file\\\":\\\"x\"}]}")
        fill()
        assertTrue("not in a batch", next().isEmpty())
        assertEquals(listOf("file:4", "tape:$t0"), q.clips().map { it.id }.sorted())
        db.run("UPDATE capture SET ended = ? WHERE id = 9", t0 + 5); assertEquals(3, q.clips().size)
        val (file, tape) = q.clips().sortedBy { it.id }.let { l -> l[0] to l.first { it.capture == t0 } }
        assertEquals("a.pcap", file.file)
        val r = JSONObject(maker().clip(file, "ab")!!.lines.single().second)
        r.getJSONObject("body").let { assertEquals("Wi-Fi, channel 6", it.getString("name")); assertEquals("pcap", it.getString("format")); assertEquals(6, it.getInt("channel")); assertEquals(3, it.getInt("frames")) }
        assertEquals("[\"sha256:ab\"]", r.getJSONArray("files").toString()); assertEquals(t0 - 9000, r.getLong("at"))
        assertEquals(Queue.session(t0, "salt"), JSONObject(maker().clip(tape, "ab")!!.lines.single().second).getString("session"))
        q.settle(listOf(maker().clip(file, "ab")!!), mapOf(r.getString("id") to null)); assertFalse(q.holds(file))
        q.settle(listOf(maker().clip(tape, "ab")!!).map { Ref(it.id, it.group, it.token, listOf(it.id to "")) }, mapOf(tape.id to "No")); assertEquals("packets", q.refused().single()["group"])
        q.again(); assertFalse(q.holds(tape)); assertEquals(2, q.clips().size)
        db.run("DELETE FROM capture"); assertTrue(q.clips().all { it.file == null && it.capture == null })
        q.disable("packets"); assertEquals(0, q.count())
    }

    @Test fun `a file name can't lead out of its folder`() {
        q.enable("radio")
        for ((i, n) in listOf("../x", "/etc/hosts", "..").withIndex()) db.put("run", "id" to i, "tool" to "aux", "at" to t0, "data" to JSONObject().put("file", n).toString())
        assertTrue(q.clips().all { it.file == null })
    }

    @Test fun `contents are sealed, without passwords or addresses`() {
        fill(); q.enable("raw")
        val r = recs().single()
        // Without the sealed part: it is random text, and now and then it spells "abc".
        val open = JSONObject(r.toString()).apply { remove("sealed") }.toString()
        assertFalse(listOf("abc", "me@example.com", "hunter2", "verysecret").any { it in open })
        val body = Envelope.gunzip(Envelope.open(java.util.Base64.getDecoder().decode(r.getString("sealed")), keep, Envelope.info("contents", "ph_0123456789ab", r.getString("id"), r.getLong("at"))), 1_000_000)
        val c = JSONObject(String(body))
        assertFalse(listOf("me@example.com", "hunter2", "verysecret").any { it in c.toString() })
        assertTrue(c.getJSONObject("req").getString("body").contains("email-")); assertEquals(3, c.getJSONObject("res").getInt("size"))
        assertEquals("[\"contents\",\"personal\",\"location\"]", r.getJSONArray("labels").toString())
    }

    @Test fun `answers settle the queue`() {
        q.enable("net"); for (i in 1L..4) flow(i, t0 + 9)
        val l = next()
        flow(2, t0 + 99) // written again while it was on its way
        q.settle(l, mapOf(l[0].lines[0].first to null, l[1].lines[0].first to null, l[2].lines[0].first to "the phone's clock is ahead"))
        assertEquals(listOf("flow:2", "flow:4"), next().map { it.id })
        assertEquals("the phone's clock is ahead", q.refused().single()["why"])
        q.again(); assertEquals(3, next().size); assertEquals(0, q.refused().size)
    }

    @Test fun `one capture goes as a whole, even with its switches off`() {
        fill(); q.capture(t0, false, "Anything odd?")
        val l = recs()
        assertEquals("with its packets", listOf("tape:$t0"), q.clips().map { it.id })
        assertEquals(setOf("session", "app.use", "flow"), l.map { it.getString("kind") }.toSet())
        l.first { it.getString("kind") == "session" }.getJSONObject("body").let { assertTrue(it.getBoolean("analyse")); assertEquals("Anything odd?", it.getString("intent")) }
    }

    @Test fun `a row that was cleared meanwhile gives nothing and is let go`() {
        q.enable("net"); flow(1, t0 + 9); db.run("DELETE FROM flow")
        val l = next(); assertTrue(l.single().lines.isEmpty()); q.gone(l); assertEquals(0, q.count())
    }

    @Test fun `a flow carries the wifi link it ran over, as the wifi_link uuid`() {
        q.enable("net")
        val link = WifiLink.idFor(t0, 5, "salt")
        java.util.UUID.fromString(link) // the link id the server gets is a real UUID, like the wifi.link record's own id
        db.put("flow", "id" to 1, "at" to t0 + 1, "ended" to t0 + 9, "pkg" to "com.example.a", "proto" to 6, "ip" to "192.0.2.1", "port" to 443, "host" to "h", "up" to 1, "down" to 2, "failed" to 0, "blocked" to 0, "link" to link)
        flow(2, t0 + 9) // opened before tracking caught a link, so it sends none
        val byLink = recs().partition { it.getJSONObject("body").has("link") }
        assertEquals("one flow sends a link, one none", 1 to 1, byLink.first.size to byLink.second.size)
        assertEquals(link, byLink.first.single().getJSONObject("body").getString("link"))
    }

    @Test fun `a tower carries its timing advance and the open map's position`() {
        db.put("seen", "kind" to "cell", "key" to "234-15-7-42", "last" to t0, "data" to "{\"gen\":\"4G\",\"mcc\":\"234\",\"mnc\":\"15\",\"area\":7,\"cell\":42,\"operator\":\"Op\",\"ta\":11}")
        db.put("place", "kind" to "cell", "key" to "234-15-7-42", "at" to t0 / 600_000 * 600_000, "lat" to 51.47, "lon" to -0.02, "level" to -85)
        db.put("seen", "kind" to "mast", "key" to "234-15-7-42", "first" to t0, "last" to t0, "n" to 1, "lat" to 51.48, "lon" to -0.01, "data" to "{\"radius\":1200.0}")
        q.enable("cell")
        val tower = recs().first { it.getString("kind") == "tower.seen" }.getJSONObject("body")
        assertEquals("timing advance, for the distance ring", 11, tower.getInt("ta"))
        assertEquals(51.48, tower.getDouble("cell_lat"), 0.0)
        assertEquals(-0.01, tower.getDouble("cell_lon"), 0.0)
        assertEquals(1200.0, tower.getDouble("cell_m"), 0.0)
        assertEquals("BeaconDB", tower.getString("cell_from"))
    }

    /**
     * Against a real server: BC_SERVER is its address and BC_CODE a file with the pairing code from the screen. It pairs,
     * writes the digits next to that file, and goes on once a file "<code>.ok" says the owner confirmed.
     */
    @Test fun `a real server takes it all`() {
        val url = System.getenv("BC_SERVER"); assumeTrue(url != null)
        val f = java.io.File(System.getenv("BC_CODE")); val o = JSONObject(f.readText())
        val at = Address.of(url, plain = true)!!; val dial = { a: Address, _: Int -> Socket(a.host, a.port) }
        val sign = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
        val secret = ByteArray(32).also(java.security.SecureRandom()::nextBytes)
        val ask = JSONObject().put("code", o.getString("code")).put("sign_key", Envelope.b64(sign.public.encoded)).put("seal_key", Envelope.b64(Envelope.public(secret))).put("name", "Kotlin").put("kind", "phone").put("approves", true)
        val got = JSONObject(String(Peer.call(at, dial, "POST", "/ingest/v1/pair", listOf("Content-Type" to "application/json"), ask.toString().toByteArray(), 20_000)))
        assertEquals(o.getString("key"), got.getString("server_key"))
        val digits = Envelope.digits(Envelope.unb64(o.getString("key")), o.getString("code"), sign.public.encoded, Envelope.public(secret))
        assertEquals(digits, got.getString("digits"))
        val device = got.getString("device")
        val p = Peer(at, device, Envelope.unb64(o.getString("key")), secret, { b -> Signature.getInstance("SHA256withECDSA").run { initSign(sign.private); update(b); sign() } }, dial)
        assertEquals(409, org.junit.Assert.assertThrows(Turned::class.java) { p.ask("sessions") }.status)
        java.io.File(f.path + ".digits").writeText("$device $digits")
        for (i in 0..100) { if (java.io.File(f.path + ".ok").exists()) break; Thread.sleep(200) }

        fill(); Queue.GROUPS.forEach(q::enable)
        val m = q.Maker(device, "s$t0", Envelope.unb64(got.getString("contents_key")), Around(), false, true)
        val l = m.next(1000, 1_000_000, false); val lines = l.flatMap { it.lines }.map { it.second }
        val r = JSONObject(p.batch(lines).first)
        assertEquals(r.toString(), lines.size, r.getInt("stored"))
        assertEquals("received", JSONArray(p.ask("sessions")).getJSONObject(0).getString("state"))
        assertEquals("Door", JSONArray(p.ask("tags")).getJSONObject(0).getString("name"))
        // A recording of two parts, of which the first try only gets one across.
        val rec = java.io.File.createTempFile("bcrec", ".pcap")
        try {
            app.backchatter.engine.Pcap(105).use { c -> c.open(rec); val b = ByteArray(1500).also(java.util.Random(1)::nextBytes); b[0] = 8; for (i in 0 until 6000) c.packet(b, b.size, (t0 + i) * 1000) }
            var n = 0
            assertNull(Files.send(p, rec, { n == 0 }, { true }) { n++ })
            val size = rec.length(); assertEquals(listOf(0), p.file(Files.name(rec), ((size + Files.PART - 1) / Files.PART).toInt()))
            val sha = Files.send(p, rec, { true }, { true }) { n++ }!!
            assertEquals(2, n); assertTrue(p.file(sha, 2).isEmpty())
            val x = m.clip(q.clips().first { it.file != null }, sha)!!
            assertEquals(1, JSONObject(p.batch(x.lines.map { it.second }).first).getInt("stored"))
            java.io.File(f.path + ".sha").writeText("$sha $size")
        } finally { rec.delete() }
        // A browser that waits to sign in, whose screen shows the second number.
        JSONArray(p.ask("approvals")).let { a -> if (a.length() > 0) a.getJSONObject(0).let { x -> assertEquals("approved", JSONObject(p.approve(x.getString("id"), x.getJSONArray("numbers").getInt(1))).getString("state")) } }
        flow(50, t0 + 9)
        p.live().use { w ->
            assertEquals(0, JSONObject(w.send(emptyList()).first).getInt("stored"))
            val x = m.next(1000, 1_000_000, true).first { it.id == "flow:50" }.lines.map { it.second }
            assertEquals(1, JSONObject(w.send(x).first).getInt("stored"))
            assertEquals(1, JSONObject(w.send(x + "{\"id\":\"x\"}").first).getJSONArray("refused").length())
            assertEquals(1, JSONObject(w.send(x + List(2000) { "{\"id\":\"${java.util.UUID.randomUUID()}\",\"kind\":\"flow\",\"at\":$t0,\"body\":{\"app\":\"a${Math.random()}\"}}" }).first).getInt("duplicate"))
        }
        java.io.File(f.path + ".done").writeText(r.toString())
    }

    /** With "Round places" on, a tool's own data still carried the exact place. */
    @Test fun `no exact place leaves when places are rounded`() {
        fill(); Queue.GROUPS.forEach(q::enable)
        db.put("run", "id" to 77, "tool" to "cell", "at" to t0, "state" to "ok", "result" to "x", "data" to "{\"lat\":51.48167,\"lon\":-0.02345,\"accuracy\":4.2,\"list\":[{\"place\":{\"latitude\":51.48167,\"longitude\":-0.02345}}]}")
        val sent = maker(round = true).next(1000, 1_000_000, false).flatMap { it.lines }.map { it.second }
        assertTrue(sent.any { "51.48" in it })
        assertEquals(emptyList<String>(), sent.filter { Regex("""-?\d+\.\d{3,}""").findAll(it.substringBefore("\"raw")).any { m -> m.value.startsWith("51.4") || m.value.startsWith("-0.0") } })
        val o = Queue.blur(JSONObject("{\"lat\":51.48167,\"accuracy\":4.2,\"n\":[{\"accuracy\":3}]}")) as JSONObject
        assertEquals(51.48, o.getDouble("lat"), 0.0); assertEquals(false, o.has("accuracy")); assertEquals(1000, o.getInt("rounded_m"))
        assertEquals("only where a place is", 3, o.getJSONArray("n").getJSONObject(0).getInt("accuracy"))
    }
}
