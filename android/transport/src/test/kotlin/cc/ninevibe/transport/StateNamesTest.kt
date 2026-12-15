package cc.ninevibe.transport

import org.junit.Assert.assertEquals
import org.junit.Test

/** The states print fixed names (logs, assertions), not class names that a shrunk build would change. */
class StateNamesTest {
    @Test fun hostConnectionStatesHaveStableNames() {
        assertEquals(
            listOf("Idle", "Connecting", "AwaitingHostApproval", "Admitted"),
            listOf(HostConnection.State.Idle, HostConnection.State.Connecting, HostConnection.State.AwaitingHostApproval, HostConnection.State.Admitted).map { it.toString() },
        )
    }

    @Test fun desktopStatesHaveStableNames() {
        assertEquals(
            listOf("Idle", "WaitingForHost", "StillWaiting", "Streaming"),
            listOf(RemoteDesktopSession.State.Idle, RemoteDesktopSession.State.WaitingForHost, RemoteDesktopSession.State.StillWaiting, RemoteDesktopSession.State.Streaming).map { it.toString() },
        )
    }

    @Test fun fallbackTextsAreFixed() {
        assertEquals("unexpected error", ErrorText.UNEXPECTED)
        assertEquals("network error", ErrorText.NETWORK)
    }
}
