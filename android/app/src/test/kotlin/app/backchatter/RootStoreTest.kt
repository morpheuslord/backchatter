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

    @Test fun mountsOnlyWhenExactlyOurCertWasAdded() {
        // 140 system CAs there, overlay has 141 (all theirs plus ours, nothing lost): safe.
        assertTrue(Root.overlayHasAllCas(existing = 140, overlay = 141))
    }

    @Test fun refusesWhenTheCopyFellShort() {
        // The copy failed and the overlay holds only our certificate: would break all other TLS.
        assertFalse(Root.overlayHasAllCas(existing = 140, overlay = 1))
        // Couldn't even count the existing store (-1): refuse.
        assertFalse(Root.overlayHasAllCas(existing = -1, overlay = 5))
        assertFalse(Root.overlayHasAllCas(existing = 0, overlay = 1))
    }

    @Test fun refusesWhenAStoreCaWasDroppedButOursWasAdded() {
        // Lost one real CA (140 -> 139) and gained ours: AFTER == BEFORE, which must no longer pass.
        assertFalse(Root.overlayHasAllCas(existing = 140, overlay = 140))
        // More than one extra is also wrong: something unexpected is in the overlay.
        assertFalse(Root.overlayHasAllCas(existing = 140, overlay = 142))
    }

    // ---- foreign-mount-present decision (refuse when a module already mounts the store) ----

    @Test fun refusesWhenAForeignMountIsPresent() {
        assertTrue(Root.foreignMountPresent("FOREIGN=1"))
        assertTrue(Root.foreignMountPresent("FOREIGN=2"))
    }

    @Test fun proceedsWhenNoForeignMount() {
        assertFalse(Root.foreignMountPresent("FOREIGN=0"))
        assertFalse(Root.foreignMountPresent("garbage")) // unreadable output: num() -> -1, not present
    }

    @Test fun foreignScanLooksAtBothStoreFolders() {
        val s = Root.foreignScan()
        assertTrue(s.contains(" /system/etc/security/cacerts "))
        assertTrue(s.contains(" /apex/com.android.conscrypt/cacerts "))
        assertTrue(s.contains("FOREIGN="))
    }

    // ---- start(): take out our own session before scanning, so our mounts aren't mistaken for a module's ----

    @Test fun scanWhenNoSessionOfOursWasRunning() {
        // Nothing of ours to remove first: go straight on to the foreign scan.
        assertTrue(Root.clearedOwnSession(null))
    }

    @Test fun scanAfterOurSessionWasConfirmedRemoved() {
        // Our session came out cleanly; its mounts are gone, so the scan below can trust a foreign count.
        assertTrue(Root.clearedOwnSession(true to ""))
    }

    @Test fun stopWhenOurSessionCouldNotBeConfirmedRemoved() {
        // A leftover mount of ours that isn't confirmed gone would look foreign: stop, don't scan or install.
        assertFalse(Root.clearedOwnSession(false to "The certificate is still in the store."))
    }

    // ---- start(): stop when the foreign scan itself failed, rather than install blind ----

    @Test fun goesOnWhenTheScanRan() {
        assertTrue(Root.scanSucceeded(true to "FOREIGN=0"))
        assertTrue(Root.scanSucceeded(true to "FOREIGN=1"))
    }

    @Test fun stopsWhenTheScanDidNotRun() {
        // su refused or timed out: whose mounts are present is unknown, so don't fall through to install/remove.
        assertFalse(Root.scanSucceeded(false to "This phone isn’t rooted"))
        assertFalse(Root.scanSucceeded(false to "The root step took too long and was stopped."))
    }

    // ---- resume-skip-when-live decision ----

    @Test fun resumeSkipsCleanupWhenASessionIsLive() {
        val saved = "{\"pkg\":\"com.example\",\"until\":123,\"name\":\"deadbeef.0\",\"sdk\":34}"
        // A session live in this process owns the saved record: don't clean it up.
        assertNull(Root.resumeLeftover(live = true, saved = saved))
    }

    @Test fun resumeCleansUpLeftoverFromAKilledProcess() {
        val saved = "{\"pkg\":\"com.example\",\"until\":123,\"name\":\"deadbeef.0\",\"sdk\":34}"
        val s = Root.resumeLeftover(live = false, saved = saved)!!
        assertEquals("deadbeef.0", s.name)
        // Nothing saved and nothing live: nothing to do.
        assertNull(Root.resumeLeftover(live = false, saved = null))
    }

    // ---- fault 3: leftover-session-cleanup-at-start decision ----

    @Test fun noLeftoverWhenNothingSaved() {
        assertNull(Root.leftover(null))
        assertNull(Root.leftover("not json"))
        assertNull(Root.leftover("{\"pkg\":\"x\"}")) // incomplete: can't act on it
    }

    @Test fun leftoverReadBackForCleanup() {
        val s = Root.leftover("{\"pkg\":\"com.example\",\"until\":123,\"name\":\"deadbeef.0\",\"sdk\":34,\"boot\":7}")!!
        assertEquals("com.example", s.pkg)
        assertEquals(123L, s.until)
        assertEquals("deadbeef.0", s.name)
        assertEquals(34, s.sdk)
        assertEquals(7, s.boot)
    }

    @Test fun leftoverWithoutBootFieldReadsAsUnknown() {
        // A record saved before boot tracking still reads back, with an unknown (-1) boot count.
        val s = Root.leftover("{\"pkg\":\"x\",\"until\":1,\"name\":\"a.0\",\"sdk\":34}")!!
        assertEquals(-1, s.boot)
    }

    // ---- fault 2: boot-count resume decision ----

    @Test fun resumeRemovesOnFourteenOnlyWhenSameBoot() {
        // Same boot: our tmpfs/bind mounts may still be live, so remove them.
        assertTrue(Root.resumeShouldRemove(sdk = plus14, savedBoot = 9, currentBoot = 9))
        // Boot changed: our mounts are gone; don't touch anything that appeared since.
        assertFalse(Root.resumeShouldRemove(sdk = plus14, savedBoot = 8, currentBoot = 9))
        // Unknown boot (unreadable): don't risk tearing down a foreign mount.
        assertFalse(Root.resumeShouldRemove(sdk = plus14, savedBoot = -1, currentBoot = 9))
        assertFalse(Root.resumeShouldRemove(sdk = plus14, savedBoot = 9, currentBoot = -1))
        assertFalse(Root.resumeShouldRemove(sdk = plus14, savedBoot = -1, currentBoot = -1))
    }

    @Test fun resumeAlwaysRemovesOnTwelveThirteen() {
        // Pre-14 the cert is a real /system file that survives reboot, so delete it regardless of boot count.
        assertTrue(Root.resumeShouldRemove(sdk = pre14, savedBoot = 1, currentBoot = 2))
        assertTrue(Root.resumeShouldRemove(sdk = pre14, savedBoot = -1, currentBoot = -1))
    }
}
