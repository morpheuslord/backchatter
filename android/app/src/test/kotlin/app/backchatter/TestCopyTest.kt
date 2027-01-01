package app.backchatter

import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class TestCopyTest {
    @get:Rule val tmp = TemporaryFolder()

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
}
