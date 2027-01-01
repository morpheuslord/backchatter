package app.backchatter

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/** Detecting Play-protected apps (PairIP) in all their forms, without false-positives on ordinary apps. */
class PlayGuardTest {
    private fun apk(entries: Map<String, ByteArray>): File {
        val f = File.createTempFile("app", ".apk"); f.deleteOnExit()
        ZipOutputStream(f.outputStream()).use { z -> entries.forEach { (n, b) -> z.putNextEntry(ZipEntry(n)); z.write(b); z.closeEntry() } }
        return f
    }
    // A binary manifest keeps ASCII class names as UTF-16LE (each char followed by a null).
    private fun utf16(s: String) = s.flatMap { listOf(it.code.toByte(), 0.toByte()) }.toByteArray()

    @Test fun soForm() {
        val f = apk(mapOf("classes.dex" to ByteArray(16), "lib/arm64-v8a/libpairipcore.so" to ByteArray(4)))
        assertTrue("pairip" in Inside.look(listOf(f)).marks)
        assertTrue(Accept.playGuarded(listOf(f))); f.delete()
    }

    @Test fun classForm() {
        // The pairip classes are in dex, with no libpairipcore.so.
        val f = apk(mapOf("classes.dex" to ("x".repeat(200) + "Lcom/pairip/VMRunner;").toByteArray()))
        assertTrue("pairip" in Inside.look(listOf(f)).marks); f.delete()
    }

    @Test fun manifestOnlyForm() {
        // The licence-check-only form: no .so, no pairip in dex, the wrapper named only in the manifest.
        val manifest = ByteArray(40) + utf16("com.pairip.licensecheck.LicenseActivity") + ByteArray(20)
        val f = apk(mapOf("AndroidManifest.xml" to manifest, "classes.dex" to ByteArray(256), "lib/arm64-v8a/libfoo.so" to ByteArray(4)))
        assertTrue("pairip" in Inside.look(listOf(f)).marks)
        assertTrue(Accept.playGuarded(listOf(f)))
        assertTrue(Inside.guarded(manifest))
        assertTrue(Inside.guarded("uses com.pairip.application.Application".toByteArray())) // plain UTF-8 form
        f.delete()
    }

    @Test fun ordinaryApp() {
        val manifest = ByteArray(40) + utf16("com.example.game.MainActivity") + ByteArray(20)
        val f = apk(mapOf("AndroidManifest.xml" to manifest, "classes.dex" to "Lcom/example/game/Main;".toByteArray(), "lib/arm64-v8a/libflutter.so" to ByteArray(4)))
        val marks = Inside.look(listOf(f)).marks
        assertFalse("pairip" in marks)   // not Play-protected
        assertTrue("flutter" in marks)   // other detection still works
        assertFalse(Accept.playGuarded(listOf(f)))
        assertFalse(Inside.guarded(manifest))
        f.delete()
    }
}
