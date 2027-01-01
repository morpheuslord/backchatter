package app.backchatter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/** The rules that rename a clone so it installs beside the original, and the data archive's round trip. */
class CloneRenameTest {
    @get:Rule val tmp = TemporaryFolder()
    private val old = "com.maker.app"
    private val new = Remake.clonePackage(old)

    @Test fun clonePackageAddsOneSuffix() {
        assertEquals("com.maker.app.bcclone", new)
        // A clone of a clone would still be valid, but the flow refuses it elsewhere.
        assertTrue(new.startsWith(old))
    }

    @Test fun packageAttributeBecomesTheClone() {
        assertEquals(new, Remake.newValue("manifest", android = false, attr = "package", value = old, old, new))
        assertNull(Remake.newValue("manifest", android = false, attr = "versionName", value = "1.0", old, new))
    }

    @Test fun relativeComponentNamesBecomeAbsoluteToTheOldCode() {
        // The code package doesn't change, so a relative name must point back at it.
        assertEquals("com.maker.app.MainActivity", Remake.newValue("activity", true, "name", ".MainActivity", old, new))
        assertEquals("com.maker.app.Service", Remake.newValue("service", true, "name", "Service", old, new))
        // Already absolute, under the old code: left as it is.
        assertNull(Remake.newValue("activity", true, "name", "com.maker.app.Deep.Act", old, new))
        assertNull(Remake.newValue("activity", true, "name", "io.flutter.embedding.android.FlutterActivity", old, new))
    }

    @Test fun customPermissionsRenameButAndroidOnesDoNot() {
        assertEquals("com.maker.app.bcclone.permission.C2D", Remake.newValue("permission", true, "name", "com.maker.app.permission.C2D", old, new))
        assertEquals("com.maker.app.bcclone.permission.C2D", Remake.newValue("uses-permission", true, "name", "com.maker.app.permission.C2D", old, new))
        assertNull(Remake.newValue("uses-permission", true, "name", "android.permission.INTERNET", old, new))
        assertEquals(new, Remake.newValue("activity", true, "permission", old, old, new))
    }

    @Test fun everyAuthorityBecomesUnique() {
        // Prefixed by the old package: prefix swapped. Not prefixed: clone suffix added. Both differ from the original.
        assertEquals("com.maker.app.bcclone.fileprovider", Remake.authorities("com.maker.app.fileprovider", old, new))
        assertEquals("com.other.auth.bcclone", Remake.authorities("com.other.auth", old, new))
        val two = Remake.newValue("provider", true, "authorities", "com.maker.app.fp;com.other.x", old, new)
        assertEquals("com.maker.app.bcclone.fp;com.other.x.bcclone", two)
    }

    @Test fun cloneDataPacksListsAndRestores() {
        val src = tmp.newFolder("data")
        File(src, "shared_prefs").mkdirs()
        File(src, "shared_prefs/app.xml").writeText("<map><int name=\"runs\" value=\"3\"/></map>")
        File(src, "files").mkdirs()
        File(src, "files/token.bin").writeBytes(ByteArray(5000) { (it % 251).toByte() })

        val archive = CloneData.pack(src)
        val items = CloneData.list(archive).associate { it.path to it.size }
        assertEquals(setOf("shared_prefs/app.xml", "files/token.bin"), items.keys)
        assertEquals(5000L, items["files/token.bin"])

        val dest = tmp.newFolder("restored")
        val n = CloneData.unpack(archive, dest)
        assertEquals(2, n)
        assertEquals("<map><int name=\"runs\" value=\"3\"/></map>", File(dest, "shared_prefs/app.xml").readText())
        assertEquals(5000, File(dest, "files/token.bin").readBytes().size)
    }

    @Test fun cloneDataRefusesPathsThatClimbOut() {
        // A hostile archive must never write outside the clone's own folder.
        val bytes = java.io.ByteArrayOutputStream().also { o ->
            java.util.zip.ZipOutputStream(o).use { z ->
                z.putNextEntry(java.util.zip.ZipEntry("../escape.txt")); z.write("no".toByteArray()); z.closeEntry()
                z.putNextEntry(java.util.zip.ZipEntry("ok.txt")); z.write("yes".toByteArray()); z.closeEntry()
            }
        }.toByteArray()
        val dest = tmp.newFolder("guard")
        val n = CloneData.unpack(bytes, dest)
        assertEquals(1, n)
        assertTrue(File(dest, "ok.txt").exists())
        assertTrue("nothing may be written above the folder", !File(dest.parentFile, "escape.txt").exists())
    }
}
