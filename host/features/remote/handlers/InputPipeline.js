// One ordered pipeline per connected client for everything that acts on the computer: typed text, key presses, mouse
// clicks, button presses and releases, drag selections and scrolls. They run strictly in the order they arrived, so
// "type a command, then click" or "type a command, then Enter" can never be turned around. Mouse moves stay immediate
// while nothing is waiting, and otherwise wait their turn behind what is queued (a later move replaces an earlier
// waiting one), so a move never overtakes a click that was sent before it.
//
// A client is the connection INSTANCE (the socket or the RTC session object), never its id: ids repeat when the same
// peer reconnects, and an old session's teardown must not touch a new session's queue.
//
// Limit: at most `maxPending` characters (a click, a key and so on count 1) wait per client. When a request does not
// fit, it is refused AND so is everything else from that client until its queue has drained completely: accepting a
// small request after refusing a big one would run a command with a piece missing ("rm -rf ." + Enter). A release of a
// mouse button is never refused: a button left down is worse than any queue overflow.

export const INPUT_QUEUE_MAX_PENDING = 20000;

export class InputPipeline {
  constructor({ maxPending = INPUT_QUEUE_MAX_PENDING } = {}) {
    this.maxPending = maxPending;
    this.queues = new Map();   // client -> { ops, pending, running, refusing }
    this.hooks = new Map();    // client -> Set<() => void>, run when the client's session ends
  }

  _state(client) {
    let q = this.queues.get(client);
    if (!q) { q = { ops: [], pending: 0, running: false, refusing: false }; this.queues.set(client, q); }
    return q;
  }

  /**
   * Queue an action. Returns true when accepted. `onRefuse` runs once per refusal episode (not for every refused request).
   * `force` skips the limit (releases only).
   */
  submit(client, { cost = 1, force = false, run, onRefuse }) {
    const q = this._state(client);
    if (!force && (q.refusing || q.pending + cost > this.maxPending)) {
      const first = !q.refusing;
      q.refusing = true;
      if (first && onRefuse) onRefuse();
      // The state exists only to remember the refusal while something is still queued.
      if (q.ops.length === 0 && !q.running) this.queues.delete(client);
      return false;
    }
    q.ops.push({ cost, run, kind: "op" });
    q.pending += cost;
    if (!q.running) this._drain(client, q);
    return true;
  }

  /** A pointer move: immediate when nothing waits, otherwise it waits in order (replacing a move that already waits). */
  submitMove(client, run) {
    const q = this.queues.get(client);
    if (!q || q.ops.length === 0) { run(); return; }
    const last = q.ops[q.ops.length - 1];
    if (last.kind === "move") { last.run = run; return; }
    q.ops.push({ cost: 0, run, kind: "move" });
  }

  async _drain(client, q) {
    q.running = true;
    while (q.ops.length > 0 && this.queues.get(client) === q) {
      const op = q.ops.shift();
      q.pending -= op.cost;
      try {
        op.run();
      } catch (error) {
        console.error("Input action error:", error.message);
      }
      // Typing is synchronous and slow: let the event loop breathe between actions.
      await new Promise((resolve) => setImmediate(resolve));
    }
    q.running = false;
    // Drained: the state, and with it any refusal, ends here.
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
    this.queues.delete(client);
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
