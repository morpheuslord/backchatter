package app.backchatter

import org.junit.Assert.assertEquals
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
    }

    @Test fun nativeBlocks() {
        assertEquals(emptyList<String>(), Accept.blocks(listOf(apk("classes.dex", "res/layout/x.xml"))))
        assertTrue(Accept.blocks(listOf(apk("lib/arm64-v8a/libflutter.so"))).first().contains("Flutter"))
        assertTrue(Accept.blocks(listOf(apk("lib/arm64-v8a/libpairipcore.so"))).first().contains("signature"))
        // One reason per kind, even across split files and both React Native libraries.
        val rn = Accept.blocks(listOf(apk("lib/x/libhermes.so"), apk("lib/x/libreactnativejni.so")))
        assertEquals(1, rn.size); assertTrue(rn.first().contains("React Native"))
        // A file that isn't a zip is skipped, not a crash.
        assertEquals(emptyList<String>(), Accept.blocks(listOf(File.createTempFile("bad", ".apk").apply { writeText("not a zip"); deleteOnExit() })))
    }
}
