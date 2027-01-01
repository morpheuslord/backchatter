package app.backchatter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

class AcceptTest {
    private fun apk(vararg names: String): File {
        val f = File.createTempFile("app", ".apk"); f.deleteOnExit()
        ZipOutputStream(f.outputStream()).use { z -> for (n in names) { z.putNextEntry(ZipEntry(n)); z.write(ByteArray(8)); z.closeEntry() } }
        return f
    }

    @Test fun buckets() {
        // never and yes pass straight through, whatever the files hold.
        assertEquals("never", Accept.decide("never", "Bank apps", emptyList()).bucket)
        assertEquals("yes", Accept.decide("yes", "Browsers accept your certificate", emptyList()).bucket)
        Accept.decide("yes", "Browsers accept your certificate", listOf("ignored")).let { assertEquals("yes", it.bucket) }
        // a plain refusal with nothing in native code is fixable with a copy.
        Accept.decide("no", "only trusts Android’s own certificates", emptyList()).let { assertEquals("copy", it.bucket); assertEquals(Accept.COPY, it.reason) }
        // a native blocker makes it a lost cause, and its reason leads.
        Accept.decide("no", "x", listOf("Built with Flutter, which ignores the certificates you add")).let {
            assertEquals("no", it.bucket); assertTrue(it.reason.contains("Flutter"))
        }
        // Unity refuses now but a copy may open it: needs copy, with its own reason.
        Accept.decide("no", "x", emptyList(), unity = true).let { assertEquals("copy", it.bucket); assertEquals(Accept.UNITY, it.reason) }
        // A hard blocker still wins over Unity.
        assertEquals("no", Accept.decide("no", "x", listOf("Built with Flutter, which ignores the certificates you add"), unity = true).bucket)
    }

    @Test fun nativeBlocks() {
        assertEquals(emptyList<String>(), Accept.blocks(listOf(apk("classes.dex", "res/layout/x.xml"))))
        // Only Flutter (and native anti-tamper) is a hard blocker.
        assertTrue(Accept.blocks(listOf(apk("lib/arm64-v8a/libflutter.so"))).first().contains("Flutter"))
        assertTrue(Accept.blocks(listOf(apk("lib/arm64-v8a/libpairipcore.so"))).first().contains("signature"))
        // React Native is NOT a blocker: its OkHttp honours the config, so a copy opens it.
        assertEquals(emptyList<String>(), Accept.blocks(listOf(apk("lib/x/libhermes.so"), apk("lib/x/libreactnativejni.so"))))
        assertFalse(Accept.unity(listOf(apk("lib/x/libreactnativejni.so"))))
        // Unity is not a blocker either, but is flagged for a per-app check.
        assertEquals(emptyList<String>(), Accept.blocks(listOf(apk("lib/arm64-v8a/libil2cpp.so"))))
        assertTrue(Accept.unity(listOf(apk("lib/arm64-v8a/libil2cpp.so"))))
        assertFalse(Accept.unity(listOf(apk("lib/arm64-v8a/libflutter.so"))))
        // A file that isn't a zip is skipped, not a crash.
        assertEquals(emptyList<String>(), Accept.blocks(listOf(File.createTempFile("bad", ".apk").apply { writeText("not a zip"); deleteOnExit() })))
    }
}
