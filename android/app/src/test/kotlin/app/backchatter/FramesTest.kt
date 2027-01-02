package app.backchatter

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import java.io.RandomAccessFile
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.random.Random

class FramesTest {
    private fun read(r: FrameReader, b: ByteArray, step: Int = b.size.coerceAtLeast(1)): List<Frame> = buildList { b.toList().chunked(step).forEach { r.push(it.toByteArray(), it.size) { f -> add(f) } } }

    @Test fun `every length comes back, in any pieces`() {
        val rnd = Random(1); val r = FrameReader()
        for ((i, n) in (listOf(0, 1, 245, 246, 247, 253, 254, 255, 500, 508, 4095, 4096)).withIndex()) for (fill in 0..2) {
            val p = ByteArray(n) { if (fill == 0) 0 else if (fill == 1) 7 else rnd.nextInt(3).toByte() }
            val wire = Frames.encode(3, i * 3 + fill, p)
            assertEquals(wire.size - 1, wire.indexOf(0)); assertTrue(wire.size - 1 <= Frames.WIRE)
            val f = read(r, wire, 1 + rnd.nextInt(700)).single()
            assertEquals(3, f.type); assertEquals(i * 3 + fill, f.seq); assertArrayEquals(p, f.payload)
        }
        assertEquals(0, r.bad); assertEquals(0, r.lost)
    }

    /** The expected bytes come from the separate Python client, firmware/tools/bcctl.py. */
    @Test fun `matches the other client byte for byte`() =
        assertEquals("0b010102017b7db6544a0e00", Frames.encode(1, 258, "{}".toByteArray()).joinToString("") { "%02x".format(it) })

    @Test fun `damage, garbage, other versions and endless frames`() {
        val r = FrameReader(); val good = Frames.encode(2, 5, "{\"id\":1}".toByteArray())
        for (i in 0 until good.size - 1) { val b = good.clone(); b[i] = (b[i].toInt() xor 0x41).toByte(); assertTrue(read(r, b).isEmpty()); read(r, byteArrayOf(0)) }
        assertTrue(r.bad >= good.size - 1)
        val before = r.bad
        // The chip prints text before its firmware starts. It ends at the first zero, so the frame after that is whole.
        assertEquals(1, read(r, "ESP-ROM:esp32p4\r\nboot:0x1f\r\n".toByteArray() + 0 + good).size); assertEquals(before + 1, r.bad)
        assertEquals(1, read(r, ByteArray(200_000) { 1 } + 0 + good, 4096).size); assertEquals(before + 2, r.bad)
        val raw = byteArrayOf(2, 3, 0, 0); val c = java.util.zip.CRC32().apply { update(raw) }.value
        assertTrue(read(r, Frames.cobs(raw + ByteArray(4) { (c shr (8 * it)).toByte() }) + 0).isEmpty()); assertEquals(1, r.foreign)
    }

    @Test fun `counts what got lost, and not a restart`() {
        val r = FrameReader()
        for (s in listOf(65533, 65535, 0, 3, 40_000, 0, 1)) read(r, Frames.encode(3, s, ByteArray(0)))
        assertEquals(3, r.lost)
    }

    @Test fun `radio frames are checked against their own length`() {
        val p = byteArrayOf(1, 6, -52, 1, 64, 66, 15, 0, 0, 0, 0, 0, 0x2c, 1, 3, 0, 8, 2, 3)
        val h = Heard.of(p)!!
        assertEquals(listOf(true, 6, -52, true, 1_000_000L, 300, 'd'), listOf(h.wifi, h.channel, h.rssi, h.cut, h.us, h.whole, h.kind))
        assertNull(Heard.of(p.copyOf(18))); assertNull(Heard.of(ByteArray(5))); assertNull(Heard.of(p.clone().also { it[0] = 9 }))
    }

    @Test fun `a stick that types is odd, and a headset isn't`() {
        fun odd(name: String, vararg p: Part) = Claims.odd(p.mapNotNull(Claims::of).map { it.first }.toSet(), name)
        val disk = Part(8, 6, 0x50); val keys = Part(3, 1, 1); val net = Part(2, 6, 0)
        assertEquals("stop" to "a keyboard", odd("Anything", disk, keys)); assertEquals("stop" to "a keyboard", odd("USB-C Cable", keys))
        assertEquals("stop" to "a network card", odd("", disk, net)); assertEquals("stop" to "a network card", odd("", disk, Part(0xe0, 1, 3)))
        assertNull(odd("Keyboard K380", keys)); assertNull(odd("Headset", Part(1, 1, 0), Part(3, 0, 0))); assertNull(odd("Travel dock", net, Part(9, 0, 0))); assertNull(odd("64 GB", disk))
        assertEquals("a b", Claims.clean(" a\u202E b\n")); assertNull(Claims.clean("\u0000"))
    }

