package app.backchatter

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The defaults and the gate behind whole-packet streaming, without a live service or server. */
class LinkGateTest {
    @Test fun `the stop switch starts on`() = assertTrue(Link.optionDefault("stream"))

    @Test fun `the mobile gate defaults to sending on mobile too`() =
        assertFalse("wifi off by default means send on Wi-Fi and mobile", Link.optionDefault("wifi"))

    @Test fun `masking stays on by default`() = assertTrue(Link.optionDefault("mask"))

    @Test fun `charging, rounding and the live copy stay off by default`() {
        assertFalse(Link.optionDefault("charging")); assertFalse(Link.optionDefault("round")); assertFalse(Link.optionDefault("live"))
    }

    @Test fun `by default, paired and confirmed, whole packets stream`() =
        assertTrue(Link.mayStream(stopSwitch = true, confirmed = true))

    @Test fun `the stop switch off stops streaming`() =
        assertFalse(Link.mayStream(stopSwitch = false, confirmed = true))

    @Test fun `no first-time go-ahead, no streaming`() =
        assertFalse(Link.mayStream(stopSwitch = true, confirmed = false))
}
