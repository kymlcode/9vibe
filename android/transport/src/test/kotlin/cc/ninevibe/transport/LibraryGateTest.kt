package cc.ninevibe.transport

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/** Calls into the WebRTC library and its disposal never overlap, and nothing waits for an answer that cannot come. */
class LibraryGateTest {
    private val direct = java.util.concurrent.Executor { it.run() }

    @Test fun aCallGetsItsAnswerFromAnyThread() = runBlocking {
        val gate = LibraryGate(direct)
        val got = gate.call<String> { d -> Thread { d.complete("later") }.start() }
        assertEquals("later", got)
    }

    @Test fun whatStartThrowsIsTheResult() = runBlocking {
        val gate = LibraryGate(direct)
        try { gate.call<Unit> { throw IllegalStateException("boom") }; fail() } catch (e: IllegalStateException) { assertEquals("boom", e.message) }
    }

    @Test fun aCallAfterCloseIsNeverMade() = runBlocking {
        val gate = LibraryGate(direct)
        var made = 0
        gate.close()
        try { gate.call<Unit> { made++; it.complete(Unit) }; fail() } catch (e: DirectFailure) { assertSame(DirectFailure.Closed, e) }
        assertFalse(gate.run { made++ })
        assertEquals(0, made)
    }

    @Test fun aWaitThatIsOpenWhenTheGateClosesFailsAtOnce() = runBlocking {
        val gate = LibraryGate(direct)
        val pending = async(start = CoroutineStart.UNDISPATCHED) { runCatching { gate.call<Unit> { /* the library never answers */ } } }
        val reply = CompletableDeferred<Any?>().also { gate.track(it) }
        gate.close()
        assertSame(DirectFailure.Closed, pending.await().exceptionOrNull())
        assertTrue(reply.isCompleted)
        try { gate.track(CompletableDeferred<Unit>()); fail() } catch (e: DirectFailure) { assertSame(DirectFailure.Closed, e) }
    }

    @Test fun theDisposalWaitsForTheCallThatIsRunningAndNothingRunsAfterIt() {
        val queue = LocalBridge.newQueue("gate-test")
        try {
            val gate = LibraryGate(queue)
            val inside = CountDownLatch(1); val release = CountDownLatch(1)
            val log = java.util.Collections.synchronizedList(mutableListOf<String>())
            gate.run { log += "call-begin"; inside.countDown(); release.await(); log += "call-end" }
            gate.run { log += "second" }                    // queued before the close, so it still runs ahead of the disposal
            assertTrue(inside.await(2, TimeUnit.SECONDS))
            val after = AtomicInteger()
            gate.close { log += "dispose" }
            gate.run { after.incrementAndGet() }            // after the close: never
            release.countDown()
            queue.submit {}.get(2, TimeUnit.SECONDS)
            assertEquals(0, after.get())
            // The call that had begun ended before the disposal; the queued one saw the closed gate and was skipped.
            assertEquals(listOf("call-begin", "call-end", "dispose"), log.toList())
        } finally { queue.shutdownNow() }
    }

    @Test fun closingTwiceDisposesOnce() {
        val gate = LibraryGate(direct)
        var disposed = 0
        gate.close { disposed++ }
        gate.close { disposed++ }
        assertEquals(1, disposed)
    }

    @Test fun aQueueThatIsShutDownIsTheSameAsClosed() = runBlocking {
        val queue = LocalBridge.newQueue("gate-down")
        val gate = LibraryGate(queue)
        queue.shutdown()
        try { gate.call<Unit> { it.complete(Unit) }; fail() } catch (e: DirectFailure) { assertSame(DirectFailure.Closed, e) }
    }
}
