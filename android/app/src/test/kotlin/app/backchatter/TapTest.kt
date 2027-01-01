package app.backchatter

import app.backchatter.NdefCode.hex
import app.backchatter.NdefCode.unhex
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TapTest {
    /** A card that answers the payment directory with a Visa application is a bank card, and its exchange is dropped. */
    @Test fun `a payment card is told apart and its exchange is never kept`() {
        val send: (ByteArray) -> ByteArray? = { req ->
            when (req.hex()) {
                // 2PAY.SYS.DDF01: answer with an FCI that lists a Visa AID.
                "00a404000e325041592e5359532e444446303100" -> "4f07a0000000031010".unhex() + "9000".unhex()
                else -> "6a82".unhex()
            }
        }
        val trace = TagReader.Trace()
        val card = TagReader.talk(send, hasNdef = false, trace = trace)
        assertTrue("private", card.private)
        assertEquals("Bank card", card.kind)
        assertTrue("says Visa", "Visa" in card.about!!)
        assertTrue("number not read", "number wasn’t read" in card.about!!)
        // Nothing of the exchange leaves: no step, so no command, reply or AID can reach the database or the server.
        assertTrue("no steps kept", trace.steps.isEmpty())
        assertFalse("no AID anywhere", trace.steps.toString().contains("a0000000031010"))
    }

    /** A DESFire card that is not a payment card keeps its exchange as steps, each raw and timed. */
    @Test fun `a non-payment card keeps its exchange as steps`() {
        var af = 0
        val send: (ByteArray) -> ByteArray? = { req ->
            when (req.hex()) {
                "9060000000" -> "04010101001a05".unhex() + "91af".unhex()
                "90af000000" -> if (af++ == 0) "04010101000105".unhex() + "91af".unhex() else "04112233445566aabbccddee1219".unhex() + "9100".unhex()
                "905a00000300000000" -> "9100".unhex()
                "906a000000" -> "2081f4".unhex() + "9100".unhex()
                else -> "6a82".unhex()
            }
        }
        val trace = TagReader.Trace()
        val card = TagReader.talk(send, hasNdef = false, trace = trace)
        assertFalse("not private", card.private)
        assertEquals("Key or travel card", card.kind)
        assertEquals("MIFARE DESFire EV1", card.chip)
        assertTrue("steps kept", trace.steps.isNotEmpty())
        val ver = trace.steps.first { it["name"] == "Get version" }
        assertEquals(true, ver["ok"])
        assertEquals("9060000000", (ver["sent"] as String).let { java.util.Base64.getDecoder().decode(it).hex() })
        assertTrue("reply kept raw", (ver["got"] as String).isNotEmpty())
        assertTrue("ms present", ver["ms"] is Long)
    }

    /** The understood parts of a read, what changed, and the parts not readable. */
    @Test fun `fields and unknown decode a known tag`() {
        val d = mapOf(
            "kind" to "Tag", "chip" to "NTAG213", "type" to "NFC Forum Type 2", "uid" to "04:a2:7f", "atqa" to "0044", "sak" to "00",
            "techs" to listOf("NfcA", "MifareUltralight", "Ndef"), "records" to listOf(mapOf("kind" to "link", "v" to mapOf("u" to "https://e.com"))),
            "facts" to listOf(listOf("Family", "NTAG")), "mark" to "0011222222xx", "ndef" to "d101", "locked" to false,
        )
        assertEquals("id:04:a2:7f", Tap.id(d))
        assertNull("a made-up ID has no stable id", Tap.id(d + mapOf("random" to true)))

        val f = JSONObject(Tap.fields(d, prev = d + mapOf("ndef" to "00", "locked" to false)))
        assertEquals("Tag", f.getString("kind"))
        assertEquals("NTAG213", f.getString("chip"))
        f.getJSONObject("identity").let { assertEquals("04:a2:7f", it.getString("uid")); assertEquals("0044", it.getString("atqa")); assertEquals("00", it.getString("sak")) }
        assertEquals(1, f.getJSONArray("records").length())
        assertTrue("change noted", f.getJSONArray("changed").join(" ").contains("What it holds changed"))

        // Two bytes were not readable; nothing of their contents is guessed.
        val u = Tap.unknown(d)!!
        assertTrue("2 bytes could not be read" in u)
        assertNull("no change before a first read", Tap.changed(null, d))
        assertNull("no change when the same", Tap.changed(d, d))
        assertEquals(listOf("It is now locked"), Tap.changed(d, d + mapOf("locked" to true)))

        // A private card carries only its kind, never identity, records or an exchange.
        assertEquals(setOf("kind"), JSONObject(Tap.fields(Cards.closed("Bank card", "It can pay with Visa."), null)).keys().asSequence().toSet())
    }

    /** The server refuses a whole read when one field has the wrong form (server/backend/backchatter/taps.py). */
    @Test fun `a read goes out in the forms the server takes`() {
        val d = mapOf("kind" to "Tag", "facts" to listOf(listOf("Family", "NTAG"), listOf("Pages", 45)), "mark" to "0011222222xx44", "ndef" to "d101")
        val o = JSONObject(Tools.json(Tap.out(d)).toString())
        assertEquals("0QE=", o.getString("ndef"))
        o.getJSONObject("fields").let { assertEquals("NTAG", it.getString("Family")); assertEquals("45", it.getString("Pages")) }
        assertTrue(o.getJSONArray("unknown").length() > 0); assertTrue(o.getJSONArray("unknown").getString(0).contains("could not be read"))
        val card = Tap.out(d + mapOf("private" to true, "kind" to "Visa"))
        assertTrue("$card", listOf("fields", "unknown", "ndef", "facts").none { it in card })
    }
}
