package app.backchatter

import app.backchatter.engine.Forwarder
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Test
import java.net.InetAddress
import java.net.InetSocketAddress

/** The capturer's two decisions: leaving out Backchatter's own talk, and reading a packet into the right Grab fields. */
class GrabberTest {
    private val noDb = object : Db {
        override fun all(sql: String, vararg args: Any?) = emptyList<Map<String, Any?>>()
        override fun run(sql: String, vararg args: Any?) {}
        override fun transact(work: () -> Unit) = work()
    }
    private val phone = InetAddress.getByName("10.0.0.5")
    private val serverIp = InetAddress.getByName("1.2.3.4")
    private val base = 1_700_000_000_000_000L
    private val salt = "salt-x"
    private val start = 1_700_000_000_456L

    private fun grabber(ownUid: Int = 10000, flow: Forwarder.Tapped?) = Grabber(
        "run-1", base, Packets(noDb), ownUid, null, { salt },
        { _, _, _ -> flow }, { uid -> "app.$uid" },
    )

    /** An IPv4 TCP packet: src 10.0.0.5:4000 to 1.2.3.4:443, 40 bytes. */
    private fun v4tcp(): ByteArray {
        val b = ByteArray(40)
        b[0] = 0x45; b[9] = 6
        phone.address.copyInto(b, 12); serverIp.address.copyInto(b, 16)
        b[20] = 0x0f; b[21] = 0xa0.toByte(); b[22] = 0x01; b[23] = 0xbb.toByte()
        return b
    }

    @Test fun `own traffic is left out by uid or by the server address`() {
        assertTrue("same uid as Backchatter", Grabber.mine(10000, 10000, serverIp, emptySet()))
        assertFalse("another app", Grabber.mine(10234, 10000, serverIp, emptySet()))
        assertTrue("going to the paired server", Grabber.mine(10234, 10000, serverIp, setOf(serverIp)))
        assertFalse("going elsewhere", Grabber.mine(10234, 10000, InetAddress.getByName("9.9.9.9"), setOf(serverIp)))
    }

    @Test fun `a captured packet maps to the right Grab fields`() {
        val g = grabber(flow = Forwarder.Tapped(123, 10234, "x.example", start))
        val m = g.read(v4tcp(), 40, sent = true)!!
        assertEquals("flow number is the forwarder's id", 123, m.n)
        // The packet's flow id is the very id the connection is sent under, so the server can match the two.
        assertEquals("flow uuid equals the connection's sent id", Envelope.uuid(start, salt, "flow:${base + 123}"), m.id)
        assertEquals(10234, m.uid)
        assertEquals("x.example", m.host)
        assertEquals("real length", 40, m.len)
        assertTrue("read from the tunnel means it left the phone", m.sent)
        assertEquals("the server end, not the phone", "1.2.3.4", m.to.hostAddress)
    }

    @Test fun `a packet of Backchatter's own connection is not read`() {
        val g = grabber(ownUid = 10234, flow = Forwarder.Tapped(1, 10234, null, start))
        assertNull(g.read(v4tcp(), 40, sent = true))
    }

    @Test fun `a packet with no open flow, or not TCP or UDP, is not read`() {
        assertNull("no flow", grabber(flow = null).read(v4tcp(), 40, true))
        val icmp = v4tcp().also { it[9] = 1 }
        assertNull("not TCP or UDP", grabber(flow = Forwarder.Tapped(1, 10234, null, start)).read(icmp, 40, true))
        assertNull("too short", grabber(flow = Forwarder.Tapped(1, 10234, null, start)).read(ByteArray(8), 8, true))
    }

