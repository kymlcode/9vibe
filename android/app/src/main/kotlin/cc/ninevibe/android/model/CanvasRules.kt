package cc.ninevibe.android.model

/** Small rules of the hub and the canvas that need no Android types, so the JVM tests can hold them. */
object CanvasRules {
    /**
     * A blank terminal block of the workspace `workspaceComputer` may start a shell only while that workspace is the
     * canvas on screen: the hub alone, or a canvas of another computer, never starts shells.
     */
    fun mayFillBlankTerminals(showCanvas: Boolean, activeId: String?, workspaceComputer: String): Boolean = showCanvas && activeId == workspaceComputer

    /**
     * The remote desktop stays up while the relay comes back if a direct connection carries it or a picture is on the
     * screen (as on iOS); a closed or refused link does not keep it.
     */
    fun desktopStaysUp(phase: Phase, reconnecting: Boolean, directLive: Boolean, hasCachedFrame: Boolean): Boolean =
        phase != Phase.Connected && (directLive || hasCachedFrame) && (phase == Phase.Connecting || (phase is Phase.Failed && reconnecting))
}
