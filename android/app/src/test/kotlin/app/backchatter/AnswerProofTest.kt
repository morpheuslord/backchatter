package app.backchatter

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.io.File

/**
 * Reads proofs that the server's own code made (server/backend/tests/test_answer_proof.py writes and checks the file).
 * Our other tests make both sides themselves, which is how the app could expect hex while the server sent base64url.
 */
class AnswerProofTest {
    @Test fun `the app accepts the proofs the server makes`() {
        val o = JSONObject(generateSequence(File("").absoluteFile) { it.parentFile }.map { File(it, "server/backend/tests/answer-proof.json") }.first { it.exists() }.readText())
        val device = o.getString("device"); val id = o.getString("id"); val time = o.getLong("time")
        // The same made-up keys as in the server's test: the bytes 0 to 31 and 32 to 63.
        val key = Envelope.answerKey(ByteArray(32) { it.toByte() }, Envelope.public(ByteArray(32) { (it + 32).toByte() }), device)
        for (purpose in listOf("live", "packets")) {
            val a = o.getJSONObject("answers").getJSONObject(purpose)
            assertEquals(a.getString("json"), Envelope.openMac(a.getString("answer"), key, purpose, device, id, time))
            assertNull("another message's proof", Envelope.openMac(a.getString("answer"), key, purpose, device, id, time + 1))
        }
    }
}
