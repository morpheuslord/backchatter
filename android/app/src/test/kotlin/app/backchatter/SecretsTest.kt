package app.backchatter

import app.backchatter.engine.Secrets
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The gaps the security thread found: more names, and four more shapes, all masked and reversible, and fast on hostile input. */
class SecretsTest {
    private val s = "482zq911"
    private val names = "password Password newPassword user_password mpin upiPin upi-pin tpin passcode otp otpCode smsOtp accessToken access_token refreshToken idToken sessionId JSESSIONID clientSecret apiKey accountNumber account_no accNo cardNumber cvv cvv2 cardPin securityAnswer seedPhrase mnemonic privateKey aadhaar aadhaarNumber pan panNumber authToken deviceToken recoveryCode backupCode totpSecret".split(" ")
    private val shapes = linkedMapOf<String, (String) -> String>(
        "json" to { "{\"$it\":\"$s\"}" },
        "spaced" to { "{\"$it\" : \"$s\"}" },
        "nested" to { "{\"d\":\"{\\\"$it\\\":\\\"$s\\\"}\"}" },
        "form" to { "a=1&$it=$s&b=2" },
        "query" to { "GET /x?$it=$s HTTP/1.1" },
        "xml" to { "<$it>$s</$it>" },
        "pair" to { "{\"name\":\"$it\",\"value\":\"$s\"}" },
        "key pair" to { "{\"key\":\"$it\",\"value\":\"$s\"}" },
        "header" to { "X: 1\r\n$it: $s\r\n" },
    )

    @Test fun `every secret name is masked in every shape`() {
        for ((shape, f) in shapes) {
            val readable = names.filter { s in Secrets.hide(f(it)).first }
            assertTrue("$shape still readable: ${readable.joinToString(" ")}", readable.isEmpty())
        }
    }

    @Test fun `every shape puts the secret back byte for byte`() {
        for ((shape, f) in shapes) for (name in names) {
            val t = f(name)
            val (h, k) = Secrets.hide(t)
            assertEquals(shape, t, Secrets.restore(h, k))
        }
    }

    @Test fun `round-trips a mixed object, numbers come back without quotes`() {
        val t = "{\"otp\":123456,\"mpin\":4829,\"amount\":500,\"company\":\"x\",\"pinned\":true,\"pinCode\":560001,\"author\":\"y\",\"token_type\":\"Bearer\"}"
        val (h, k) = Secrets.hide(t)
        assertFalse("123456" in h); assertFalse("4829" in h); assertFalse("Bearer" in h)
        assertTrue("\"amount\":500" in h)
        assertEquals(t, Secrets.restore(h, k))
    }

    @Test(timeout = 8000) fun `hostile input stays fast and never crashes`() {
        for (bad in listOf("\"password\":\"" + "\\".repeat(2_000_000), "password=".repeat(200_000), "\"otp\":".repeat(300_000), "eyJ".repeat(600_000), "a".repeat(2_000_000), "<pin".repeat(400_000))) {
            val (h, k) = Secrets.hide(bad)
            Secrets.restore(h, k)
        }
    }
}
