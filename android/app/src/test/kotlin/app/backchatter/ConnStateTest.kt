package app.backchatter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** The per-connection decrypt disposition a screen shows must tell the five cases apart. */
class ConnStateTest {
    /** A readable connection the interceptor took. */
    @Test fun read() {
        assertEquals(Conns.READING, Conns.state(udp = false, port = 443, wanted = true, refusedCert = false, blockedByRule = false))
    }

    /** The app refused the certificate, so the connection passes through unread. */
    @Test fun refused() {
        assertEquals(Conns.REFUSED, Conns.state(udp = false, port = 443, wanted = false, refusedCert = true, blockedByRule = false))
    }

    /** A target connection that wasn’t read and didn’t refuse: simply passed through. */
    @Test fun through() {
        assertEquals(Conns.THROUGH, Conns.state(udp = false, port = 443, wanted = false, refusedCert = false, blockedByRule = false))
    }

    /** HTTP/3 (QUIC on 443) is blocked so the app falls back to a readable connection — its own reason, not a rule. */
    @Test fun http3() {
        assertEquals(Conns.HTTP3, Conns.state(udp = true, port = 443, wanted = false, refusedCert = false, blockedByRule = false))
        // Other UDP isn’t the fallback block.
        assertEquals(Conns.THROUGH, Conns.state(udp = true, port = 53, wanted = false, refusedCert = false, blockedByRule = false))
    }

    /** A block the owner’s own rule caused stays a block, not a decrypt state. */
    @Test fun blockedByRule() {
        assertNull(Conns.state(udp = false, port = 443, wanted = false, refusedCert = true, blockedByRule = true))
        assertNull(Conns.state(udp = true, port = 443, wanted = false, refusedCert = false, blockedByRule = true))
    }
}
