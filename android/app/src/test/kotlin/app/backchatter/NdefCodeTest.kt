package app.backchatter

import app.backchatter.NdefCode.hex
import app.backchatter.NdefCode.unhex
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.random.Random

class NdefCodeTest {
    private fun make(k: String, vararg v: Pair<String, String>) = NdefCode.make(k, mapOf(*v))
    private fun fields(b: ByteArray) = NdefCode.read(b).single()["v"]
    private fun bytes(vararg v: Int) = ByteArray(v.size) { v[it].toByte() }

    @Test fun `a link uses the longest shortcut`() {
        assertEquals("d101085504652e636f6d2f61", make("link", "u" to "https://e.com/a").hex())
        assertEquals(2, make("link", "u" to "https://www.e.com")[4].toInt())
        assertEquals("https://e.com:8080/a", (fields(make("link", "u" to "e.com:8080/a")) as Map<*, *>)["u"])
        assertEquals("sms:123456", (fields(make("link", "u" to "sms:123456")) as Map<*, *>)["u"])
    }

    @Test fun `every kind comes back as it was filled in`() {
        for ((k, v) in listOf(
            "text" to mapOf("t" to "Kaffee für 2 ☕\nhere"), "wifi" to mapOf("s" to "Home, guest", "p" to " sit down "), "wifi" to mapOf("s" to "Open", "p" to ""),
            "card" to mapOf("n" to "Nair; Priya, Dr \\", "p" to "+910000000000", "m" to "p@mail.example"), "tel" to mapOf("p" to "+4912345"),
            "mail" to mapOf("m" to "a@b.example", "s" to "Hello & 50%+"), "app" to mapOf("a" to "org.example.app"),
        )) {
            val b = NdefCode.make(k, v)
            assertEquals(k, NdefCode.sum(b).first); assertEquals(v, fields(b)); assertTrue(NdefCode.whole(b))
            assertArrayEquals(b, NdefCode.pack(NdefCode.parse(b)))
        }
    }

    @Test fun `long records carry a long length`() {
        for (n in listOf(252, 253, 300, 4000)) {
            val b = make("text", "t" to "x".repeat(n))
            assertEquals(n <= 252, b[0].toInt() and 0x10 != 0)
            assertEquals("x".repeat(n), (fields(b) as Map<*, *>)["t"])
            val (on, marks) = NdefCode.laid(b)
            assertEquals(on.size, marks.length)
            val (start, body, len) = NdefCode.find(ByteArray(5) + on)!!
            assertEquals(5, start); assertArrayEquals(b, (ByteArray(5) + on).copyOfRange(body, body + len))
        }
    }

    @Test fun `wifi bytes are the ones Android and the server use`() {
        val b = make("wifi", "s" to "ab", "p" to "12345678")
        val inside = "1026000101" + "104500026162" + "100300020020" + "100f00020008" + "10270008" + "3132333435363738" + "10200006ffffffffffff"
        assertEquals("100e%04x".format(inside.length / 2) + inside, NdefCode.parse(b).single().pay.hex())
        assertEquals("application/vnd.wfa.wsc", NdefCode.parse(b).single().type)
        assertFalse(NdefCode.sum(b).second.contains("1234"))
    }

    @Test fun `hostile lengths are damaged, never a crash`() {
        for (h in listOf("d1", "d101", "d10155", "d1ff0055", "c101ffffffff55", "c1017fffffff5504", "d9010155", "d101055504", "310101540031", "f1010154", "d6000100"))
            runCatching { NdefCode.parse(h.unhex()) }.exceptionOrNull().let { assertTrue("$h gave $it", it == null || it is NdefCode.Damaged) }
        assertThrows(NdefCode.Damaged::class.java) { NdefCode.parse("c101ffffffff55".unhex()) }
        assertEquals("Damaged message", NdefCode.read("d101ff5504".unhex()).single()["say"])
        assertEquals("wait", NdefCode.signs("d101ff5504".unhex()).single().first)
        // A Wi-Fi block whose inner lengths run past the end, and one that holds itself.
        for (p in listOf("100effff1045ffff", "100e0004100e0000", "1045", "10450005ab")) NdefCode.read(NdefCode.pack(listOf(NdefCode.Rec(2, "application/vnd.wfa.wsc", p.unhex()))))
        val r = Random(7); val good = make("wifi", "s" to "net", "p" to "password1")
        repeat(20_000) {
            val b = if (it % 2 == 0) r.nextBytes(r.nextInt(60)) else good.copyOf().also { g -> repeat(3) { g[r.nextInt(g.size)] = r.nextInt().toByte() } }
            NdefCode.read(b); NdefCode.signs(b); NdefCode.sum(b); NdefCode.whole(b); NdefCode.find(b)
            assertEquals(b.size, NdefCode.marks(b).length)
        }
        assertNull(NdefCode.find(bytes(3, 255, 255))); assertNull(NdefCode.find(bytes(3, 9, 1))); assertNull(NdefCode.find(bytes(0, 0, 0xFE, 3, 0)))
    }

