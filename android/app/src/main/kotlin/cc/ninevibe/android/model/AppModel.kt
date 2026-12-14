package cc.ninevibe.android.model

import android.app.Application
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import cc.ninevibe.android.BuildConfig
import cc.ninevibe.android.store.Computer
import cc.ninevibe.android.store.ComputerStore
import cc.ninevibe.android.store.DeviceId
import cc.ninevibe.android.store.KeystoreSecrets
import cc.ninevibe.android.store.Secrets
import cc.ninevibe.transport.BackendClient
import cc.ninevibe.transport.PairingFlow
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext
import java.net.URI
import java.util.UUID

/** Thrown by [AppModel.pair] when the key could not be stored: nothing was added. */
class PairingStorageError : Exception("the key could not be stored")

class AppModel(app: Application) : AndroidViewModel(app) {
    private val store = ComputerStore(app.filesDir)
    private val secrets: Secrets = KeystoreSecrets(app)
    private val deviceId: String = DeviceId.get(app)
    private val prefs = app.getSharedPreferences("settings", 0)
    private val direct: DirectSupport = AndroidDirectSupport(app)

    var computers by mutableStateOf(store.load())
        private set
    /** The computer on screen, connected while it is. */
    var open by mutableStateOf<ComputerSession?>(null)
        private set

    /** The backend that turns codes and HEADs into addresses. Changeable in debug builds only (tests through `adb reverse`). */
    var backendUrl by mutableStateOf(prefs.getString("backendUrl", null)?.takeIf { BuildConfig.DEBUG } ?: DEFAULT_BACKEND)
        private set

    fun setBackend(text: String) {
        if (!BuildConfig.DEBUG) return
        val t = text.trim().trimEnd('/')
        val u = try { URI(t) } catch (_: Exception) { return }
        if (u.scheme !in setOf("http", "https") || u.host.isNullOrEmpty()) return
        backendUrl = t
        prefs.edit().putString("backendUrl", t).apply()
    }

    /**
     * Pairs with a one-time code (typed, or the QR code's link). The backend only routes: the host keys it names must
     * pass the check inside the code, else nothing is stored and nothing is sent to the computer.
     */
    suspend fun pair(code: String, name: String): Computer {
        val backend = backendUrl
        val paired = PairingFlow.pair(code, BackendClient(URI(backend)))
        val reuse = computers.firstOrNull { it.apiKeyHead == paired.apiKeyHead }
        val trimmed = name.trim()
        val computer = Computer(
            id = reuse?.id ?: UUID.randomUUID().toString(),
            name = trimmed.ifEmpty { reuse?.name ?: "" },
            serverUrl = paired.address.toString(),
            apiKeyHead = paired.apiKeyHead,
            hostX25519 = paired.hostKeys.x25519,
            hostEd25519 = paired.hostKeys.ed25519,
            backendUrl = backend,
            pendingTempKey = paired.tempKey,
            addedAt = reuse?.addedAt ?: (System.currentTimeMillis() / 1000 * 1000),
        )
        // The secret first: a failure must not leave a half-added computer. Until the computer hands over the real key,
        // what is stored is the code's 2-character tail. Once the secret is written the entry must follow, even if the
        // person leaves the screen meanwhile: else a re-paired computer would keep its old entry with the code's tail.
        withContext(NonCancellable) {
            try { withContext(Dispatchers.IO) { secrets.set(computer.secretAccount, paired.codeTail) } } catch (_: Exception) { throw PairingStorageError() }
            // A session to the old entry would carry the old key and code state.
            if (reuse != null && open?.computer?.id == reuse.id) close()
            replace(computer)
        }
        return computer
    }

    fun openComputer(c: Computer) {
        if (open?.computer?.id == c.id) { open?.connect(); return }
        open?.dispose()
        // Only the code state comes back from the session: a rename made meanwhile stays.
        val session = ComputerSession(c, secrets, deviceId, viewModelScope, onComputerChanged = { changed ->
            computers.firstOrNull { it.id == changed.id }?.let { replace(it.copy(pendingTempKey = changed.pendingTempKey)) }
        }, directSupport = direct)
        open = session
        session.connect()
    }

    fun close() {
        open?.dispose()
        open = null
    }

    fun rename(c: Computer, name: String) {
        val t = name.trim()
        replace(c.copy(name = t))
    }

    fun delete(c: Computer) {
        if (open?.computer?.id == c.id) close()
        computers = computers.filter { it.id != c.id }
        persist()
        try { secrets.remove(c.secretAccount) } catch (_: Exception) {}
    }

    fun resumed() { open?.resumed() }

    private fun replace(c: Computer) {
        computers = if (computers.any { it.id == c.id }) computers.map { if (it.id == c.id) c else it } else computers + c
        persist()
    }

    private fun persist() {
        try { store.save(computers) } catch (_: Exception) {}
    }

    override fun onCleared() {
        open?.dispose()
        open = null
    }

    companion object {
        const val DEFAULT_BACKEND = "https://9vibe.cc"
    }
}
