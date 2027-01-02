package app.backchatter

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

/** Every message here is one from firmware/PROTOCOL.md, or a broken one. */
class FindsTest {
    private val f = Finds()
    private fun say(s: String) = f.event(JSONObject(s))
    @Suppress("UNCHECKED_CAST") private fun l(k: String) = f.state()[k] as List<Map<String, Any?>>

    @Test fun `a device keeps what an earlier message said`() {
        assertEquals("wifi.device da:00:00:22:00:07", say("""{"ev":"wifi.device","address":"da:00:00:22:00:07","bssid":null,"channel":6,"rssi":-63,"random":true,"asks_for":"Old office","frames":2}"""))
        assertNull(say("""{"ev":"wifi.device","address":"da:00:00:22:00:07","bssid":"02:00:00:aa:00:01","channel":6,"rssi":null,"random":true,"asks_for":null,"frames":3}"""))
        say("""{"ev":"wifi.device","address":"da:00:00:22:00:07","bssid":null,"channel":6,"rssi":null,"random":true,"asks_for":"Old office","frames":4}""")
        val d = l("devices").single()
        assertEquals(listOf("02:00:00:aa:00:01", -63, listOf("Old office"), 4L), listOf(d["net"], d["level"], d["asks"], d["frames"]))
    }

    @Test fun `both Bluetooth messages become one device`() {
        say("""{"ev":"ble.device","address":"c1:00:00:00:00:01","addr_type":"random","rssi":-52,"connectable":true,"response":false,"name":null,"company":"0xffff","services":["180f"],"tx_power":4,"data":"0201060302180f","frames":1}""")
        say("""{"ev":"ble.device","address":"c1:00:00:00:00:01","addr_type":"random","rssi":-50,"connectable":false,"response":true,"name":"Lab band1","company":null,"services":[],"tx_power":null,"data":"0a094c61622062616e6431","frames":2}""")
        val d = l("ble").single()
        assertEquals(listOf("Lab band1", "0xffff", listOf("180f"), 4, true, -50, "0201060302180f", "0a094c61622062616e6431"), listOf(d["name"], d["company"], d["services"], d["tx"], d["reads"], d["level"], d["data"], d["answer"]))
    }

    @Test fun `a shop beacon is named from its own bytes`() {
        say("""{"ev":"ble.device","address":"c1:00:00:00:00:02","rssi":-52,"data":"1aff4c000215${"ab".repeat(16)}00010002c5"}""")
        val d = l("ble").single(); val x = d["fields"] as Map<*, *>
        assertEquals(listOf("Apple", "iBeacon", 1, 2), listOf(d["maker"], x["beacon"], x["major"], x["minor"]))
    }

    @Test fun `broken messages and endless lists`() {
        for (s in listOf("""{"ev":"ble.device","address":"<b>"}""", """{"ev":"rfid.tag","uid":"zz","here":true}""", """{"ev":"rfid.tag","uid":"dead1001","here":false}""", """{"ev":"rfid.block","block":999}""", """{"ev":"nothing"}""")) assertNull(s, say(s))
        assertEquals(0, l("ble").size + l("tags").size + l("blocks").size)
        for (i in 0 until 2000) { say("""{"ev":"wifi.device","address":"02:00:00:00:%02x:%02x"}""".format(i shr 8, i and 255)); say("""{"ev":"ble.gatt","what":"value","handle":$i}""") }
        assertEquals(300, l("devices").size); assertEquals(600, l("gatt").size)
        // A broadcast that lies about its own length.
        say("""{"ev":"ble.device","address":"c1:00:00:00:00:03","rssi":1,"data":"ffff4c0002"}"""); assertEquals(1, l("ble").size)
    }

