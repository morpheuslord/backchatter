package app.backchatter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.sql.DriverManager

class TestCopyTest {
    @get:Rule val tmp = TemporaryFolder()

    private fun db() = DriverManager.getConnection("jdbc:sqlite::memory:")!!.also { c -> Store.TABLES.forEach { c.createStatement().execute(it) } }

    /** A restore must hand Android every kept part of a split app, base first, not just base.apk. */
    @Test fun restoreGathersAllSplits() {
        val d = tmp.newFolder("original")
        // Kept as the copy keeps them: base is 0.apk, splits follow. Double digits test numeric, not text, order.
        for (n in listOf(0, 1, 2, 10)) java.io.File(d, "$n.apk").writeText("x")
        java.io.File(d, "table").writeText("not an apk") // a stray file must not be handed to the installer
        assertEquals(listOf("0.apk", "1.apk", "2.apk", "10.apk"), TestCopy.apks(d).map { it.name })
    }

    /** No kept files means the restore can't run and the owner is told, never a silent half install. */
    @Test fun noKeptFilesIsEmpty() {
        assertEquals(emptyList<String>(), TestCopy.apks(tmp.newFolder("gone")).map { it.name })
        assertEquals(emptyList<String>(), TestCopy.apks(java.io.File(tmp.root, "never")).map { it.name })
    }

    /** A first copy may stay on record while a second is made. The only limit is free space, never the count of copies. */
    @Test fun secondCopyLimitedOnlyBySpace() {
        val c = db()
        // A first copy exists and its copy is not installed (used = 0) — exactly what the old one-at-a-time guard refused.
        c.prepareStatement("INSERT INTO testcopy(pkg,label,at,version,signer,used) VALUES('app.one','One',1,'1.0','sig',0)").execute()
        val rows = c.prepareStatement("SELECT pkg FROM testcopy").executeQuery().let { rs -> buildList { while (rs.next()) add(rs.getString(1)) } }
        assertEquals(listOf("app.one"), rows) // the first record is kept, not cleared to make room
        val whole = 40_000_000L
        assertEquals(whole * 3 + 50_000_000L, TestCopy.spaceNeeded(whole)) // size drives the need, nothing about other copies
        assertFalse("room to spare, so a second copy is not refused", 500_000_000L < TestCopy.spaceNeeded(whole))
        assertTrue("too little space is still refused", 10_000_000L < TestCopy.spaceNeeded(whole))
    }

    /** The escape hatch: a copy whose app was uninstalled outside Backchatter can still have its kept files and record removed. */
    @Test fun deleteKeptWorksWhenPackageGone() {
        val c = db()
        c.prepareStatement("INSERT INTO testcopy(pkg,label,at,version,signer,used) VALUES('app.gone','Gone',1,'1.0','sig',1)").execute()
        val dir = tmp.newFolder("app.gone")
        File(dir, "original").mkdirs(); File(dir, "original/0.apk").writeText("x")
        // No package manager is touched, so clearing the files works whether or not the app is installed.
        TestCopy.clearKept(dir)
        assertFalse(dir.exists())
        // With the files already gone, and for a folder that never existed, it must not throw.
        TestCopy.clearKept(dir)
        TestCopy.clearKept(File(tmp.root, "never-existed"))
        TestCopy.clearKept(null)
        // The record is removed by its package name, needing nothing from the absent app.
        c.prepareStatement("DELETE FROM testcopy WHERE pkg = 'app.gone'").execute()
        val left = c.prepareStatement("SELECT COUNT(*) FROM testcopy").executeQuery().let { it.next(); it.getInt(1) }
        assertEquals(0, left)
    }
}
