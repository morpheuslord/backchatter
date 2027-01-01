package app.backchatter

import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.net.InetAddress
import java.net.ServerSocket
import java.nio.file.Files
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.concurrent.thread

class MapTest {
    private val server = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
    private val asked = CopyOnWriteArrayList<String>()
    @Volatile private var reply: () -> Pair<String, ByteArray> = { "404 Not Found" to ByteArray(0) }
    private val dir: File = Files.createTempDirectory("tiles").toFile()
    private val base = "http://127.0.0.1:${server.localPort}"
    private val day = 86_400_000L
    private val now = System.currentTimeMillis()
    private fun png(n: Int) = byteArrayOf(0x89.toByte(), 'P'.code.toByte(), 'N'.code.toByte(), 'G'.code.toByte(), 1, 2, 3, 4) + ByteArray(n)
    private fun tiles(most: Long = 60_000_000) = Tiles(dir, base, "Backchatter/test", most)

    private lateinit var serving: Thread

    @Before fun serve() {
        serving = thread(isDaemon = true) {
            while (!server.isClosed) runCatching {
                server.accept().use { s ->
                    val i = s.getInputStream(); val b = StringBuilder()
                    while (!b.endsWith("\r\n\r\n")) b.append(i.read().toChar())
                    val n = Regex("(?i)content-length: (\\d+)").find(b)?.groupValues?.get(1)?.toInt() ?: 0
                    asked += b.toString() + String(i.readNBytes(n))
                    val (head, body) = reply()
                    s.getOutputStream().write("HTTP/1.1 $head\r\nContent-Length: ${body.size}\r\nConnection: close\r\n\r\n".toByteArray() + body)
                }
            }
        }
    }
    /** A thread that waits in accept() can still answer one more call after close(), so this waits until it has ended. */
    private fun offline() { server.close(); serving.join(10_000); assertFalse(serving.isAlive) }
    @After fun stop() { server.close(); dir.deleteRecursively() }

    @Test fun aPieceIsAskedForOnceAndThenOnlyWhenItIsOld() {
        reply = { "200 OK\r\nCache-Control: public, max-age=3600\r\nETag: \"a1\"" to png(10) }
        val t = tiles()
        assertArrayEquals(png(10), t.get(5, 3, 4, now))
        assertArrayEquals(png(10), t.get(5, 3, 4, now + 3_000_000))
        assertEquals(1, asked.size)
        assertTrue(asked[0].startsWith("GET /5/3/4.png ") && "User-Agent: Backchatter/test\r\n" in asked[0])
        assertFalse("referer" in asked[0].lowercase() || "no-cache" in asked[0].lowercase())
        // Past its hour it asks whether anything changed, and the answer counts for another hour.
        reply = { "304 Not Modified\r\nCache-Control: max-age=3600" to ByteArray(0) }
        assertArrayEquals(png(10), t.get(5, 3, 4, now + 3_700_000))
        assertTrue("If-None-Match: \"a1\"" in asked[1])
        t.get(5, 3, 4, now + 7_000_000)
        assertEquals(2, asked.size)
        // Without a connection the old piece still shows, for 30 days.
        offline()
        assertArrayEquals(png(10), t.get(5, 3, 4, now + 20 * day))
        assertThrows(Cant::class.java) { t.get(5, 3, 4, now + 31 * day) }
    }

    @Test fun whatIsNoPieceOfMapIsNotKept() {
        reply = { "200 OK" to "<html>Sign in to the hotel".toByteArray() }
        val t = tiles()
        assertThrows(Cant::class.java) { t.get(1, 0, 0, now) }
        reply = { "200 OK" to png(2_000_000) }
        assertThrows(Cant::class.java) { t.get(1, 0, 0, now) }
        assertThrows(Cant::class.java) { t.get(1, 2, 0, now) }
        assertEquals(0, t.size())
        assertEquals(2, asked.size)
        // After a refusal it stays quiet for five minutes.
        reply = { "429 Too Many Requests" to ByteArray(0) }
        assertThrows(Cant::class.java) { t.get(1, 0, 0, now) }
        assertThrows(Cant::class.java) { t.get(1, 1, 0, now + 60_000) }
        assertEquals(3, asked.size)
        reply = { "200 OK" to png(5) }
        t.get(1, 1, 0, now + 301_000)
        assertEquals(4, asked.size)
    }

    @Test fun theOldestPiecesMakeRoom() {
        reply = { "200 OK" to png(1000) }
        val t = tiles(30_000)
        for (i in 0 until 40) t.get(8, i, 0, now + i * 1000)
        assertTrue(t.size() in 20_000..30_000)
        t.get(8, 39, 0, now + 50_000)
        assertEquals(40, asked.size)
        t.clear()
        assertEquals(0, t.size())
    }

    private val lte = """{"gen":"4G","mcc":"001","mnc":"01","area":12,"cell":39007,"operator":"Test","channel":1300,"code":7}"""

    @Test fun onlyTheTowersNumbersGoOut() {
        reply = { "200 OK" to """{"location":{"lat":1.5,"lng":2.5},"accuracy":700}""".toByteArray() }
        val m = Masts("$base/v1/geolocate", "Backchatter/test")
        assertEquals(Triple(1.5, 2.5, 700.0), m.find(JSONObject(lte)))
        val q = JSONObject(asked[0].substringAfter("\r\n\r\n"))
        assertEquals(setOf("considerIp", "fallbacks", "cellTowers"), q.keys().asSequence().toSet())
        assertFalse(q.getBoolean("considerIp") || q.getJSONObject("fallbacks").getBoolean("ipf") || q.getJSONObject("fallbacks").getBoolean("lacf"))
        val cell = q.getJSONArray("cellTowers").getJSONObject(0)
        assertEquals(setOf("radioType", "mobileCountryCode", "mobileNetworkCode", "locationAreaCode", "cellId"), cell.keys().asSequence().toSet())
        assertEquals(39007, cell.getInt("cellId"))
        // A guess from the area or the internet address is no answer.
        reply = { "200 OK" to """{"location":{"lat":1.5,"lng":2.5},"accuracy":70000,"fallback":"lacf"}""".toByteArray() }
        assertNull(m.find(JSONObject(lte)))
        reply = { "404 Not Found" to ByteArray(0) }
        assertNull(m.find(JSONObject(lte)))
        assertThrows(Cant::class.java) { m.find(JSONObject(lte.replace("4G", "5G"))) }
        assertThrows(Cant::class.java) { m.find(JSONObject("""{"gen":"4G","mcc":"001"}""")) }
        assertEquals(3, asked.size)
        reply = { "200 OK" to """{"location":{"lat":"x"}}""".toByteArray() }
        assertThrows(Cant::class.java) { m.find(JSONObject(lte)) }
    }
}
