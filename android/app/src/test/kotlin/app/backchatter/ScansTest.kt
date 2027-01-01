package app.backchatter

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** The live scan lines: their shape per tool, newest-only replacement, ending, switches and rounding. */
class ScansTest {
    @Before fun reset() = Scans.clear()

    private val all = { _: String -> true }
    private fun lines(on: (String) -> Boolean = all, round: Boolean = false) = Scans.lines(on, round, at = 1000).map { JSONObject(it) }
    private fun one(on: (String) -> Boolean = all, round: Boolean = false) = lines(on, round).single()

    private fun sat() = Scans.saw("sat", mapOf(
        "sats" to listOf(
            mapOf("sys" to "GPS", "id" to 7, "az" to 10.5, "el" to 40.0, "db" to 33.1, "used" to true),
            mapOf("sys" to "NavIC", "id" to 2, "az" to 1.0, "el" to 2.0, "db" to 30.0, "used" to false),
            mapOf("sys" to "GPS", "id" to 9, "az" to 5.0, "el" to 6.0, "db" to 0.0, "used" to false),
        ), "lat" to 51.48167, "lon" to -0.01456, "accuracy" to 4.2))

    @Test fun `satellite line matches the sat_seen items`() {
        sat()
        val o = one()
        assertEquals("scan", o.getString("kind")); assertEquals("sat", o.getString("tool")); assertEquals(1000, o.getLong("at"))
        val sats = o.getJSONObject("body").getJSONArray("sats")
        assertEquals("only GPS and no zero-signal or other systems", 1, sats.length())
        sats.getJSONObject(0).let { assertEquals("GPS", it.getString("system")); assertEquals(7, it.getInt("svid")); assertEquals(33.1, it.getDouble("cn0"), 0.0); assertEquals(40.0, it.getDouble("el"), 0.0); assertTrue(it.getBoolean("used")) }
        o.getJSONObject("place").let { assertEquals(51.48167, it.getDouble("lat"), 0.0); assertFalse(it.has("rounded_m")) }
    }

    @Test fun `tower line matches tower_seen, gone towers left out`() {
        Scans.saw("cell", mapOf("towers" to listOf(
            mapOf("gen" to "4G", "mcc" to "234", "mnc" to "15", "area" to 7, "cell" to 99L, "operator" to "Op", "level" to -90, "gone" to false),
            mapOf("gen" to "2G", "mcc" to "234", "mnc" to "15", "area" to 8, "cell" to 5L, "operator" to "Op", "level" to -100, "gone" to true),
        ), "lat" to 51.47, "lon" to -0.02))
        val cells = one().getJSONObject("body").getJSONArray("cells")
        assertEquals(1, cells.length())
        cells.getJSONObject(0).let { assertEquals("LTE", it.getString("radio")); assertEquals("234", it.getString("mcc")); assertEquals(7, it.getInt("tac")); assertEquals(99, it.getInt("cid")); assertEquals(-90, it.getInt("dbm")); assertEquals("Op", it.getString("operator")) }
    }

    @Test fun `wifi line matches wifi_seen`() {
        Scans.saw("wifi", mapOf("nets" to listOf(
            mapOf("ssid" to "Cafe", "bssid" to "aa:bb:cc:dd:ee:ff", "channel" to 6, "level" to -60, "security" to "WPA2", "gone" to false),
            mapOf("ssid" to "Old", "bssid" to "11:22:33:44:55:66", "channel" to 1, "level" to -80, "security" to "Open", "gone" to true),
        )))
        val o = one()
        assertFalse("wifi carries no place", o.has("place"))
        val nets = o.getJSONObject("body").getJSONArray("networks")
        assertEquals(1, nets.length())
        nets.getJSONObject(0).let { assertEquals("Cafe", it.getString("ssid")); assertEquals("aa:bb:cc:dd:ee:ff", it.getString("bssid")); assertEquals(6, it.getInt("channel")); assertEquals(-60, it.getInt("dbm")); assertEquals("WPA2", it.getString("security")) }
    }

    @Test fun `a running tool with no list gives a title and detail`() {
        Scans.saw("home", mapOf("now" to "Looking at your network"))
        one().getJSONObject("body").let { assertEquals("home", it.getString("title")); assertEquals("Looking at your network", it.getString("detail")) }
    }

    @Test fun `bluetooth is never a scan line`() {
        Scans.saw("ble", mapOf("devices" to listOf(mapOf("key" to "11:22:33"))))
        assertNull(Scans.group("ble"))
        assertFalse(Scans.active())
        assertTrue(lines().isEmpty())
    }

    @Test fun `newest replaces the waiting line, not piling up`() {
        Scans.saw("sat", mapOf("sats" to listOf(mapOf("sys" to "GPS", "id" to 1, "db" to 20.0, "az" to 0.0, "el" to 0.0, "used" to false))))
        Scans.saw("sat", mapOf("sats" to listOf(
            mapOf("sys" to "GPS", "id" to 2, "db" to 25.0, "az" to 0.0, "el" to 0.0, "used" to true),
            mapOf("sys" to "GPS", "id" to 3, "db" to 26.0, "az" to 0.0, "el" to 0.0, "used" to true),
        )))
        val o = lines()
        assertEquals("one line, not two", 1, o.size)
        val sats = o[0].getJSONObject("body").getJSONArray("sats")
        assertEquals(2, sats.length()); assertEquals(2, sats.getJSONObject(0).getInt("svid"))
    }

    @Test fun `a stopped scan sends one ended line, then is gone`() {
        sat(); Scans.ended("sat")
        assertTrue(Scans.active())
        assertTrue(one().getBoolean("ended"))
        assertFalse(Scans.active()); assertTrue(lines().isEmpty())
    }

    @Test fun `switches choose which tools go, and rounding rounds the place`() {
        sat()
        Scans.saw("cell", mapOf("towers" to listOf(mapOf("gen" to "4G", "cell" to 1L, "level" to -90, "gone" to false)), "lat" to 51.4, "lon" to -0.1))
        assertEquals(listOf("sat"), lines(on = { it == "sat" }).map { it.getString("tool") })
        Scans.clear(); sat()
        one(round = true).getJSONObject("place").let { assertEquals(51.48, it.getDouble("lat"), 0.0); assertEquals(1000, it.getInt("rounded_m")) }
    }
}
