package app.backchatter

import app.backchatter.engine.Forwarder
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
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
        "run-1", base, Packets(noDb), ownUid, null, salt,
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

    @Test fun `direction is read back from a stored packet's own bytes`() {
        // Recent reads direction from the tunnel's own phone address, not the one this test uses above.
        val tunnel = InetAddress.getByName("10.215.0.2")
        val out = v4tcp().also { tunnel.address.copyInto(it, 12); serverIp.address.copyInto(it, 16) }
        val incoming = v4tcp().also { serverIp.address.copyInto(it, 12); tunnel.address.copyInto(it, 16) }
        assertTrue("source is the phone end", Recent.sent(out))
        assertFalse("source is the server", Recent.sent(incoming))
    }
}
