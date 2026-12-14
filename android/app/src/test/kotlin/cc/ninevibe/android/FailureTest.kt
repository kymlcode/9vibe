package cc.ninevibe.android

import cc.ninevibe.android.model.ComputerSession
import cc.ninevibe.android.model.Failure
import cc.ninevibe.transport.BackendError
import cc.ninevibe.transport.HostError
import cc.ninevibe.transport.RejectReason
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class FailureTest {
    private fun f(e: Throwable, waiting: Boolean = false, pending: Boolean = false) = ComputerSession.failureFor(e, waiting, pending)

    @Test fun wrongTailWithAPendingCodeIsARefusedCode() {
        assertEquals(Failure.CodeRefused, f(HostError.Rejected(RejectReason.Mismatch), pending = true))
        assertEquals(Failure.Rejected(RejectReason.Mismatch), f(HostError.Rejected(RejectReason.Mismatch)))
    }

    @Test fun timeoutDependsOnWhetherThePersonWasAsked() {
        assertEquals(Failure.TimedOut, f(HostError.Timeout, waiting = true))
        assertEquals(Failure.Unreachable, f(HostError.Timeout))
        assertEquals(Failure.Unreachable, f(HostError.ConnectionLost("x")))
    }

    @Test fun backendErrors() {
        assertEquals(Failure.HostOffline, ComputerSession.failureFor(BackendError.HostOffline))
        assertEquals(Failure.HostOffline, ComputerSession.failureFor(BackendError.NotReady))
        assertEquals(Failure.ComputerGone, ComputerSession.failureFor(BackendError.NoSession))
        assertEquals(Failure.Unreachable, ComputerSession.failureFor(BackendError.Unreachable("dns")))
    }

    @Test fun onlyTransientFailuresRetryAndOnlyIdentityFailuresAskForPairing() {
        for (x in listOf(Failure.Lost, Failure.Unreachable, Failure.HostOffline)) { assertTrue(x.retryable); assertFalse(x.needsPairing) }
        for (x in listOf(Failure.HostKeyChanged, Failure.ComputerGone, Failure.CodeRefused, Failure.NoKey, Failure.Rejected(RejectReason.Mismatch))) {
            assertFalse(x.retryable); assertTrue(x.needsPairing)
        }
        for (x in listOf(Failure.TimedOut, Failure.Rejected(RejectReason.DeviceRejected), Failure.Other("x"))) { assertFalse(x.retryable); assertFalse(x.needsPairing) }
    }
}
