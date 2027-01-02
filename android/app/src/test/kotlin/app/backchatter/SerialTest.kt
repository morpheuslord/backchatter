package app.backchatter

import org.junit.Assert.*
import org.junit.Test

class SerialTest {
    private var now = 1_000L
    private val log = Serial { now }
    private val reader = FrameReader(log::stray)
    private fun feed(b: ByteArray, step: Int = 7) = b.toList().chunked(step).forEach { reader.push(it.toByteArray(), it.size, log::got) }
    private fun lines() = log.after(0).map { "${it["kind"]}: ${it["text"]}" }

    @Test fun `start-up text, then the firmware`() {
        feed("ESP-ROM:esp32p4\r\nboot:0x1f\r\nlast".toByteArray() + 0 + Frames.encode(Frames.EVENT, 0, "{\"ev\":\"hello\"}".toByteArray()) + Frames.encode(Frames.LOG, 1, "\u001B[0;31mE (12) radio: no\u001B[0m\n".toByteArray()))
        assertEquals(listOf("text: ESP-ROM:esp32p4", "text: boot:0x1f", "text: last", "in: {\"ev\":\"hello\"}", "log: E (12) radio: no"), lines())
        assertEquals(1, reader.bad)
    }

    @Test fun `another firmware that never sends a zero is still readable`() {
        feed(ByteArray(30) { (0x80 + it).toByte() } + "\nI (1) main: hi\n> ".toByteArray()); reader.idle()
        feed(ByteArray(9000) { 0x81.toByte() }, 4096); feed("\nI (2) main: still here\n".toByteArray())
        now += 2000; log.tick()
        assertTrue(lines().toString(), lines().containsAll(listOf("text: I (1) main: hi", "text: I (2) main: still here"))); assertTrue(lines().first().startsWith("noise: 31 bytes"))
    }

    @Test fun `bytes that look like text inside a message aren't told twice`() {
        // Every length, so that the packing bytes take every value, a line end included.
        for (n in 0..600) feed(Frames.encode(Frames.EVENT, n, ("{\"ev\":\"x\",\"s\":\"" + "a\n".repeat(n / 2) + "\"}").toByteArray()))
        assertEquals(601, log.after(0).size); assertTrue(log.after(0).all { it["kind"] == "in" }); assertEquals(0, reader.bad)
        val f = log.after(600).single(); assertArrayEquals(Frames.raw(Frames.EVENT, 600, (f["text"] as String).toByteArray()), f["raw"] as ByteArray)
    }

    @Test fun `heartbeats are marked, packets are counted, and it has an end`() {
        log.sent(1, "ping", "{}", ByteArray(0)); log.got(Frame(Frames.REPLY, 0, "{\"id\":1,\"ok\":true}".toByteArray())); log.got(Frame(Frames.REPLY, 0, "{\"id\":2,\"ok\":true}".toByteArray())); log.got(Frame(Frames.EVENT, 0, "{\"ev\":\"status\"}".toByteArray()))
        assertEquals(listOf(true, true, false, true), log.after(0).map { it["quiet"] })
        repeat(500) { log.got(Frame(Frames.PACKET, it, ByteArray(20))) }; log.tick(); assertEquals(4, log.after(0).size); now += 1000; log.tick(); assertEquals("500 radio frames, 10000 bytes", log.after(4).single()["text"])
        repeat(3000) { log.add("text", "x") }; assertEquals(Serial.MOST, log.after(0).size); assertEquals(1, log.after(3004).size)
    }

    @Test fun `what leaves the page has no keys and no card contents`() {
        val k = "a1".repeat(6); val d = "b2".repeat(16)
        log.sent(1, "rfid.write", "{\"id\":1,\"op\":\"rfid.write\",\"uid\":\"dead1001\",\"key\":\"$k\",\"blocks\":[{\"block\":1,\"data\":\"$d\"}]}", ByteArray(0))
        log.sent(2, "rfid.read", "{\"op\":\"rfid.read\",\"keys\":[\"$k\"]}", ByteArray(0))
        log.got(Frame(Frames.EVENT, 0, "{\"ev\":\"rfid.block\",\"block\":4,\"data\":\"$d\",\"key\":\"$k\"}".toByteArray())); log.got(Frame(Frames.EVENT, 0, "{\"ev\":\"rfid.tag\",\"uid\":\"dead1001\",\"blocks\":64}".toByteArray()))
        log.stray("ock\",\"block\":4,\"data\":\"$d\",\"key\":\"$k", 90, ByteArray(0)); log.stray("\"blocks\":[{\"block\":1,\"data\":\"$d\"}", 90, ByteArray(0))
        val t = log.text(); assertFalse(t, k in t || d in t); assertTrue(t, "dead1001" in t && "\"blocks\":64" in t && "rfid.block" in t)
        assertTrue(log.after(0).any { k in it["text"] as String })
    }

    @Test fun `a chip that can't run its firmware is told from one that starts once`() {
        val s = "ESP-ROM:esp32p4-eco7-20250101"
        assertEquals("rev3", Serial.loops(listOf(s, "rst:0x7", s, "rst:0x7"))); assertEquals("rev1", Serial.loops(List(3) { "ESP-ROM:esp32p4-eco2-20240710" }))
        assertNull(Serial.loops(listOf(s, "main: hi"))); assertNull(Serial.loops(emptyList()))
    }

    // ---- the radio update ----
    private fun written() = Upgrade(0).apply { heard(false, 50_000, "updating", 0); told("writing", 40, 1000); told("restarting", 100, 2000) }

    @Test fun `the update ends well`() {
        val u = written(); assertEquals(100, u.percent); assertNull(u.next(2100)); assertEquals(Upgrade.Do.SLOW, u.next(4000)); assertNull(u.next(4100))
        u.heard(true, 800, "starting", 5000); assertNull(u.next(9000)); assertTrue(u.runs); u.heard(false, 2000, "ready", 9500); assertEquals("done", u.phase)
    }
    @Test fun `a lost hello is noticed by the board's clock`() { val u = written(); u.heard(false, 1500, "starting", 6000); assertEquals("waiting", u.phase); u.heard(false, 9000, "ready", 7000); assertEquals("done", u.phase) }
    @Test fun `an old or silent radio ends it too`() { for (r in listOf("outdated", "offline")) { val u = written(); u.heard(true, 800, "starting", 5000); u.heard(false, 1800, r, 6000); assertEquals("failed", u.phase); assertNotNull(u.why) } }
    @Test fun `a board that stays away is restarted once, and then given up`() {
        val u = written(); u.next(4000); assertEquals(Upgrade.Do.RESTART, u.next(10_500)); assertNull(u.next(11_000)); assertTrue(u.runs); u.next(33_000); assertEquals("failed", u.phase)
    }
    @Test fun `no step waits for ever`() {
        val a = Upgrade(0); a.next(91_000); assertEquals("failed", a.phase)
        val b = written(); b.heard(true, 800, "starting", 5000); b.next(96_000); assertEquals("failed", b.phase)
        val c = Upgrade(0); c.heard(false, 50_000, "updating", 0); c.heard(true, 700, "starting", 3000); assertEquals("failed", c.phase)
        val e = written(); e.heard(true, 800, "starting", 5000); e.told("failed", 0, 30_000); assertEquals("failed", e.phase)
        val d = Upgrade(0); d.told("failed", 0, 10); d.heard(true, 1, "ready", 20); assertEquals("failed", d.phase)
    }
}
