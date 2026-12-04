// One ordered pipeline per connected client for everything that acts on the computer: typed text, key presses, mouse
// clicks, button presses and releases, drag selections and scrolls. They run strictly in the order they arrived, so
// "type a command, then click" or "type a command, then Enter" can never be turned around. Mouse moves stay immediate
// while nothing is waiting, and otherwise wait their turn behind what is queued (a later move replaces an earlier
// waiting one), so a move never overtakes a click that was sent before it.
//
// A client is the connection INSTANCE (the socket or the RTC session object), never its id: ids repeat when the same
// peer reconnects, and an old session's teardown must not touch a new session's queue.
//
// Limits per client: at most `maxPending` characters and at most `maxItems` actions wait (a click or a key counts 1
// character and 1 action). When a request does not fit, the client enters a REFUSAL: it is refused AND so is everything
// else from it (text, keys, clicks, scrolls) until it sends `input:resume` with the epoch the host told it
// (`input:rejected {epoch}`), because accepting a small request after refusing a big one runs a command with a piece
// missing ("rm -rf ." + Enter), and so would the stuff a client had already sent before it saw the rejection. A client
// that never answers (an old web client) is let back in after `resumeTimeoutMs`, and only once its queue has drained.
// A mouse release is never refused, but at most ONE release waits per client (a second one before the first ran does
// nothing the first would not): a button left down is worse than any overflow, a flood of releases is not.

export const INPUT_QUEUE_MAX_PENDING = 20000;
export const INPUT_QUEUE_MAX_ITEMS = 2000;
export const INPUT_RESUME_TIMEOUT_MS = 10000;

export class InputPipeline {
  constructor({ maxPending = INPUT_QUEUE_MAX_PENDING, maxItems = INPUT_QUEUE_MAX_ITEMS, resumeTimeoutMs = INPUT_RESUME_TIMEOUT_MS, now = Date.now } = {}) {
    this.maxPending = maxPending;
    this.maxItems = maxItems;
    this.resumeTimeoutMs = resumeTimeoutMs;
    this.now = now;
    this.epochCounter = 0;
    this.queues = new Map();     // client -> { ops, pending, running, releaseWaiting }
    this.refusals = new Map();   // client -> { epoch, at }
    this.lateMoves = new Map();  // client -> { run, timer }: a move that came too soon after the one before it
    this.hooks = new Map();      // client -> Set<() => void>, run when the client's session ends
  }

  _state(client) {
    let q = this.queues.get(client);
    if (!q) { q = { ops: [], pending: 0, running: false, releaseWaiting: false }; this.queues.set(client, q); }
    return q;
  }

  _refusing(client) {
    const r = this.refusals.get(client);
    if (!r) return null;
    const q = this.queues.get(client);
    const drained = !q || q.ops.length === 0;
    if (drained && this.now() - r.at >= this.resumeTimeoutMs) { this.refusals.delete(client); return null; }
    return r;
  }

  /** The epoch of the client's current refusal, if any (for tests). */
  refusalEpoch(client) { return this._refusing(client)?.epoch ?? null; }

  /**
   * Queue an action. Returns true when accepted. `onRefuse(epoch)` runs once per refusal episode (not for every refused
   * request). `force` skips the limits (releases only); with `release` a second waiting release is dropped as accepted.
   */
  submit(client, { cost = 1, force = false, release = false, run, onRefuse }) {
    if (!force && this._refusing(client)) return false;
    const q = this._state(client);
    if (release && q.releaseWaiting) return true;
    if (!force && (q.pending + cost > this.maxPending || q.ops.length + 1 > this.maxItems)) {
      const refusal = { epoch: ++this.epochCounter, at: this.now() };
      this.refusals.set(client, refusal);
      if (q.ops.length === 0 && !q.running) this.queues.delete(client);
      if (onRefuse) onRefuse(refusal.epoch);
      return false;
    }
    this._runLateMove(client);
    q.ops.push({ cost, run, kind: release ? "release" : "op" });
    q.pending += cost;
    if (release) q.releaseWaiting = true;
    if (!q.running) this._drain(client, q);
    return true;
  }

  /** The client answered a rejection: a matching epoch ends the refusal. */
  resume(client, epoch) {
    const r = this.refusals.get(client);
    if (!r || r.epoch !== epoch) return false;
    this.refusals.delete(client);
    return true;
  }

  /**
   * A pointer move: immediate when nothing waits, otherwise it waits in order (replacing a move that already waits). With `waitMs`
   * it runs that much later and the newest one counts: on a phone network several arrive at once, and the last is where the finger is.
   */
  submitMove(client, run, waitMs = 0) {
    const q = this.queues.get(client);
    if (!q || q.ops.length === 0) {
      const late = this.lateMoves.get(client);
      if (late) late.run = run;
      else if (waitMs > 0) this.lateMoves.set(client, { run, timer: setTimeout(() => this._runLateMove(client), waitMs) });
      else run();
      return;
    }
    const last = q.ops[q.ops.length - 1];
    if (last.kind === "move") { last.run = run; return; }
    q.ops.push({ cost: 0, run, kind: "move" });
  }

  _takeLateMove(client) {
    const late = this.lateMoves.get(client);
    if (!late) return null;
    clearTimeout(late.timer);
    this.lateMoves.delete(client);
    return late;
  }

  _runLateMove(client) { this._takeLateMove(client)?.run(); }

  async _drain(client, q) {
    q.running = true;
    while (q.ops.length > 0 && this.queues.get(client) === q) {
      const op = q.ops.shift();
      q.pending -= op.cost;
      if (op.kind === "release") q.releaseWaiting = false;
      try {
        await op.run();
      } catch (error) {
        console.error("Input action error:", error.message);
      }
      // Typing is synchronous and slow: let the event loop breathe between actions.
      await new Promise((resolve) => setImmediate(resolve));
    }
    q.running = false;
    // Drained: the queue state ends here (a refusal is kept separately, until the client resumes or the timeout passes).
    if (q.ops.length === 0 && this.queues.get(client) === q) this.queues.delete(client);
  }

  /** Waiting actions of a client (for tests). */
  waiting(client) { return this.queues.get(client)?.ops.length || 0; }

  /** Run `fn` when this client's session ends (see `end`). */
  onEnd(client, fn) {
    let set = this.hooks.get(client);
    if (!set) { set = new Set(); this.hooks.set(client, set); }
    set.add(fn);
  }

  /** The client's session is over: what it still had waiting is NOT performed afterwards, then the hooks run. */
  end(client) {
    this._takeLateMove(client);
    this.queues.delete(client);
    this.refusals.delete(client);
    const set = this.hooks.get(client);
    this.hooks.delete(client);
    for (const fn of set || []) {
      try { fn(); } catch (error) { console.error("Input session end error:", error.message); }
    }
  }
}

// Shared by the mouse and keyboard handlers, so their actions are ordered against each other.
export const inputPipeline = new InputPipeline();

/** Called once from the remote session's disconnect cleanup. */
export function endInputSession(client) { inputPipeline.end(client); }

// Wire payloads come from the phone or browser: only plain objects are looked at, and numbers must be finite.
export function isPlainObject(value) { return value !== null && typeof value === "object" && !Array.isArray(value); }

export function finiteNumber(value) { return typeof value === "number" && Number.isFinite(value) ? value : null; }
