package cc.ninevibe.direct

import android.content.Context
import cc.ninevibe.transport.DirectIds
import cc.ninevibe.transport.DirectLink
import cc.ninevibe.transport.HostConnection
import cc.ninevibe.transport.PunchingLink

/** Makes the links of the direct connection: the ordinary one first, and a hole punch from a network where that cannot work. */
class DirectLinks(context: Context) {
    private val context = context.applicationContext

    /** One attempt over `relay`, whose host answers with the pinned key `hostEd25519`. */
    fun make(relay: HostConnection, hostEd25519: String): DirectLink {
        val ordinary = WebRTCLink(context, relay, hostEd25519, WebRTCLink.STUN_SERVERS, null, null, DirectIds.fresh())
        return PunchingLink(
            ordinary,
            canPunch = { relay.lastServerInfo?.supportsPunch == true },
            meet = { seen ->
                PunchingLink.meet(relay, seen) { id, punched -> WebRTCLink(context, relay, hostEd25519, emptyList(), seen.own, punched, id) }
            },
        )
    }
}