    private fun card(vararg gone: Int, type: String = "a") {
        say("""{"ev":"rfid.tag","here":true,"uid":"dead1001","type":"mifare-mini","blocks":20,"block_bytes":16,"atqa":"0x0004","sak":"0x09"}""")
        for (b in 0 until 20) say("""{"ev":"rfid.block","block":$b,"data":${if (b in gone) null else "\"" + "%02x".format(if (Finds.trailer(b)) 0 else b).repeat(16) + "\""},"key":"${"5a".repeat(6)}","key_type":"$type"}""")
    }

    @Test fun `another card than the wanted one is named but isn't a find`() {
        say("""{"ev":"rfid.tag","here":true,"uid":"0a0b0c0d","type":"mifare-1k","blocks":64,"block_bytes":16,"other":true}""")
        assertEquals("0a0b0c0d", f.state()["stranger"]); assertEquals(0, l("tags").size); assertNull(f.card())
        card(); assertNull(f.state()["stranger"]); assertEquals("dead1001", l("tags").single()["uid"])
    }

    @Test fun `a card becomes an image only when all of it is known`() {
        assertNull(f.card())
        card()
        val b = Finds.image(f.card()!!)!!
        assertEquals(320, b.size); assertEquals(4, b[64].toInt())
        // The card keeps key A to itself, so the image has it from the key that opened the sector.
        assertEquals("5a".repeat(6) + "00".repeat(10), Advert.hex(b, 48, 64))
        f.clear(); card(7); assertNull(Finds.image(f.card()!!)); assertTrue(f.line("rfid.read", "", 0, emptyMap()).startsWith("19 of 20"))
        f.clear(); card(type = "b"); assertNull(Finds.image(f.card()!!))
    }

    private fun frame(raw: Boolean, shot: Int, total: Int, first: Int, v: ByteArray): ByteArray {
        val b = java.nio.ByteBuffer.allocate(40 + v.size).order(java.nio.ByteOrder.LITTLE_ENDIAN)
        b.put(1).put(if (raw) 2 else 1).putShort(1).putInt(shot).putLong(7).putLong(2_440_000_000).putInt(80_000_000).putInt(total).putInt(first).putInt(v.size / if (raw) 4 else 1).put(v)
        return b.array()
    }

    @Test fun `samples are checked and joined`() {
        val good = frame(false, 1, 64, 0, ByteArray(64) { 9 })
        for (n in 0 until good.size) assertNull(Samples.of(good.copyOf(n)))
        assertNull(Samples.of(good.clone().also { it[1] = 3 })); assertNull(Samples.of(frame(false, 1, 64, 1, ByteArray(64)))); assertNull(Samples.of(frame(true, 1, 1 shl 20, 0, ByteArray(4))))
        assertNull(f.samples(Samples.of(good)!!))
        @Suppress("UNCHECKED_CAST") val s = f.state()["spectrum"] as Map<String, Any?>
        assertEquals(listOf(2_440_000_000, 80_000_000L, true), listOf(s["center"], s["rate"], s["loud"])); assertEquals(64, (s["values"] as ByteArray).size)

        val part = { shot: Int, first: Int -> f.samples(Samples.of(frame(true, shot, 30, first, ByteArray(40) { first.toByte() }))!!) }
        assertNull(part(1, 0)); assertNull(part(1, 10)); assertEquals(120, part(1, 20)!!.size)
        // A snapshot with a hole in it isn't kept, and the next one is.
        assertNull(part(2, 0)); assertNull(part(2, 20)); assertNull(part(3, 10)); assertNull(part(4, 0)); assertNull(part(4, 10)); assertNotNull(part(4, 20))
        assertEquals(3, f.shots)
    }

    @Test fun `the wave shows when something was on the air`() {
        val w = Finds.wave(ByteArray(4000) { i -> if (i >= 2000 && i % 4 == 1) 1 else 0 })
        assertEquals(240, w.size); assertEquals(0, w.first()); assertEquals(1000, w.last())
        assertEquals(emptyList<Int>(), Finds.wave(ByteArray(0)))
    }
}
