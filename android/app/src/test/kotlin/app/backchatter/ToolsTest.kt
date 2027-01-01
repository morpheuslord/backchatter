package app.backchatter

import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import java.net.ServerSocket
import java.net.Socket
import java.net.URL
import kotlin.concurrent.thread
import kotlin.math.PI
import kotlin.math.roundToInt
import kotlin.math.sin
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ToolsTest {
    private fun signs(s: String) = Links.signs(Links.parse(s)!!)
    private fun worst(s: String) = signs(s).map { it.first }.let { if ("stop" in it) "stop" else if ("wait" in it) "wait" else "ok" }

    @Test fun lookalikes() {
        for (s in listOf("https://arnazon.com/login", "https://rnicrosoft.com", "https://paypa1.com", "https://g00gle.com", "https://pay-pal.com", "https://раypal.com", "https://аррӏе.com", "https://paypál.com", "https://paypal.com.account-check.xyz/a", "https://paypal-login.com", "https://arnazon-pay.xyz"))
            assertEquals(s, "stop", worst(s))
        assertEquals(Links.shape("example"), Links.shape("exarnple"))
    }

    @Test fun tricks() {
        assertTrue(signs("https://google.com@evil.example/").any { "@" in it.second && "evil.example" in it.second })
        assertEquals("evil.example", Links.parse("https://evil.example\\@google.com/")!!.host)
        assertEquals("stop", worst("http://192.0.2.7/x"))
        assertEquals("wait", worst("https://paypal.xyz"))
        assertEquals("wait", worst("http://example.org/"))
        assertEquals("wait", worst("https://example.org/a.APK"))
        assertEquals("/a%20b%7Cc", Links.parse("https://example.org/a b|c")!!.rawPath)
        assertNull(Links.parse("ftp://example.org/"))
    }

    @Test fun honestSitesStayClean() {
        for (s in listOf("https://www.google.com/search?q=a", "https://PayPal.com", "https://google.co.in", "https://www.amazon.de", "https://amazon.co.uk/x", "https://pineapple.com", "https://münchen.de", "https://пример.рф", "https://en.wikipedia.org/wiki/Paypal", "https://fonts.googleapis.com", "https://someone.github.io/page", "https://retail.onlinesbi.sbi", "https://sbi.bank.in", "https://uidai.gov.in", "https://news.ycombinator.com", "https://click.example.com", "https://google.com./"))
            assertEquals("$s ${signs(s)}", "ok", worst(s))
    }

    private fun tone(hz: Double, loud: Double) = DoubleArray(2048).also { sum -> repeat(10) { r -> Sensors.power(ShortArray(4096) { i -> (loud * sin(2 * PI * hz * (r * 4096 + i) / 48_000) + 40 * Math.random() - 20).roundToInt().toShort() }).forEachIndexed { i, v -> sum[i] += v } } }

    @Test fun findsATone() {
        val (khz, over) = Sensors.loudest(tone(18_600.0, 300.0), 10)
        assertEquals(18.6, khz, .05); assertTrue("$over", over > 18)
        assertTrue(Sensors.loudest(tone(18_600.0, 0.0), 10).second < 18)
        // A loud tone people can hear isn't a beacon.
        assertTrue(Sensors.loudest(tone(3_000.0, 8000.0), 10).second < 18)
        assertEquals(18_600 * 96 / 24_000, Sensors.bars(tone(18_600.0, 300.0), 10).withIndex().maxBy { it.value }.index)
    }

    @Test fun operatorsWords() {
        assertEquals("+919876543210", Calls.to("Call forwarding unconditional: Voice forwarded to +919876543210"))
        assertEquals("+919876543210", Calls.to("Voice: +919876543210. Data: Not forwarded. Active"))
        assertNull(Calls.to("Not forwarded"))
        assertNull(Calls.to("Call forwarding is not active. 9876543210"))
    }

    @Test fun looksInsideCode() {
        val t = HashSet<String>(); val h = HashSet<String>()
        Inspect.code("xLcom/appsflyer/AFLogger; Lcom/adjust/sdkx; https://Api.Example.com/v1 http://x https://a.b.example-cdn.net\u0000".toByteArray(), t, h)
        assertEquals(setOf("AppsFlyer"), t); assertEquals(setOf("api.example.com", "a.b.example-cdn.net"), h)
        Inspect.code("https://".toByteArray(), t, h); Inspect.code("Lcom/".toByteArray(), t, h); Inspect.code("http".toByteArray(), t, h)
    }

    @Test fun readsAQrCode() {
        val m = QRCodeWriter().encode("https://example.org/menu", BarcodeFormat.QR_CODE, 300, 300)
        fun dots(ink: Int, paper: Int) = IntArray(90_000) { if (m[it % 300, it / 300]) ink else paper }
        assertEquals("https://example.org/menu", Qr.text(dots(0xff000000.toInt(), -1), 300, 300))
        assertEquals("https://example.org/menu", Qr.text(dots(-1, 0xff000000.toInt()), 300, 300))
        assertNull(Qr.text(IntArray(10_000) { -1 }, 100, 100))
    }

    @Test fun plainRequestStopsAtItsLimit() {
        ServerSocket(0).use { s ->
            thread { s.accept().use { c -> c.getInputStream().read(ByteArray(2000)); runCatching { c.getOutputStream().apply { write("HTTP/1.1 200 OK\r\nX: y\r\n\r\n".toByteArray()); repeat(1000) { write(ByteArray(1000)) } } } } }
            val (h, b) = Plain.ask(URL("http://localhost:${s.localPort}/a b"), "GET", emptyMap(), null, 5000) { Socket("localhost", s.localPort) }
            assertEquals(200, h.status); assertEquals(5000, b.size)
        }
    }
}
