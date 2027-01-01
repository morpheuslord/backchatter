package app.backchatter

import app.backchatter.NdefCode.unhex
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.ZoneOffset
import kotlin.random.Random

class CardsTest {
    @Test fun `numbers from a 125 kHz reader`() {
        // 0x00BC614E: facility 188, card 24910.
        val d = Cards.typed("0012345678")!!
        assertEquals("125 kHz card (EM4100)", d["kind"]); assertEquals("00:bc:61:4e", d["uid"]); assertEquals("188", d["facility"]); assertEquals("24910", d["card"]); assertEquals("0012345678", d["ten"])
        for (s in listOf("188,24910", "18824910")) Cards.typed(s)!!.let { assertEquals("bc:61:4e", it["uid"]); assertEquals("188", it["facility"]); assertEquals("24910", it["card"]) }
        Cards.typed("0A00BC614E")!!.let { assertEquals("0a:00:bc:61:4e", it["uid"]); assertEquals("10", it["maker"]); assertEquals("0012345678", it["ten"]) }
        // Ten digits that don't fit four bytes are five bytes in pairs.
        assertEquals("99:12:34:56:78", Cards.typed("9912345678")!!["uid"])
        assertEquals("04:a2:7f:19:aa:bb:cc", Cards.typed("04A27F19AABBCC\n")!!["uid"]); assertEquals("ISO 15693 tag", Cards.typed("E004010012345678")!!["kind"]); assertEquals("UHF tag (EPC)", Cards.typed("E28011700000020F1234ABCD")!!["kind"])
        assertEquals("300,70000", Cards.typed("300,70000")!!["uid"])
        for (s in listOf("", "12", "x".repeat(65), "\u0001\u0002\u0003\u0004")) assertNull(Cards.typed(s))
    }

    @Test fun `what a card says when it wakes up`() {
        assertEquals(listOf("Says it is" to "MIFARE DESFire"), Cards.history("80".unhex()))
        assertEquals(listOf("Says it is" to "MIFARE Plus"), Cards.history("c1052f2f0135c7".unhex()))
        assertEquals(listOf("Services" to "b8", "Abilities" to "0073c8"), Cards.history("8031b8730073c8".unhex()))
        assertEquals(listOf("Services" to "b8"), Cards.history("0031b8009000".unhex()))
        assertEquals(listOf("Calls itself" to "JCOP41V221"), Cards.history("JCOP41V221".toByteArray()))
        assertEquals(emptyList<Any>(), Cards.history("8077".unhex())); assertEquals(emptyList<Any>(), Cards.history(ByteArray(0)))
    }

    @Test fun `the version and applications of a DESFire card`() {
        val v = Cards.desfire("04010101001a05".unhex(), "04112233445566aabbccddee1219".unhex())!!
        assertEquals("MIFARE DESFire EV1", v["chip"]); assertEquals(8192, v["room"]); assertEquals("Week 12 of 2019", v["made"]); assertFalse("112233" in "$v")
        assertEquals("MIFARE DESFire EV3", Cards.desfire("04010133001a05".unhex(), null)!!["chip"]); assertNull(Cards.desfire("0401".unhex(), null)); assertNull(Cards.desfire("07010101001a05".unhex(), null))
        assertEquals(listOf("f48120", "000001"), Cards.desfireApps("2081f4010000000000".unhex()))
    }

    @Test fun `a card's own list of applications`() {
        assertEquals(listOf("a0000006472f0001" to "FIDO", "a00000030800001000" to null), Cards.dir("61104f08a0000006472f0001500446494" .plus("44f610b4f09a00000030800001000").unhex()))
        assertEquals(emptyList<Any>(), Cards.dir("617f4f08a0".unhex()))
    }

    @Test fun `ISO 15693 and printed tags`() {
        val v = Cards.vicinity("000f78563412000104e000001b0301".unhex())!!
        assertEquals(28, v.blocks); assertEquals(4, v.size); assertEquals(1, v.ref)
        Cards.vicinity("000078563412000104e0".unhex())!!.let { assertEquals(0, it.blocks); assertNull(it.ref) }
        assertNull(Cards.vicinity("010f".unhex()))
        assertEquals("NXP ICODE", Cards.maker("e004010012345678".unhex()))
        assertEquals("https://e.com/a", Cards.barcode(byteArrayOf(0xB7.toByte(), 4) + "e.com/a".toByteArray() + byteArrayOf(0xFE.toByte(), 0, 1, 2)))
        assertNull(Cards.barcode(byteArrayOf(1, 9, 65, 66, 67)))
    }

