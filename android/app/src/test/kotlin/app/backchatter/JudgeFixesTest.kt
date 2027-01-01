package app.backchatter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

class JudgeFixesTest {
    @get:Rule val tmp = TemporaryFolder()

    // ---- whole-word private-term matching ----

    @Test fun wholeWord() {
        // The bug: "crypto" matched the puzzle game "Cryptogram".
        assertFalse(Readable.wordMatch("cryptogram"))
        assertFalse(Readable.wordMatch("com.crypt.gram.puzz"))
        assertFalse(Readable.wordMatch("Cryptogram puzzles"))
        // "wise" used to match "otherwise".
        assertFalse(Readable.wordMatch("otherwise notes"))
        // Real terms still match as whole words.
        assertTrue(Readable.wordMatch("crypto"))
        assertTrue(Readable.wordMatch("Crypto wallet"))
        assertTrue(Readable.wordMatch("Bank of America"))
        assertTrue(Readable.wordMatch("com.paypal.android.p2pmobile"))
        assertTrue(Readable.wordMatch("1Password"))
        // Genuine prefixes keep their longer forms.
        assertTrue(Readable.wordMatch("Passwords"))
        assertTrue(Readable.wordMatch("Pharmacy"))
        assertTrue(Readable.wordMatch("Diabetes tracker"))
        assertTrue(Readable.wordMatch("Pregnancy week by week"))
    }

    // ---- base-apk manifest reading ----

    /** A tiny binary manifest with one `<application>` attribute whose resource id is [attrId] and value [value]. */
    private fun manifest(value: Int, attrId: Int = 0x01010527): ByteArray {
        val b = ByteBuffer.allocate(84).order(ByteOrder.LITTLE_ENDIAN)
        fun s(v: Int) = b.putShort(v.toShort())
        s(0x0003); s(8); b.putInt(84)                                   // XML root
        s(0x0001); s(8); b.putInt(8)                                    // empty string pool
        s(0x0180); s(8); b.putInt(12); b.putInt(attrId)                 // resource id map, ids[0]=attrId
        s(0x0102); s(16); b.putInt(56); b.putInt(0); b.putInt(-1)       // start tag header
        b.putInt(-1); b.putInt(-1); s(20); s(20); s(1); s(0); s(0); s(0) // attrExt
        b.putInt(-1); b.putInt(0); b.putInt(-1); s(8); b.put(0.toByte()); b.put(1.toByte()); b.putInt(value) // one REF attribute, name index 0
        return b.array()
    }

    @Test fun readsConfigId() {
        assertEquals(0x7f0e0001, Trust.networkSecurityConfigId(manifest(0x7f0e0001)))
        // An app that names no network security config, and a different attribute, both give 0.
        assertEquals(0, Trust.networkSecurityConfigId(manifest(0x7f0e0001, attrId = 0x01010000)))
        // Hostile or truncated bytes never crash.
        assertEquals(0, Trust.networkSecurityConfigId(ByteArray(3)))
        assertEquals(0, Trust.networkSecurityConfigId(ByteArray(0)))
        assertEquals(0, Trust.networkSecurityConfigId(manifest(0x7f0e0001).copyOf(40)))
    }

    @Test fun readsFromBaseApk() {
        val base = apk(tmp.newFile("base.apk"), manifest(0x7f0e0002))
        // A split apk carries no network security config, so it must not stand in for the base.
        val split = apk(tmp.newFile("split_config.apk"), null)
        assertEquals(0x7f0e0002, Trust.configId(base.path))
        assertEquals(0, Trust.configId(split.path))
        assertEquals(0, Trust.configId(File(tmp.root, "missing.apk").path))
    }

    private fun apk(f: File, manifest: ByteArray?): File {
        ZipOutputStream(f.outputStream()).use { z ->
            z.putNextEntry(ZipEntry("classes.dex")); z.write(ByteArray(4)); z.closeEntry()
            if (manifest != null) { z.putNextEntry(ZipEntry("AndroidManifest.xml")); z.write(manifest); z.closeEntry() }
        }
        return f
    }
}