    @Test fun `a dropped packet never touches the database on the capture thread, and the worker folds the gap into lost`() {
        val captureThread = Thread.currentThread()
        val foldedLost = AtomicInteger(0)
        val recordingDb = object : Db {
            override fun all(sql: String, vararg args: Any?) = emptyList<Map<String, Any?>>()
            override fun run(sql: String, vararg args: Any?) {
                // Every database write must happen off the VPN/capture thread.
                assertNotSame("a database write ran on the capture thread", captureThread, Thread.currentThread())
                if (sql.contains("pseq")) foldedLost.addAndGet((args[1] as Number).toInt())
            }
            override fun transact(work: () -> Unit) = work()
        }
        val g = Grabber("run-1", base, Packets(recordingDb), 10000, null, { salt },
            { _, _, _ -> Forwarder.Tapped(1, 10234, "h", start) }, { "" })
        g.on = true
        // Worker not started yet: offer past the 4096 queue so the extra packets are dropped on this (capture) thread.
        // None of these may write to the database; if one did, assertNotSame above would fail.
        repeat(4096 + 25) { g.packet(v4tcp(), 40, sent = true) }
        assertEquals("the hot path wrote nothing to the database", 0, foldedLost.get())
        // Now the worker drains and folds the 25 drops into pseq.lost, on its own thread.
        g.start()
        val deadline = System.currentTimeMillis() + 5000
        while (foldedLost.get() < 25 && System.currentTimeMillis() < deadline) Thread.sleep(10)
        g.stop()
        assertEquals("the gap reached pseq.lost, never silently lost", 25, foldedLost.get())
    }

    /** Fix 4: the salt is read each time a packet is read, so a phone linked after the VPN came up still matches. */
    @Test fun `the salt is read at capture time, not once at start`() {
        var s = ""
        val g = Grabber("run-1", base, Packets(noDb), 10000, null, { s },
            { _, _, _ -> Forwarder.Tapped(123, 10234, "h", start) }, { "" })
        val before = g.read(v4tcp(), 40, sent = true)!!.id
        s = "paired"
        val after = g.read(v4tcp(), 40, sent = true)!!.id
        assertNotEquals("a link established after VPN start changes the id", before, after)
        assertEquals("and it matches the flow id the connection is sent under", Envelope.uuid(start, "paired", "flow:${base + 123}"), after)
    }

    /** Fix 2: a restart (backwards have from a restored server) hands the capturer over to the fresh run. */
    @Test fun `a restarted run moves the capturer to the fresh run`() {
        val pk = Packets(noDb)
        val g = Grabber("run-1", base, pk, 10000, null, { salt }, { _, _, _ -> null }, { "" })
        assertEquals("run-1", g.run())
        val fresh = pk.restart("run-1")
        assertNotEquals("run-1", fresh)
        assertEquals("new packets now land under the fresh run, not the dead one", fresh, g.run())
    }

    @Test fun `direction is read back from a stored packet's own bytes`() {
        // Recent reads direction from the tunnel's own phone address, not the one this test uses above.
        val tunnel = InetAddress.getByName("10.215.0.2")
        val out = v4tcp().also { tunnel.address.copyInto(it, 12); serverIp.address.copyInto(it, 16) }
        val incoming = v4tcp().also { serverIp.address.copyInto(it, 12); tunnel.address.copyInto(it, 16) }
        assertTrue("source is the phone end", Recent.sent(out))
        assertFalse("source is the server", Recent.sent(incoming))
    }

    /** Turning watching off in a burst used to throw away everything that still waited for the database. */
    @Test fun `packets caught before the stop are all written`() {
        val kept = AtomicInteger(0)
        val slow = object : Db {
            override fun all(sql: String, vararg args: Any?) = emptyList<Map<String, Any?>>()
            override fun run(sql: String, vararg args: Any?) { if (sql.startsWith("INSERT INTO packet(")) { Thread.sleep(1); kept.incrementAndGet() } }
            override fun transact(work: () -> Unit) = work()
        }
        val g = Grabber("run-1", base, Packets(slow), 10000, null, { salt }, { _, _, _ -> Forwarder.Tapped(123, 10234, "x.example", start) }, { "app.$it" })
        g.start(); g.on = true
        repeat(500) { g.packet(v4tcp(), 40, sent = true) }
        g.stop()
        val until = System.currentTimeMillis() + 10_000
        while (kept.get() < 500 && System.currentTimeMillis() < until) Thread.sleep(20)
        assertEquals(500, kept.get())
    }
}
