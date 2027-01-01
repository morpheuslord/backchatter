package app.backchatter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import javax.security.auth.x500.X500Principal

/** The pure logic for the rooted system-store install. The device behaviour is not exercised here. */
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

    @Test fun pre14InstallRemountsSystemAndDoesNotTouchApex() {
        val s = Root.installPre14("/data/data/app/files/rootca.pem", "deadbeef.0")
        assertTrue(s.contains("mount -o rw,remount /system"))
        assertTrue(s.contains("/system/etc/security/cacerts/deadbeef.0"))
        assertFalse(s.contains("tmpfs"))
        assertFalse(s.contains("nsenter"))
        assertFalse(s.contains("/apex/"))
    }

    @Test fun plus14BuildsOverlayInTmpWithoutMounting() {
        val s = Root.buildOverlay("/data/data/app/files/rootca.pem", "deadbeef.0")
        // It copies the existing apex CAs across and reports the before/after counts, but mounts nothing.
        assertTrue(s.contains("cp -f /apex/com.android.conscrypt/cacerts/* "))
        assertTrue(s.contains("BEFORE="))
        assertTrue(s.contains("AFTER="))
        assertTrue(s.contains("deadbeef.0"))
        assertFalse(s.contains("mount -t tmpfs"))
        assertFalse(s.contains("nsenter"))
    }

    @Test fun plus14MountOverlaysAndBindsIntoEveryNamespace() {
        val s = Root.mountOverlay()
        assertTrue(s.contains("mount -t tmpfs tmpfs /system/etc/security/cacerts"))
        assertTrue(s.contains("nsenter --mount=/proc/"))
        assertTrue(s.contains("--bind /system/etc/security/cacerts /apex/com.android.conscrypt/cacerts"))
    }

    @Test fun removeUndoesEachKind() {
        assertTrue(Root.removePre14("deadbeef.0").contains("rm -f '/system/etc/security/cacerts/deadbeef.0'"))
        val pass = Root.unmountPass()
        assertTrue(pass.contains("nsenter --mount=/proc/"))
        assertTrue(pass.contains("umount /apex/com.android.conscrypt/cacerts"))
        assertTrue(pass.contains("umount /system/etc/security/cacerts"))
        assertTrue(pass.contains("REMAIN="))
    }

    @Test fun goneScriptFailsWhenCertStillThere() {
        val s = Root.gone("/apex/com.android.conscrypt/cacerts", "deadbeef.0")
        assertTrue(s.contains("exit 1"))
        assertTrue(s.contains("/apex/com.android.conscrypt/cacerts/deadbeef.0"))
    }

    // ---- fault 1: unmount-until-empty decision ----

    @Test fun unmountsAgainWhileMountsRemain() {
        assertTrue(Root.keepUnmounting(remaining = 3, attempts = 1))
        assertTrue(Root.keepUnmounting(remaining = 1, attempts = 59))
    }

    @Test fun stopsUnmountingWhenNoneLeft() {
        assertFalse(Root.keepUnmounting(remaining = 0, attempts = 1))
    }

    @Test fun stopsUnmountingAtTheBoundEvenIfSomeRemain() {
        // Never loop forever: give up at the bound and let the caller report failure.
        assertFalse(Root.keepUnmounting(remaining = 2, attempts = 60, max = 60))
    }

    // ---- fault 2: CA-count comparison before mounting ----

    @Test fun mountsOnlyWhenAllExistingCasCameAcross() {
        // 140 system CAs there, overlay has 141 (theirs plus ours): safe.
        assertTrue(Root.overlayHasAllCas(existing = 140, overlay = 141))
        // Same count is fine too (our name collided with an existing file).
        assertTrue(Root.overlayHasAllCas(existing = 140, overlay = 140))
    }

    @Test fun refusesToMountWhenTheCopyFellShort() {
        // The copy failed and the overlay holds only our certificate: would break all other TLS.
        assertFalse(Root.overlayHasAllCas(existing = 140, overlay = 1))
        // Couldn't even count the existing store (-1): refuse.
        assertFalse(Root.overlayHasAllCas(existing = -1, overlay = 5))
        assertFalse(Root.overlayHasAllCas(existing = 0, overlay = 1))
    }

    // ---- fault 3: leftover-session-cleanup-at-start decision ----

    @Test fun noLeftoverWhenNothingSaved() {
        assertNull(Root.leftover(null))
        assertNull(Root.leftover("not json"))
        assertNull(Root.leftover("{\"pkg\":\"x\"}")) // incomplete: can't act on it
    }

    @Test fun leftoverReadBackForCleanup() {
        val s = Root.leftover("{\"pkg\":\"com.example\",\"until\":123,\"name\":\"deadbeef.0\",\"sdk\":34}")!!
        assertEquals("com.example", s.pkg)
        assertEquals(123L, s.until)
        assertEquals("deadbeef.0", s.name)
        assertEquals(34, s.sdk)
    }
}