    @Test fun `a message in pieces is put together`() =
        assertEquals("Hallo", (fields(("b1" + "01" + "05" + "54" + "02" + "656e" + "4861" + "56" + "00" + "03" + "6c6c6f").unhex()) as Map<*, *>)["t"])

    @Test fun `tricks are named`() {
        fun signs(u: String) = NdefCode.signs(make("link", "u" to u))
        assertTrue(signs("https://example.org/a").isEmpty())
        assertEquals("stop", signs("https://google.com@evil.example/").first().first)
        assertEquals("stop", signs("https://paypa1.com/").first().first)
        assertEquals("wait", signs("upi://pay?pa=x@y").single().first)
        assertEquals("stop", signs("intent://x#Intent;end").single().first)
        assertEquals("stop", signs("https://example.org/\u202Egnp.exe").first().first)
        val dial = NdefCode.pack(listOf(NdefCode.Rec(1, "U", byteArrayOf(5) + "*21*123%23".toByteArray())))
        assertEquals("stop", NdefCode.signs(dial).single().first)
        val poster = NdefCode.pack(listOf(NdefCode.Rec(1, "Sp", NdefCode.pack(listOf(NdefCode.Rec(1, "U", byteArrayOf(4) + "evil.example".toByteArray()), NdefCode.Rec(1, "T", byteArrayOf(2) + "enwww.bank.example.org".toByteArray()))))))
        assertEquals("link", NdefCode.sum(poster).first)
        assertTrue(NdefCode.signs(poster).any { it.second == "It says www.bank.example.org, but opens evil.example" })
    }

    @Test fun `a saved copy written with a changed field carries the change, not the original`() {
        val was = make("link", "u" to "https://e.example/a")
        val now = make("link", "u" to "https://e.example/b")
        assertFalse(was.hex() == now.hex())
        assertEquals("https://e.example/b", (fields(now) as Map<*, *>)["u"])
        assertTrue(NdefCode.whole(now))
        assertArrayEquals(now, NdefCode.pack(NdefCode.parse(now)))
    }

    @Test fun `nothing wrong is written`() {
        for ((k, v) in listOf("link" to mapOf("u" to "https://"), "link" to mapOf("u" to ""), "wifi" to mapOf("s" to "a", "p" to "short"), "wifi" to mapOf("s" to "x".repeat(33)), "mail" to mapOf("m" to "no"), "app" to mapOf("a" to "app"), "text" to mapOf("t" to " "), "text" to mapOf("t" to "x".repeat(9000)), "act" to mapOf()))
            assertThrows(Cant::class.java) { NdefCode.make(k, v) }
    }

    // ---- a phone as a tag ----

    private val select = "00a4040007d276000085010100".unhex()
    private fun Type4.say(s: String) = answer(s.unhex()).hex()

    @Test fun `a reader gets the whole message in pieces`() {
        val m = make("text", "t" to "y".repeat(700)); val t = Type4(m)
        assertEquals("9000", t.answer(select).hex())
        assertEquals("9000", t.say("00a4000c02e103"))
        val cc = t.say("00b000000f"); assertEquals("9000", cc.takeLast(4)); assertEquals(15, cc.length / 2 - 2)
        assertEquals("e104" + "%04x".format(m.size + 2) + "00ff", cc.substring(18, 30))
        assertEquals("9000", t.say("00a4000c02e104"))
        val n = t.say("00b0000002"); assertEquals("%04x9000".format(m.size), n)
        var got = ByteArray(0); assertFalse(t.taken)
        while (got.size < m.size) { val p = 2 + got.size; val r = t.answer(bytes(0, 0xB0, p shr 8, p and 255, minOf(0x3B, m.size - got.size))); assertEquals("9000", r.hex().takeLast(4)); got += r.copyOf(r.size - 2) }
        assertArrayEquals(m, got); assertTrue(t.taken)
    }

    @Test fun `a reader that asks wrongly gets an error`() {
        val t = Type4(make("link", "u" to "https://e.com/a"))
        assertEquals("6a82", t.say("00a4000c02e104")); assertEquals("6986", t.say("00b0000002"))
        assertEquals("6a82", t.say("00a4040007a0000000031010"))
        t.answer(select)
        assertEquals("6986", t.say("00b0000002")); assertEquals("6a82", t.say("00a4000c02e105")); assertEquals("9000", t.say("00a4000c02e104"))
        assertEquals("6b00", t.say("00b0010002")); assertEquals("6b00", t.say("00b0000e02")); assertEquals("6a86", t.say("00b0ffff02"))
        assertEquals("619000", t.say("00b0000dff")); assertEquals("000c", t.say("00b0000000").take(4)); assertEquals("9000", t.say("00b00000000000").takeLast(4))
        assertEquals("6d00", t.say("00d6000002ffff")); assertEquals("6e00", t.say("80b0000002")); assertEquals("6700", t.say("00b0")); assertEquals("6700", t.say("00a4040007d276"))
        t.reset(); assertEquals("6986", t.say("00b0000002"))
        val r = Random(3); repeat(20_000) { t.answer(r.nextBytes(r.nextInt(14)).also { if (it.size > 1) { it[0] = 0; it[1] = (if (r.nextBoolean()) 0xA4 else 0xB0).toByte() } }) }
    }
}
