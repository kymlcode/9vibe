package cc.ninevibe.android.model

import cc.ninevibe.android.store.Computer
import cc.ninevibe.transport.Credentials
import cc.ninevibe.transport.auth.AuthLinkedHost
import cc.ninevibe.transport.auth.CloudConnectMint
import cc.ninevibe.transport.auth.AuthUser

/** The backend named another computer or other host keys than the ones pinned on this phone: the dial is refused. */
class CloudKeysChangedException : Exception("the backend named other keys than the ones pinned for this computer")

/** The decisions of Cloud Connect that need no phone: which linked computers to dial, in which order, and when the account counts as paired. */
object AccountRules {
    /** Linked computers that passed the first-phone QR gate and may be reached without a scan. */
    fun connectable(hosts: List<AuthLinkedHost>): List<AuthLinkedHost> = hosts.filter { it.isAutoConnectEnabled }

    /** The connectable computers this phone has no entry for. */
    fun unpaired(hosts: List<AuthLinkedHost>, computers: List<Computer>): List<AuthLinkedHost> {
        val heads = computers.map { it.apiKeyHead }.toSet()
        return connectable(hosts).filter { it.apiKeyHead !in heads }
    }

    /** Online first, so the first computer that opens is one that answers; then the most recently seen. */
    fun connectOrder(hosts: List<AuthLinkedHost>): List<AuthLinkedHost> =
        connectable(hosts).sortedWith(compareByDescending<AuthLinkedHost> { it.isOnline }.thenByDescending { it.lastSeenAt })

    /** A computer that already has its key on this phone is not minted again. */
    fun needsConnect(host: AuthLinkedHost, computers: List<Computer>, tailOf: (Computer) -> String?): Boolean {
        val existing = computers.firstOrNull { it.apiKeyHead == host.apiKeyHead } ?: return true
        return tailOf(existing).isNullOrEmpty()
    }

    /** True once this account did its first QR pairing on some phone, so a second phone never shows the first-time scan. */
    fun isAccountPreviouslyPaired(user: AuthUser?, hosts: List<AuthLinkedHost>): Boolean {
        if (user == null) return false
        return user.firstMobilePairedAt != null || connectable(hosts).isNotEmpty()
    }

    /** A mint is accepted for a computer only when it names exactly its head and its pinned host keys. */
    fun mintMatchesPinned(computer: Computer, mint: CloudConnectMint): Boolean =
        mint.apiKeyHead == computer.apiKeyHead && mint.hostKeys.ed == computer.hostEd25519 && mint.hostKeys.x == computer.hostX25519

    /**
     * Where to dial and with which proof, from a fresh mint for [pinned]: the same check as when a linked computer is first
     * connected, so a retry of a dial without a stored key cannot be steered to other keys. Throws [CloudKeysChangedException].
     */
    fun cloudGrant(pinned: Computer, mint: CloudConnectMint, bootstrap: Credentials.CloudBootstrap): ComputerSession.CloudGrant {
        if (!mintMatchesPinned(pinned, mint)) throw CloudKeysChangedException()
        return ComputerSession.CloudGrant(mint.tunnelUrl, bootstrap)
    }
}