    /** The commands run through the same script on this computer's own shell. */
    @Test fun `the shell keeps its folder and its result`() {
        assumeTrue(File("/bin/sh").exists())
        fun sh(folder: String, line: String): Triple<Int, String, String> { val o = java.io.ByteArrayOutputStream(); val (e, f) = ShellService.sh(folder, line, "/bin/sh") { b, n -> o.write(b, 0, n) }; return Triple(e, f, o.toString()) }
        assertEquals(Triple(0, "/usr", "hi\n"), sh("/", "cd /usr; echo hi"))
        assertEquals(Triple(3, "/usr", "bad\n"), sh("/usr", "echo bad >&2; (exit 3)"))
        assertEquals("a b\n", sh("/", "echo 'a b'; cat").third)
        assertEquals(7, sh("/", "exit 7").first)
    }

    /** The cable, played by the simulator's serial port. */
    private class Port(path: String) : Wire {
        private val f = RandomAccessFile(path, "rw"); private val i = java.io.FileInputStream(f.fd)
        @Volatile private var open = true
        override fun read(into: ByteArray, ms: Int): Int { val end = System.currentTimeMillis() + ms; while (open && i.available() == 0) { if (System.currentTimeMillis() > end) return 0; Thread.sleep(2) }; return if (open) i.read(into) else -1 }
        override fun write(b: ByteArray) = f.write(b)
        override fun speed(baud: Int) {}
        override fun close() { open = false; f.close() }
    }

    /** Needs `make sim` in firmware/. Skipped without it. */
    @Test fun `talks to the simulated board`() {
        val sim = listOfNotNull(System.getenv("BCSIM"), "../../firmware/out/bcsim").map(::File).firstOrNull { it.canExecute() }
        assumeTrue("No simulator", sim != null)
        val p = ProcessBuilder(sim!!.path, "--fast").redirectError(File("/dev/null")).start()
        val events = CopyOnWriteArrayList<JSONObject>(); val heard = CopyOnWriteArrayList<Heard>(); val finds = Finds(); val whole = CopyOnWriteArrayList<ByteArray>(); val log = Serial()
        fun until(ok: () -> Boolean) { val end = System.currentTimeMillis() + 8000; while (!ok()) { assertTrue("Never came: ${events.takeLast(3)}", System.currentTimeMillis() < end); Thread.sleep(10) } }
        try {
            val t = Talk(Port(p.inputStream.bufferedReader().readLine()), { events += it; synchronized(finds) { finds.event(it) } }, { heard += it }, {}, { s -> synchronized(finds) { finds.samples(s) }?.let { whole += it } }, log)
            val hello = t.hello()!!
            assertTrue(hello.getBoolean("simulated")); assertTrue(hello.getJSONArray("ops").length() >= 16)
            assertEquals("lab_closed", t.ask("wifi.survey")!!.getString("err"))
            assertTrue(t.ask("lab.open", mapOf("seconds" to 600))!!.getBoolean("ok"))
            assertTrue(t.faster())
            assertTrue(t.ask("wifi.capture", mapOf("bssid" to "02:00:00:aa:00:01", "channel" to 6))!!.getBoolean("ok"))
            until { heard.size > 100 && t.ask("ping") != null }
            assertTrue(heard.all { it.wifi && it.channel == 6 && it.data.size <= it.whole }); assertEquals(setOf('n', 'd', 'a'), heard.map { it.kind }.toSet())
            assertTrue(t.ask("job.stop")!!.getBoolean("ok"))
            until { events.any { it.getString("ev") == "job" && it.getString("result") == "stopped" } }
            assertTrue(t.ask("usb.test", mapOf("as" to "storage", "vid" to "0x1234"))!!.getBoolean("ok"))
            until { t.ask("ping"); events.any { it.optString("verdict") == "allowed" && it.getString("vid") == "0x1234" } }
            assertTrue(t.ask("job.stop")!!.getBoolean("ok"))

            @Suppress("UNCHECKED_CAST") fun l(k: String) = synchronized(finds) { finds.state()[k] } as List<Map<String, Any?>>
            /** Runs one job to its end, or until [ok], in the way the screens ask for it. */
            fun run(op: String, args: Map<String, Any?> = emptyMap(), ok: (() -> Boolean)? = null): String {
                until { t.ask("status"); events.lastOrNull { it.getString("ev") == "status" }?.isNull("job") == true }
                synchronized(finds) { finds.clear() }; heard.clear(); events.clear()
                val r = t.ask(op, args)!!; assertTrue("$op: $r", r.getBoolean("ok"))
                if (ok != null) { until { t.ask("ping"); ok() }; t.ask("job.stop") }
                until { t.ask("ping"); events.any { it.getString("ev") == "job" } }
                return events.first { it.getString("ev") == "job" }.getString("result")
            }
            run("wifi.devices", mapOf("channels" to listOf(6), "dwell_ms" to 300)) { l("devices").size == 4 && l("found").isNotEmpty() && l("devices").any { "Old office" in it["asks"] as List<*> } }
            run("wifi.monitor", mapOf("channel" to 6, "kinds" to listOf("data"))) { heard.size > 50 }; assertEquals(setOf('d'), heard.map { it.kind }.toSet())
            assertEquals("done", run("wifi.send", mapOf("kind" to "probe", "channel" to 6, "count" to 5, "every_ms" to 50))); assertEquals(5, heard.count { it.sent })
            run("ble.scan", mapOf("active" to true)) { l("ble").count { it["name"] != null } == 2 }
            assertEquals("done", run("ble.read", mapOf("address" to "c1:00:00:00:00:01", "addr_type" to "random"))); assertEquals("4c61622062616e6431", l("gatt").first { it["what"] == "value" }["data"])
            run("ble.advertise", mapOf("name" to "Backchatter", "services" to listOf("180f"))) { true }
            assertEquals("done", run("rfid.read", mapOf("keys" to listOf("112233445566")))); assertEquals(64, l("blocks").size)
            val card = finds.card()!!; assertEquals("dead1001", card.getString("uid"))
            assertEquals("done", run("rfid.write", mapOf("uid" to "dead1001", "blocks" to listOf(mapOf("block" to 1, "data" to "00".repeat(16)), mapOf("block" to 2, "data" to "11".repeat(16)))))); assertEquals("2 blocks written to card dead1001", finds.line("rfid.write", "", 0, emptyMap()))
            // A new card gets the public NFC keys, and the reader then opens it with them.
            val fresh = "f".repeat(12); val open = "d3f7".repeat(3)
            fun b(n: Int, d: String) = mapOf("block" to n, "data" to d)
            assertEquals("not_supported", run("rfid.write", mapOf("uid" to "dead1001", "key" to fresh, "blocks" to listOf(b(7, open + "7f078840" + fresh)))))
            assertEquals("done", run("rfid.write", mapOf("uid" to "dead1001", "key" to fresh, "key_type" to "a", "trailers" to true, "blocks" to listOf(b(4, "0304d1000000fe".padEnd(32, '0')), b(7, open + "7f078840" + fresh))))); assertEquals(2, (finds.state()["wrote"] as List<*>).size)
            assertEquals("done", run("rfid.read")); assertEquals(open, l("blocks").first { it["block"] == 4 }["key"])
            val sdr = hello.getJSONArray("sdr").getJSONObject(0)
            assertEquals("done", run("sdr.spectrum", mapOf("source" to sdr.getInt("id"), "center_hz" to 2_440_000_000, "bins" to 512, "count" to 3))); assertEquals(3, finds.shots)
            assertEquals("done", run("sdr.capture", mapOf("center_hz" to 2_426_000_000, "rate_hz" to 16_000_000, "samples" to 16380, "count" to 2))); assertEquals(listOf(65520, 65520), whole.map { it.size })
            assertEquals(0, t.lost)
            val l = log.after(0); assertTrue(l.none { it["kind"] in setOf("text", "noise") }); assertTrue(l.any { it["kind"] == "out" }); assertTrue(l.any { "samples" in it["text"] as String }); assertFalse("112233445566" in log.text())
            t.close()
        } finally { p.destroyForcibly() }
    }

