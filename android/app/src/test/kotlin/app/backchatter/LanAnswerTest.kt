package app.backchatter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.net.Socket

/**
 * The LAN answer proof (server/PROTOCOL.md, "At home, over plain HTTP"). The crypto is checked against the fixed test
 * vector, and the routing against a fake server that answers over the home address and the domain.
 */
class LanAnswerTest {
    private val seal = ByteArray(32) { it.toByte() }                 // 000102..1f
    private val server = hex("358072d6365880d1aeea329adf9121383851ed21a28e3b75e965d0d2cd166254")
    private val device = "ph_test"
    private val id = "11111111-2222-3333-4444-555555555555"
    private val time = 1798781095646L

    private fun hex(s: String) = ByteArray(s.length / 2) { ((s[it * 2].digitToInt(16) shl 4) or s[it * 2 + 1].digitToInt(16)).toByte() }
    private fun hex(b: ByteArray) = b.joinToString("") { "%02x".format(it) }

    // ---- the fixed vector ----

    @Test fun reproducesTheVectorKeyAndMac() {
        val key = Envelope.answerKey(seal, server, device)
        assertEquals("6b6208e9b98b2dacdafe5dc65a896865dcacd8a7029adb88b2aaea0329b786ce", hex(key))

        val body = "{\"stored\":1}".toByteArray()
        assertEquals("backchatter/1 answer batch ph_test $id $time 200 2bac1adbcafa8312a929674f924cf1a8a75a74c6fc74d0fd7fbf41abd03d0c31",
            Envelope.answerText("batch", device, id, time, 200, body))
        assertEquals("d19f09ea358936c2295af8003b8811cccb494828d7ad93a8bb24a100eceb7d6d",
            hex(Envelope.answerMac(key, "batch", device, id, time, 200, body)))
        // The http header carries that MAC as base64url, and only the right one checks out.
        assertTrue(Envelope.answerOk("0Z8J6jWJNsIpWvgAO4gRzMtJSCjXrZOouyShAOzrfW0", key, "batch", device, id, time, 200, body))
        assertFalse(Envelope.answerOk(null, key, "batch", device, id, time, 200, body))
        assertFalse(Envelope.answerOk("not base64url!!", key, "batch", device, id, time, 200, body))
        assertFalse(Envelope.answerOk("0Z8J6jWJNsIpWvgAO4gRzMtJSCjXrZOouyShAOzrfW0", key, "batch", device, id, time, 500, body))
    }

    // ---- the live copy's "<mac>.<json>" answers ----

    @Test fun livesMacSplitsAndVerifies() {
        val key = Envelope.answerKey(seal, server, device)
        val json = "{\"id\":\"$id\",\"stored\":1}"
        // The live/packets answer carries the MAC as base64url, the same encoding as the X-BC-Answer header and what the
        // server sends (server/PROTOCOL.md; tests/test_lan.py). Reading it as hex meant the phone never proved a live
        // answer: over home it fell back to the domain, and over the domain it re-sent the same records on a reconnect
        // loop because the "<mac>.<json>" string didn't parse as JSON.
        val mac = Envelope.b64(Envelope.answerMac(key, "live", device, id, time, 200, json.toByteArray()))
        assertEquals(json, Envelope.openMac("$mac.$json", key, "live", device, id, time))
        // The old 64-hex form the phone used to expect is rejected now, so it can never disagree with the server again.
        assertNull(Envelope.openMac("${hex(Envelope.answerMac(key, "live", device, id, time, 200, json.toByteArray()))}.$json", key, "live", device, id, time))
        // A tampered MAC, a tampered body, and a plain-JSON answer (an error) all fail to prove.
        assertNull(Envelope.openMac("${mac.dropLast(1)}${if (mac.last() == 'A') 'B' else 'A'}.$json", key, "live", device, id, time))
        assertNull(Envelope.openMac("$mac.{\"id\":\"$id\",\"stored\":2}", key, "live", device, id, time))
        assertNull(Envelope.openMac("{\"error\":\"Too large\"}", key, "live", device, id, time))
        assertNull(Envelope.openMac("$mac.$json", key, "packets", device, id, time))  // wrong purpose
    }

    // ---- lan-first delivery with fallback to the domain ----

    private val lan = Address.of("http://192.168.1.5:3333", plain = true)!!
    private val dom = Address.of("https://backchatter.example")!!

    /** A socket that feeds back whatever [answer] makes of the request that was written to it. */
    private class Fake(val answer: (ByteArray) -> ByteArray) : Socket() {
        val wrote = ByteArrayOutputStream()
        override fun getOutputStream() = wrote
        override fun getInputStream() = ByteArrayInputStream(answer(wrote.toByteArray()))
        override fun setSoTimeout(t: Int) {}
        override fun setTcpNoDelay(on: Boolean) {}
        override fun isConnected() = true
        override fun close() {}
    }

