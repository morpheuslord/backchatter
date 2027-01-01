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
        val id = WifiLink.idFor(1_700_000_000_000, 42, "salt-a")
        assertEquals("same at, row and salt, same id across rev sends", id, WifiLink.idFor(1_700_000_000_000, 42, "salt-a"))
        assertEquals("a real UUID, not wifi:<row>", id, java.util.UUID.fromString(id).toString())
        assertNotEquals("another row differs", WifiLink.idFor(1_700_000_000_000, 7, "salt-a"), id)
    }

    /** Fix 6: folding the salt makes the id unique per device, so two phones don't collide on the same row. */
    @Test fun `two salts give the same row different ids`() =
        assertNotEquals(WifiLink.idFor(1_700_000_000_000, 42, "salt-a"), WifiLink.idFor(1_700_000_000_000, 42, "salt-b"))

    /** Fix 5: nothing is attributed to "mobile" until a network callback has answered. */
    @Test fun `no link until tracking and a callback have both happened`() {
        assertNull("before tracking starts", WifiLink.current())
        assertNull("tracking on, no callback yet", WifiLink.link(tracking = true, answered = false, linkId = null))
        assertEquals("a callback answered, no wifi spell: mobile", "mobile", WifiLink.link(true, answered = true, linkId = null))
        assertEquals("a wifi spell gives its uuid", "u", WifiLink.link(true, answered = true, linkId = "u"))
    }
}
