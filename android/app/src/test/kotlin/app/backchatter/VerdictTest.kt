package app.backchatter

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The verdict must not send the owner after a test copy when the app pins in its own native code, where a copy can’t help. */
class VerdictTest {
    private fun detail(v: Map<String, Any?>) = v["detail"] as String

    /** A plain pinning app (no native pin) that refused: a copy is worth suggesting. */
    @Test fun copySuggestedForNeedsCopy() {
        val v = Decrypt.verdictOf(read = 0, leak = 0, refusedApp = 3, refusedOther = 0, flutter = false, native = false, copy = false)
        assertTrue(detail(v).contains("test copy", true))
    }

    /** A native-pinned app that refused: say a copy is unlikely to help, never suggest installing one. */
    @Test fun noCopyForNativePinOnRefusal() {
        val v = Decrypt.verdictOf(read = 0, leak = 0, refusedApp = 3, refusedOther = 0, flutter = false, native = true, copy = false)
        assertTrue(detail(v).contains("unlikely to help", true))
        assertFalse(detail(v).contains("Install the test copy", true))
        assertFalse(detail(v).contains("A test copy accepts it", true))
    }

    /** Flutter keeps its own plain explanation and still suggests no copy. */
    @Test fun flutterExplained() {
        val v = Decrypt.verdictOf(read = 0, leak = 0, refusedApp = 2, refusedOther = 0, flutter = true, native = true, copy = false)
        assertTrue(detail(v).contains("Flutter", true))
        assertFalse(detail(v).contains("Install the test copy", true))
    }

    /** No traffic at all on a native-pinned app: don’t push a copy there either. */
    @Test fun noTrafficNativeNoCopy() {
        val v = Decrypt.verdictOf(read = 0, leak = 0, refusedApp = 0, refusedOther = 0, flutter = false, native = true, copy = false)
        assertFalse(detail(v).contains("Install the test copy", true))
    }

    /** No traffic on a needs-copy app still suggests installing and using the copy. */
    @Test fun noTrafficNeedsCopy() {
        val v = Decrypt.verdictOf(read = 0, leak = 0, refusedApp = 0, refusedOther = 0, flutter = false, native = false, copy = false)
        assertTrue(detail(v).contains("test copy", true))
    }

    /** When it worked, the verdict says so, whatever the pinning. */
    @Test fun worked() {
        val v = Decrypt.verdictOf(read = 5, leak = 1, refusedApp = 0, refusedOther = 0, flutter = false, native = true, copy = true)
        assertTrue((v["title"] as String).contains("worked", true))
    }
}
