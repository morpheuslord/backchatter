package app.backchatter

import android.hardware.biometrics.BiometricManager.Authenticators.BIOMETRIC_STRONG
import android.hardware.biometrics.BiometricManager.Authenticators.DEVICE_CREDENTIAL
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Log
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey

/**
 * The phone's key store holds a key that works once after each fingerprint or PIN, and not without one. Unlocking asks
 * for a piece of work with it, so Backchatter doesn't have to take the prompt's word. The key protects no data: a
 * recording goes on while the app is locked, and the database has a key of its own.
 */
object Unlock {
    const val WHO = BIOMETRIC_STRONG or DEVICE_CREDENTIAL
    private const val NAME = "backchatter-unlock"
    private const val STORE = "AndroidKeyStore"

    /** Work that waits for the owner. Null when this phone's key store can't do it: then the prompt alone has to do, or
     *  the owner would be locked out of their own records. */
    fun begin(): Cipher? = if (failed >= 2) null else runCatching { cipher() }
        // The screen lock was taken off and set again, or a finger was added: Android ends the old key for good.
        .recoverCatching { forget(); cipher() }
        .onFailure { Log.w("Backchatter", "The key store can’t confirm the unlock", it) }.getOrNull()

    /** How often in a row Android let the owner in and the key store then refused its work. */
    @Volatile var failed = 0; private set

    /** Whether the owner is in, after Android accepted the finger or the PIN. The first time the key store refuses, the next
     *  try gets a fresh key. The second time, the prompt alone has to do from then on, so a faulty key store can't lock
     *  the owner out. */
    fun accept(asked: Boolean, c: Cipher?): Boolean {
        val ok = !asked || done(c)
        if (ok) { if (asked) failed = 0 } else refused()
        return ok
    }
    /** Android's prompt couldn't work with the key at all. */
    fun refused() { failed++; forget() }

    /** True when the key store really did the work. It refuses unless the owner was there just now. */
    fun done(c: Cipher?): Boolean = c != null && runCatching { c.doFinal(ByteArray(16)).size > 16 }.getOrDefault(false)

    fun forget() { runCatching { KeyStore.getInstance(STORE).run { load(null); deleteEntry(NAME) } } }

    private fun cipher() = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key()) }

    private fun key(): SecretKey = KeyStore.getInstance(STORE).run { load(null); getKey(NAME, null) as SecretKey? }
        ?: KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, STORE).run {
            init(
                KeyGenParameterSpec.Builder(NAME, KeyProperties.PURPOSE_ENCRYPT).setKeySize(256)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setUserAuthenticationRequired(true)
                    .setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG or KeyProperties.AUTH_DEVICE_CREDENTIAL)
                    .build()
            )
            generateKey()
        }
}
