package app.backchatter

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Before touching an installed clone, Backchatter must be sure it's ours: signed with the on-phone test key AND the
 * app Android hands the data authority to. Either one failing means an imposter took the name or authority first.
 */
class CloneIdentityTest {
    private val clone = "com.example.app.bcclone"

    @Test fun oursWhenBothMatch() = assertTrue(Clone.mine(true, clone, clone))

    @Test fun notOursWhenNotSignedWithTestKey() = assertFalse(Clone.mine(false, clone, clone))

    @Test fun notOursWhenAuthorityOwnedByAnother() = assertFalse(Clone.mine(true, "com.evil.squatter", clone))

    @Test fun notOursWhenNoProviderResolves() = assertFalse(Clone.mine(true, null, clone))

    @Test fun notOursWhenBothWrong() = assertFalse(Clone.mine(false, "com.evil.squatter", clone))
}