    @Test fun `nothing a card sends can break it`() {
        val r = Random(7)
        repeat(20_000) { val b = r.nextBytes(r.nextInt(48)); Cards.history(b); Cards.dir(b); Cards.desfire(b, b); Cards.desfireApps(b); Cards.vicinity(b); Cards.barcode(b); Cards.maker(b); Cards.Contact().heard(b, b, false) }
    }

    @Test fun `the same card is one row`() {
        val a = mapOf("kind" to "Tag", "uid" to "04:a2", "ndef" to "d0", "mark" to "3322"); val b = mapOf("kind" to "Key card", "uid" to "08:11:22:33", "random" to true, "chip" to "X")
        assertEquals(Cards.key(a), Cards.key(a + ("ndef" to "d1"))); assertEquals(Cards.key(b), Cards.key(b + ("uid" to "08:99:88:77"))); assertFalse(Cards.key(a) == Cards.key(b))
        assertFalse(Cards.key(Cards.closed("Bank card", "It can pay with Visa.")) == Cards.key(Cards.closed("Bank card", "It can pay with RuPay.")))
        // A reading that was cut short doesn't replace a whole one. New contents do.
        assertEquals(a, Cards.merge(a, a + ("mark" to "33xx"))); assertEquals(true, Cards.merge(a, a + mapOf("ndef" to "d1", "mark" to "33"))["changed"])
        assertEquals("3333", Cards.merge(a + ("mark" to "3xxx"), a + ("mark" to "3333"))["mark"])
    }

    @Test fun `a bank card leaves the phone as its kind only`() {
        val bad = Cards.closed("Bank card", "It can pay with Visa.") + mapOf("uid" to "04:de:ad", "ndef" to "4111111111111111", "map" to "4111", "mark" to "22", "hist" to "beef", "name" to "CARDHOLDER", "apps" to listOf(mapOf("id" to "a0000000031010")), "ats" to "7877")
        val tag = mapOf("kind" to "Tag", "chip" to "NTAG213", "uid" to "04:a2:7f", "atqa" to "0044", "sak" to "00", "ndef" to "d10100", "map" to "04a27f0000112233", "mark" to "333333xx", "about" to "a\nUID: 00", "secret" to "x")
        val items = listOf(bad, tag).mapIndexed { i, d -> mapOf("first" to 0L, "at" to 1000L, "n" to i + 1L, "data" to d) }
        val j = Cards.json("Lobby", 0, items); val t = Cards.text("Lobby", 0, items, ZoneOffset.UTC)
        for (s in listOf("4111", "CARDHOLDER", "a000000003", "beef", "dead", "de:ad", "DE AD", "7877", "secret")) { assertFalse(s, s in j); assertFalse(s, s in t) }
        val one = JSONObject(j).getJSONArray("items"); assertEquals(setOf("first", "last", "times", "kind", "about"), one.getJSONObject(0).keys().asSequence().toSet()); assertEquals("NTAG213", one.getJSONObject(1).getString("chip"))
        for (s in listOf("UID: 04 A2 7F\n", "ATQA: 00 44\n", "SAK: 00\n", "Page 0: 04 A2 7F 00\n", "Page 1: 00 11 ?? ??\n", "Times: 2\n", "First: 1970-01-01 00:00:00\n")) assertTrue(s, s in t)
        // Words from a tag can't pretend to be another line.
        assertEquals(1, t.lines().count { it.startsWith("UID:") })
    }

    @Test fun `what a reader did is told in steps`() {
        val c = Cards.Contact(); val t = Type4(NdefCode.make("link", mapOf("u" to "https://e.com")))
        fun send(s: String) { val b = s.unhex(); c.heard(b, t.answer(b), t.taken) }
        send("00a4040007a000000003101000"); assertEquals("It didn’t find what it asked for", c.words)
        send("00a4040007d276000085010100"); assertEquals("It found the tag and read nothing", c.words)
        send("00a4000c02e103"); send("00b000000f"); assertEquals("It read part of the tag", c.words)
        send("00a4000c02e104"); send("00b0000000"); send("00a4040007d276000085010100"); assertEquals("It read the whole tag", c.words)
        assertEquals(listOf("a0000000031010", "d2760000850101"), c.asked.toList())
    }
}
