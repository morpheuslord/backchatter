package app.backchatter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.file.Files
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/** A saved archive comes back from a file anyone may have changed, so nothing in it may land outside the folder. */
class CloneDataTest {
    private fun zip(vararg names: String) = ByteArrayOutputStream().also { o ->
        ZipOutputStream(o).use { z -> names.forEach { z.putNextEntry(ZipEntry(it)); z.write("x".toByteArray()); z.closeEntry() } }
    }.toByteArray()

    private fun inside(work: (File, File) -> Unit) {
        val top = Files.createTempDirectory("clone").toFile()
        try { work(top, File(top, "data").apply { mkdirs() }) } finally { top.deleteRecursively() }
    }

    @Test fun namesThatClimbOutAreLeftOut() = inside { top, dir ->
        val n = CloneData.unpack(zip("../out.txt", "a/../../out.txt", "/out.txt", "../data-evil/out.txt", "files/kept.txt"), dir)
        assertEquals(1, n)
        assertEquals(listOf("data/files/kept.txt"), top.walk().filter { it.isFile }.map { it.relativeTo(top).path }.toList())
    }

    @Test fun aLinkInTheFolderIsNotFollowedOut() = inside { top, dir ->
        val other = File(top, "other").apply { mkdirs() }
        Files.createSymbolicLink(File(dir, "link").toPath(), other.toPath())
        assertEquals(1, CloneData.unpack(zip("link/out.txt", "kept.txt"), dir))
        assertFalse(File(other, "out.txt").exists())
    }

    @Test fun whatWasPackedComesBack() = inside { top, dir ->
        File(dir, "files/a").mkdirs(); File(dir, "files/a/b.txt").writeText("hello")
        val back = File(top, "back")
        assertEquals(1, CloneData.unpack(CloneData.pack(dir), back))
        assertEquals("hello", File(back, "files/a/b.txt").readText())
    }
}
