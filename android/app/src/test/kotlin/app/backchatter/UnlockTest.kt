package app.backchatter

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import javax.crypto.Cipher
import javax.crypto.KeyGenerator

class UnlockTest {
    /** The key store itself is only on a phone. Here: work that wasn't allowed or never began doesn't unlock. */
    @Test fun `only finished work unlocks`() {
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        assertFalse("nothing to do", Unlock.done(null))
        assertFalse("never begun", Unlock.done(c))
        c.init(Cipher.ENCRYPT_MODE, KeyGenerator.getInstance("AES").generateKey())
        assertTrue(Unlock.done(c))
        assertFalse("not twice", Unlock.done(c))
    }
}
