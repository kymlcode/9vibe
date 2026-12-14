package cc.ninevibe.transport

import kotlinx.coroutines.CompletableDeferred
import java.util.concurrent.Executor
import java.util.concurrent.RejectedExecutionException

/**
 * Every call into a native library that must not run after it was disposed goes through here: the calls and the disposal run one
 * after another on `queue` (a single thread), and a call that comes after [close] is not made. Waits that are still open when
 * the gate closes fail with [DirectFailure.Closed] at once, so nothing hangs on a callback that will never come.
 */
class LibraryGate(private val queue: Executor) {
    private val lock = Any()
    private val waits = mutableSetOf<CompletableDeferred<*>>()
    @Volatile var isClosed = false
        private set

    /** Runs `block` on the queue unless the gate is closed by then. False when it was not (and will not be) run. */
    fun run(block: () -> Unit): Boolean {
        if (isClosed) return false
        return try {
            queue.execute { if (!isClosed) block() }
            true
        } catch (_: RejectedExecutionException) { false }
    }

    /**
     * Starts something on the queue that answers later, from any thread, by completing the deferred it is given; returns the
     * answer. Fails with [DirectFailure.Closed] when the gate is or becomes closed first, and with what `start` throws.
     */
    suspend fun <T> call(start: (CompletableDeferred<T>) -> Unit): T {
        val answer = CompletableDeferred<T>()
        track(answer)
        try {
            val queued = run { try { start(answer) } catch (e: Throwable) { answer.completeExceptionally(e) } }
            if (!queued) answer.completeExceptionally(DirectFailure.Closed)
            return answer.await()
        } finally {
            untrack(answer)
        }
    }

    /** A wait of the owner's own (a reply from the computer): it fails when the gate closes. Throws if it is closed already. */
    fun track(wait: CompletableDeferred<*>) {
        synchronized(lock) {
            if (isClosed) throw DirectFailure.Closed
            waits += wait
        }
    }

    fun untrack(wait: CompletableDeferred<*>) { synchronized(lock) { waits -= wait } }

    /** Closes the gate, fails the waits, and runs `dispose` on the queue after what is already there. Only the first call does it. */
    fun close(dispose: () -> Unit = {}) {
        val open: List<CompletableDeferred<*>>
        synchronized(lock) {
            if (isClosed) return
            isClosed = true
            open = waits.toList()
            waits.clear()
        }
        for (w in open) w.completeExceptionally(DirectFailure.Closed)
        try { queue.execute(dispose) } catch (_: RejectedExecutionException) { dispose() }
    }
}
