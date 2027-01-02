package app.backchatter

import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.net.Socket
import java.security.KeyPairGenerator
import java.security.Signature

/** Files against a small stand-in that opens, checks and keeps parts the way the protocol says. */
class FilesTest {
    @get:Rule val tmp = TemporaryFolder()
    private val keys = JSONObject(generateSequence(File("").absoluteFile) { it.parentFile }.map { File(it, "server/vectors/envelope.json") }.first { it.exists() }.readText()).getJSONObject("keys")
    private fun key(n: String) = Envelope.unb64(keys.getString(n))
    private val sign = KeyPairGenerator.getInstance("EC").apply { initialize(256) }.generateKeyPair()
    private lateinit var f: File
    private val all = ByteArray(2 * Files.PART + 1000).also(java.util.Random(7)::nextBytes)

    private val have = sortedMapOf<Int, ByteArray>()
    private val asked = ArrayList<String>()
    private var spoil = 0; private var odd: String? = null; private var refuse: Pair<Int, String>? = null

    private val peer = Peer(Address.of("https://a.b")!!, "ph_1", key("server_public"), key("phone_seal_private"), { b -> Signature.getInstance("SHA256withECDSA").run { initSign(sign.private); update(b); sign() } }, { _, _ -> Line() }, { 1000 })

    private inner class Line : Socket() {
        private val out = ByteArrayOutputStream()
        override fun getOutputStream() = out
        override fun getInputStream(): ByteArrayInputStream {
            val (code, text) = answer(out.toByteArray())
            return ByteArrayInputStream("HTTP/1.1 $code X\r\nContent-Length: ${text.length}\r\n\r\n$text".toByteArray())
        }
        override fun setSoTimeout(t: Int) = Unit
        override fun close() = Unit
    }

    private fun answer(b: ByteArray): Pair<Int, String> {
        val cut = String(b, Charsets.ISO_8859_1).indexOf("\r\n\r\n"); val head = String(b, 0, cut).split("\r\n"); val body = b.copyOfRange(cut + 4, b.size)
        val h = head.drop(1).associate { it.substringBefore(": ").lowercase() to it.substringAfter(": ") }
        val (method, path) = head[0].split(" "); val bits = path.substringBefore('?').split("/")
        asked += "$method ${bits.getOrNull(5) ?: ""}".trim()
        val purpose = if (method == "GET") "file:${bits[4]}" else "part:${bits[4]}:${bits[5]}"
        assertTrue(Signature.getInstance("SHA256withECDSA").run { initVerify(sign.public); update(Envelope.signedText(purpose, "ph_1", h["x-bc-id"]!!, h["x-bc-time"]!!.toLong(), body)); verify(Envelope.unb64(h["x-bc-signature"]!!)) })
        odd?.let { return 200 to it }
        fun lacks() = (0..2).filter { it !in have }
        if (method == "GET") return 200 to "{\"known\":${have.isNotEmpty()},\"complete\":${lacks().isEmpty()},\"missing\":${if (have.isEmpty()) emptyList() else lacks()}}"
        refuse?.let { return it.first to "{\"detail\":\"${it.second}\"}" }
        assertEquals("size=${all.size}&parts=3", path.substringAfter('?'))
        have[bits[5].toInt()] = Envelope.open(body, key("server_private"), Envelope.info(purpose, "ph_1", h["x-bc-id"]!!, 1000))
        if (lacks().isEmpty() && spoil-- > 0) { have.clear(); return 422 to "{\"detail\":\"The file does not match its name\"}" }
        return 200 to "{\"complete\":${lacks().isEmpty()},\"missing\":${lacks()}}"
    }

    @Before fun write() { f = tmp.newFile("a.pcap").apply { writeBytes(all) } }
    private fun send(go: () -> Boolean = { true }, there: () -> Boolean = { f.exists() }, sent: (Int) -> Unit = {}) = Files.send(peer, f, go, there, sent)
    private fun whole() = have.values.fold(ByteArrayOutputStream()) { o, b -> o.apply { write(b) } }.toByteArray()

    @Test fun `each part opens with the server's key and together they are the file`() {
        val sizes = ArrayList<Int>()
        assertEquals(Envelope.hex(Envelope.sha256(all)), send { sizes += it })
        assertEquals(listOf(1000, Files.PART, Files.PART), sizes)
        assertArrayEquals(all, whole())
        asked.clear(); send(); assertEquals("nothing goes twice", listOf("GET"), asked)
    }

    @Test fun `goes on after the parts that arrived`() {
        var n = 0
        assertNull(send(go = { n < 1 }) { n++ })
        asked.clear(); assertTrue(send() != null)
        assertEquals(listOf("GET", "PUT 1", "PUT 0"), asked); assertArrayEquals(all, whole())
    }

    @Test fun `stops when the recording is deleted or changes on the way`() {
        assertThrows(Gone::class.java) { send { f.delete() } }; assertEquals(1, have.size)
        assertThrows(Gone::class.java) { send() }
        write2(); have.clear(); assertThrows(Gone::class.java) { send { f.appendBytes(byteArrayOf(1)) } }
        write2(); have.clear(); assertThrows("its switch was turned off", Gone::class.java) { send(there = { have.isEmpty() }) }
        f.writeBytes(ByteArray(0)); assertThrows(Gone::class.java) { send() }
    }
    private fun write2() = f.writeBytes(all)

    @Test fun `starts again once when it arrived damaged`() {
        spoil = 1; assertTrue(send() != null); assertArrayEquals(all, whole())
        have.clear(); spoil = 2; assertEquals(422, assertThrows(Turned::class.java) { send() }.status)
    }

    @Test fun `a refusal costs one part, and odd answers end it`() {
        refuse = 403 to "Files are accepted on the lab network only"
        assertEquals(403, assertThrows(Turned::class.java) { send() }.status); assertEquals(listOf("GET", "PUT 2"), asked)
        for (x in listOf("{\"known\":true,\"complete\":false,\"missing\":[3]}", "{\"known\":true,\"complete\":false,\"missing\":[-1]}", "{\"known\":true,\"complete\":false,\"missing\":[]}")) { odd = x; assertThrows(x, IOException::class.java) { send() } }
        for (x in listOf("{}", "[]", "no")) { odd = x; assertThrows(x, org.json.JSONException::class.java) { send() } }
        odd = "{\"known\":true,\"complete\":false,\"missing\":[1]}"; assertThrows("the same part for ever", IOException::class.java) { send() }
    }

    @Test fun `asking whether files are taken costs a byte and keeps nothing`() {
        refuse = 403 to "Files are accepted on your own network only"; assertEquals(false, Files.taken(peer))
        refuse = 400 to "The size and the number of parts do not fit"; assertEquals(true, Files.taken(peer))
        refuse = 503 to "Busy"; assertEquals(503, assertThrows(Turned::class.java) { Files.taken(peer) }.status)
        assertEquals(listOf("PUT 0", "PUT 0", "PUT 0"), asked); assertTrue(have.isEmpty())
    }
}
