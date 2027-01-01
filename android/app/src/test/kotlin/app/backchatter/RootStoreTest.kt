package app.backchatter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import javax.security.auth.x500.X500Principal

/** The pure path logic for the rooted system-store install. The device behaviour is not exercised here. */
class RootStoreTest {
    private val pre14 = 33   // Android 13
    private val plus14 = 34  // Android 14 (UPSIDE_DOWN_CAKE)

    @Test fun storeMovedIntoApexOnFourteen() {
        assertEquals("/system/etc/security/cacerts", Root.dir(pre14))
        assertEquals("/apex/com.android.conscrypt/cacerts", Root.dir(plus14))
    }

    @Test fun fileNameIsEightHexDigitsThenZero() {
        val name = Root.fileName(X500Principal("CN=Backchatter,O=Backchatter"))
        assertTrue(name, Regex("[0-9a-f]{8}\\.0").matches(name))
    }

    @Test fun hashIsStableAndTellsNamesApart() {
        val a = Root.hashName(X500Principal("CN=Backchatter,O=Backchatter"))
        val b = Root.hashName(X500Principal("CN=Backchatter,O=Backchatter"))
        val c = Root.hashName(X500Principal("CN=Something else"))
        assertEquals(a, b)
        assertNotEquals(a, c)
    }

    @Test fun pre14ScriptRemountsSystemAndDoesNotTouchApex() {
        val s = Root.installScript(pre14, "/data/data/app/files/rootca.pem", "deadbeef.0")
        assertTrue(s.contains("mount -o rw,remount /system"))
        assertTrue(s.contains("/system/etc/security/cacerts/deadbeef.0"))
        assertFalse(s.contains("tmpfs"))
        assertFalse(s.contains("nsenter"))
        assertFalse(s.contains("/apex/"))
    }

    @Test fun plus14ScriptOverlaysAndBindsIntoEveryNamespace() {
        val s = Root.installScript(plus14, "/data/data/app/files/rootca.pem", "deadbeef.0")
        assertTrue(s.contains("mount -t tmpfs tmpfs /system/etc/security/cacerts"))
        // The overlay is bound over the apex dir in each process's mount namespace.
        assertTrue(s.contains("nsenter --mount=/proc/"))
        assertTrue(s.contains("--bind /system/etc/security/cacerts /apex/com.android.conscrypt/cacerts"))
        assertTrue(s.contains("deadbeef.0"))
    }

    @Test fun removeUndoesEachKind() {
        val pre = Root.removeScript(pre14, "deadbeef.0")
        assertTrue(pre.contains("rm -f '/system/etc/security/cacerts/deadbeef.0'"))
        assertFalse(pre.contains("nsenter"))
        val plus = Root.removeScript(plus14, "deadbeef.0")
        assertTrue(plus.contains("umount /apex/com.android.conscrypt/cacerts"))
        assertTrue(plus.contains("umount /system/etc/security/cacerts"))
    }
}