    private fun resp(status: Int, body: String, mac: String?): ByteArray {
        val b = body.toByteArray()
        val h = StringBuilder("HTTP/1.1 $status X\r\nContent-Length: ${b.size}\r\n")
        if (mac != null) h.append("X-BC-Answer: $mac\r\n")
        h.append("Connection: close\r\n\r\n")
        return h.toString().toByteArray(Charsets.ISO_8859_1) + b
    }

    private val reqId = Regex("X-BC-Id: (\\S+)")
    private val reqTime = Regex("X-BC-Time: (\\d+)")
    private fun rightMac(req: ByteArray, body: String): String {
        val r = String(req, Charsets.ISO_8859_1)
        val i = reqId.find(r)!!.groupValues[1]; val t = reqTime.find(r)!!.groupValues[1].toLong()
        return Envelope.b64(Envelope.answerMac(Envelope.answerKey(seal, server, device), "batch", device, i, t, 200, body.toByteArray()))
    }

    /** Builds a Peer whose home answers with [home] and whose domain always proves a good 200. [hits] counts the domain. */
    private fun peer(hits: IntArray, home: (ByteArray) -> ByteArray): Peer =
        Peer(dom, device, server, seal, { ByteArray(0) }, { at, _ ->
            if (at.tls) Fake { hits[0]++; resp(200, "{\"at\":\"domain\"}", rightMac(it, "{\"at\":\"domain\"}")) } else Fake(home)
        }, lan = lan)

    @Test fun aProvedHomeAnswerIsUsedAndTheDomainIsNotTouched() {
        val hits = intArrayOf(0)
        val p = peer(hits) { resp(200, "{\"at\":\"home\"}", rightMac(it, "{\"at\":\"home\"}")) }
        assertEquals("{\"at\":\"home\"}", p.batch(listOf("{}")).first)
        assertEquals(0, hits[0])
    }

    @Test fun aWrongHomeMacDropsToTheDomain() {
        val hits = intArrayOf(0)
        val p = peer(hits) { resp(200, "{\"at\":\"home\"}", "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA") }
        assertEquals("{\"at\":\"domain\"}", p.batch(listOf("{}")).first)
        assertEquals(1, hits[0])
    }

    @Test fun aMissingHomeMacDropsToTheDomain() {
        val hits = intArrayOf(0)
        val p = peer(hits) { resp(200, "{\"at\":\"home\"}", null) }
        assertEquals("{\"at\":\"domain\"}", p.batch(listOf("{}")).first)
        assertEquals(1, hits[0])
    }

    @Test fun a401OnHomeDropsToTheDomainAndIsNeverARemoval() {
        val hits = intArrayOf(0)
        // A 401 for an unknown device carries no proof. It must not surface as a Turned(401), which is what removes the phone.
        val p = peer(hits) { resp(401, "{\"detail\":\"unknown device\"}", null) }
        val got = try { p.batch(listOf("{}")).first } catch (e: Turned) { "REMOVED via ${e.status}" }
        assertEquals("{\"at\":\"domain\"}", got)
        assertEquals(1, hits[0])
    }

    @Test fun anUnreachableHomeDropsToTheDomain() {
        val hits = intArrayOf(0)
        val p = peer(hits) { throw java.net.ConnectException("no route") }
        assertEquals("{\"at\":\"domain\"}", p.batch(listOf("{}")).first)
        assertEquals(1, hits[0])
    }

    @Test fun aRealDomain401StillPropagatesSoRemovalWorks() {
        // With no home address set, the domain's own 401 must reach the caller as Turned(401): that is a real removal.
        val p = Peer(dom, device, server, seal, { ByteArray(0) }, { _, _ -> Fake { resp(401, "{\"detail\":\"gone\"}", null) } })
        val e = try { p.batch(listOf("{}")); null } catch (e: Turned) { e }
        assertEquals(401, e!!.status)
    }

    /** Something at the home address takes the connection and says nothing. It cost a minute for each request. */
    @Test fun aSilentHomeIsWaitedForOnceAndThenLeftAlone() {
        val hits = intArrayOf(0); var asked = 0; var waits = 0
        val quiet = Address.of("http://192.168.1.77:3333", plain = true)!!
        val p = Peer(dom, device, server, seal, { ByteArray(0) }, { at, _ ->
            if (at.tls) Fake { hits[0]++; resp(200, "{}", rightMac(it, "{}")) } else object : Socket() {
                override fun getOutputStream() = ByteArrayOutputStream()
                override fun getInputStream(): java.io.InputStream = throw java.net.SocketTimeoutException("Read timed out")
                override fun setSoTimeout(t: Int) { waits = maxOf(waits, t) }
                override fun setTcpNoDelay(on: Boolean) {}
                override fun close() {}
            }.also { asked++ }
        }, lan = quiet)
        repeat(3) { p.batch(listOf("{}")) }
        assertEquals("every request went over the domain", 3, hits[0]); assertEquals("home was tried once", 1, asked)
        assertEquals("and for a quarter of a minute", 15_000, waits)
    }
}
