package cc.ninevibe.android.store

import cc.ninevibe.transport.auth.AuthSecretStorage

/** The account's tokens and the install's cloud proof key live in the same Keystore-sealed store as the computers' tails. */
class SecretsAuthStorage(private val secrets: Secrets) : AuthSecretStorage {
    override fun get(account: String): String? = secrets.get(account)
    override fun set(account: String, value: String) = secrets.set(account, value)
    override fun remove(account: String) = secrets.remove(account)
}
