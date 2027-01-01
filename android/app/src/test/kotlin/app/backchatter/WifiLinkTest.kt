package app.backchatter

import app.backchatter.WifiLink.Snap
import app.backchatter.WifiLink.bump
import org.junit.Assert.*
import org.junit.Test

class WifiLinkTest {
    @Test fun `the first record always goes`() = assertTrue(bump(null, Snap(0, null, 1)))

    @Test fun `a new signal sample bumps the rev`() =
        assertTrue(bump(Snap(0, null, 3), Snap(0, null, 4)))

    @Test fun `leaving the network bumps the rev`() =
        assertTrue(bump(Snap(0, null, 4), Snap(1_700_000_000_000, "lost", 4)))

    @Test fun `a changed reason bumps the rev`() =
        assertTrue(bump(Snap(5, "changed", 4), Snap(5, "lost", 4)))

    @Test fun `nothing changed, nothing sent`() =
        assertFalse(bump(Snap(0, null, 4), Snap(0, null, 4)))

    @Test fun `the link id is a stable uuid the server accepts`() {
        val id = WifiLink.idFor(42)
        assertEquals("same row, same id across rev sends", id, WifiLink.idFor(42))
        assertEquals("a real UUID, not wifi:<row>", id, java.util.UUID.fromString(id).toString())
        assertNotEquals(WifiLink.idFor(7), id)
    }

    @Test fun `no link is reported before tracking starts`() = assertNull(WifiLink.current())
}
