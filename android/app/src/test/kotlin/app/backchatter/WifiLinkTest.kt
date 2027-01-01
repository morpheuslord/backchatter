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
}
