package app.backchatter

import org.junit.Assert.*
import org.junit.Test

class AdvertTest {
    private fun bytes(h: String) = h.replace(" ", "").chunked(2).map { it.toInt(16).toByte() }.toByteArray()
    private fun mfr(company: Int, h: String) = Advert.read(mapOf(company to bytes(h)), emptyMap(), emptyList())
    private fun svc(uuid: String, h: String) = Advert.read(emptyMap(), mapOf(uuid to bytes(h)), listOf(uuid))

    @Test fun `iBeacon gives uuid major minor power`() {
        val d = mfr(0x004c, "0215 e2c56db5dffb48d2b060d0f5a71096e0 0001 0002 c5")
        assertEquals("Apple", d.maker)
        assertEquals("iBeacon", d.fields["beacon"])
        assertEquals("e2c56db5dffb48d2b060d0f5a71096e0", d.fields["uuid"])
        assertEquals(1, d.fields["major"]); assertEquals(2, d.fields["minor"]); assertEquals(-59, d.fields["power"])
        assertTrue(d.unknown.isEmpty()); assertFalse(d.tag)
    }

    @Test fun `Find My is away, reads battery and keeps the rotating key`() {
        // type 12, len 19 (25 bytes): status 40 (battery code 1), 22 key bytes, key-bit byte (17), hint (00).
        val d = mfr(0x004c, "121940 0102030405060708090a0b0c0d0e0f10111213141516 17 00")
        assertEquals("Apple", d.maker); assertTrue(d.tag)
        assertEquals("Find My", d.fields["apple"]); assertEquals(true, d.fields["away"])
        assertEquals("medium", d.fields["battery"]); assertEquals(1, d.fields["battery_code"])
        assertEquals("0102030405060708090a0b0c0d0e0f10111213141516", d.fields["key"])
        assertEquals(true, d.fields["key_rotating"])
        assertEquals(0x17, d.fields["key_bits"]); assertEquals(0, d.fields["hint"])
    }

    @Test fun `Apple nearby info is labelled encrypted, not guessed`() {
        val d = mfr(0x004c, "100505aabbccdd")
        assertEquals(true, d.fields["apple_nearby"])
        assertTrue(d.unknown.any { it.contains("encrypted") })
        assertFalse(d.tag)
    }

    @Test fun `Eddystone URL expands scheme and suffix`() {
        val d = svc("feaa", "10 eb 00 676f6f676c65 07")
        assertEquals("Google", d.maker)
        assertEquals("URL", d.fields["eddystone"])
        assertEquals(-21, d.fields["tx0m"])
        assertEquals("http://www.google.com", d.fields["url"])
    }

    @Test fun `Eddystone TLM reads battery temperature and uptime`() {
        val d = svc("feaa", "20 00 0ed8 1900 0000000a 00000064")
        assertEquals("TLM", d.fields["eddystone"])
        assertEquals(3800, d.fields["battery_mv"])
        assertEquals(25.0, d.fields["temp_c"] as Double, 0.01)
        assertEquals(10L, d.fields["adv_count"])
        assertEquals(10.0, d.fields["uptime_s"] as Double, 0.01)
    }

    @Test fun `Eddystone UID reads namespace and instance`() {
        val d = svc("feaa", "00 eb 00112233445566778899 aabbccddeeff")
        assertEquals("UID", d.fields["eddystone"])
        assertEquals("00112233445566778899", d.fields["namespace"])
        assertEquals("aabbccddeeff", d.fields["instance"])
    }

    @Test fun `Eddystone EID id is marked rotating`() {
        val d = svc("feaa", "30 eb 1122334455667788")
        assertEquals("EID", d.fields["eddystone"])
        assertEquals("1122334455667788", d.fields["eid"])
        assertEquals(true, d.fields["eid_rotating"])
    }

    @Test fun `Tile is a tag with a rotating id we do not invent`() {
        val d = svc("feed", "0212345678")
        assertEquals("Tile", d.maker); assertTrue(d.tag)
        assertEquals(true, d.fields["tile"])
        assertTrue(d.unknown.any { it.contains("rotating") })
    }

    @Test fun `Samsung SmartTag is a tag, payload left as rotating id`() {
        val d = svc("fd5a", "04 deadbeef")
        assertEquals("Samsung", d.maker); assertTrue(d.tag)
        assertEquals(true, d.fields["samsung_smarttag"])
        assertEquals("04", d.fields["region"])
        assertTrue(d.unknown.any { it.contains("rotating") })
    }

    @Test fun `an unknown company block is listed, never dropped`() {
        val d = Advert.read(mapOf(0x0590 to bytes("aabbcc")), emptyMap(), emptyList())
        assertNull(d.maker)
        assertTrue(d.unknown.any { it.contains("0590") && it.contains("3 bytes") })
    }

    @Test fun `garbage never throws and short frames are flagged`() {
        assertTrue(mfr(0x004c, "0205 aabbccdd").unknown.any { it.contains("too short") })
        assertTrue(svc("feaa", "20 00").unknown.any { it.contains("short") })
        Advert.read(mapOf(0x004c to ByteArray(0)), mapOf("feaa" to ByteArray(0)), emptyList())
    }
}
