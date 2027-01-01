package app.backchatter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Test

/** Fix 1: the id of a BLE reading. No rev leaves the record (the code omits it); the id alone tells readings apart. */
class RadioBleTest {
    @Test fun `each reading is its own salted id`() {
        val salt = "salt-a"
        val a = Radio.bleId(1_700_000_000_000, salt, "AA:BB:CC:DD:EE:FF", "fp1")
        assertEquals("stable for one reading, so sending it twice is harmless", a, Radio.bleId(1_700_000_000_000, salt, "AA:BB:CC:DD:EE:FF", "fp1"))
        java.util.UUID.fromString(a) // a real UUID the server accepts
        // The server groups readings by address; each reading is its own record, so later sightings don't collide.
        assertNotEquals("a later sighting of the same device differs", a, Radio.bleId(1_700_000_001_000, salt, "AA:BB:CC:DD:EE:FF", "fp1"))
        assertNotEquals("a changed advertisement differs", a, Radio.bleId(1_700_000_000_000, salt, "AA:BB:CC:DD:EE:FF", "fp2"))
        // Two phones hearing one device never collide, because the pairing salt is folded in.
        assertNotEquals("another phone's salt differs", a, Radio.bleId(1_700_000_000_000, "salt-b", "AA:BB:CC:DD:EE:FF", "fp1"))
    }
}