    @Test fun `updates the radio of the simulated board`() {
        val sim = listOfNotNull(System.getenv("BCSIM"), "../../firmware/out/bcsim").map(::File).firstOrNull { it.canExecute() }
        assumeTrue("No simulator", sim != null)
        val p = ProcessBuilder(sim!!.path, "--radio", "outdated").redirectError(File("/dev/null")).start()
        try {
            var u = Upgrade(Talk.now()); val seen = CopyOnWriteArrayList<String>()
            val t = Talk(Port(p.inputStream.bufferedReader().readLine()), { e ->
                u.heard(e.getString("ev") == "hello", e.getLong("t"), e.optJSONObject("radio")?.optString("state"), Talk.now())
                if (e.getString("ev") == "radio.update") u.told(e.getString("phase"), e.getInt("percent"), Talk.now())
                seen += u.phase
            }, {}, {})
            assertEquals("outdated", t.hello()!!.getJSONObject("radio").getString("state"))
            // As in the app, it is followed from the moment it is asked for.
            u = Upgrade(Talk.now()); seen.clear()
            assertTrue(t.ask("radio.update", ms = 4000)!!.getBoolean("ok"))
            val end = System.currentTimeMillis() + 15_000; while (u.runs && System.currentTimeMillis() < end) { u.next(Talk.now()); Thread.sleep(50) }
            assertEquals(u.why, "done", u.phase); assertTrue("writing" in seen && "restarting" in seen)
            t.close()
        } finally { p.destroyForcibly() }
    }
}
