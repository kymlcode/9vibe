package cc.ninevibe.direct

import android.content.Context
import org.webrtc.PeerConnectionFactory

/** The two factories of the WebRTC library; made on first use and kept for the life of the process. */
internal object RtcLibrary {
    private var initialized = false
    private var ordinary: PeerConnectionFactory? = null
    private var loopback: PeerConnectionFactory? = null

    @Synchronized private fun init(context: Context) {
        if (initialized) return
        PeerConnectionFactory.initialize(PeerConnectionFactory.InitializationOptions.builder(context.applicationContext).createInitializationOptions())
        initialized = true
    }

    @Synchronized fun ordinary(context: Context): PeerConnectionFactory {
        init(context)
        return ordinary ?: PeerConnectionFactory.builder().createPeerConnectionFactory().also { ordinary = it }
    }

    /** For a link over a [cc.ninevibe.transport.PunchedPath]: it uses the loopback interface and no other. */
    @Synchronized fun loopback(context: Context): PeerConnectionFactory {
        init(context)
        return loopback ?: PeerConnectionFactory.builder().setOptions(PeerConnectionFactory.Options().apply {
            // The mask names what is ignored: everything but the loopback adapter.
            networkIgnoreMask = PeerConnectionFactory.Options.ADAPTER_TYPE_ETHERNET or PeerConnectionFactory.Options.ADAPTER_TYPE_WIFI or
                PeerConnectionFactory.Options.ADAPTER_TYPE_CELLULAR or PeerConnectionFactory.Options.ADAPTER_TYPE_VPN
            disableNetworkMonitor = true
        }).createPeerConnectionFactory().also { loopback = it }
    }
}
