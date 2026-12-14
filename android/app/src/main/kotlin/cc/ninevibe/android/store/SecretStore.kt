package cc.ninevibe.android.store

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Device secrets (the TAIL of each computer's key). */
interface Secrets {
    fun get(account: String): String?
    fun set(account: String, value: String)
    fun remove(account: String)
}

/**
 * Values sealed with AES-GCM under a key in the Android Keystore, which never leaves it (hardware-backed where the
 * phone has it). The sealed bytes sit in private preferences; without the Keystore key they are useless, and backup is
 * off for the app. A value is never logged.
 */
class KeystoreSecrets(context: Context) : Secrets {
    private val prefs = context.getSharedPreferences("secrets", Context.MODE_PRIVATE)

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(
            KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
        )
        return gen.generateKey()
    }

    @Synchronized override fun get(account: String): String? {
        val sealed = prefs.getString(account, null) ?: return null
        val raw = Base64.decode(sealed, Base64.NO_WRAP)
        if (raw.size <= IV_BYTES) return null
        val cipher = Cipher.getInstance(TRANSFORM)
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, raw, 0, IV_BYTES))
        cipher.updateAAD(account.toByteArray())
        return String(cipher.doFinal(raw, IV_BYTES, raw.size - IV_BYTES), Charsets.UTF_8)
    }

    @Synchronized override fun set(account: String, value: String) {
        val cipher = Cipher.getInstance(TRANSFORM)
        cipher.init(Cipher.ENCRYPT_MODE, key())       // the Keystore picks the IV
        cipher.updateAAD(account.toByteArray())
        val ct = cipher.doFinal(value.toByteArray(Charsets.UTF_8))
        val iv = cipher.iv
        check(iv.size == IV_BYTES)
        // commit, not apply: the caller goes on only once the key is on disk (a lost key cannot be asked for again).
        check(prefs.edit().putString(account, Base64.encodeToString(iv + ct, Base64.NO_WRAP)).commit()) { "secret not saved" }
    }

    @Synchronized override fun remove(account: String) {
        prefs.edit().remove(account).commit()
    }

    private companion object {
        const val ALIAS = "9vibe.secrets.v1"
        const val TRANSFORM = "AES/GCM/NoPadding"
        const val IV_BYTES = 12
    }
}
