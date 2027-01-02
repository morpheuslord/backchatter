package app.backchatter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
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

    @Test fun `a faulty key store can't lock the owner out for good`() {
        assertFalse(Unlock.accept(true, null)); assertEquals(1, Unlock.failed)
        // It worked with the fresh key, so the count starts again.
        val good = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, KeyGenerator.getInstance("AES").generateKey()) }
        assertTrue(Unlock.accept(true, good)); assertEquals(0, Unlock.failed)
        assertFalse(Unlock.accept(true, null)); assertFalse(Unlock.accept(true, null))
        assertNull("no key is asked for any more", Unlock.begin())
        assertTrue("the prompt alone lets them in", Unlock.accept(false, null))
    }
}
