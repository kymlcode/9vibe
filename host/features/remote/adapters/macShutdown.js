// One place that hears "the host is stopping" for the macOS capture code: SIGTERM, SIGINT, SIGHUP (listeners are PREPENDED, so
// the subscribers run before the host's own, asynchronous shutdown starts) and the process 'exit' event.
//
// Fail safe: nothing here ends the process by itself. After the subscribers ran, our listeners are removed again; when nobody
// else listens for that signal the default action (exit) is restored by raising the signal once more, so a process that only
// had our handlers still dies the way it would have. Once stopping has begun the flag stays set for the rest of the run.
import { REMOTE_CONFIG } from "../REMOTE_CONFIG.js";
import { remoteLog } from "../utils/remoteLog.js";

export function createShutdownHub(deps = {}) {
  const proc = deps.process ?? process;
  const pid = deps.pid ?? process.pid;
  const signals = deps.signals ?? REMOTE_CONFIG.pipeline.macCapture.shutdownSignals;
  const log = deps.log ?? remoteLog;

  const subscribers = [];
  const handlers = new Map();
  let exitHandler = null;
  let stopping = false;

  function run(phase) {
    stopping = true;
    for (const sub of [...subscribers].sort((a, b) => a.order - b.order)) {
      try {
        sub.fn(phase);
      } catch (err) {
        log.warn(`shutdown step failed (${err?.code ?? err?.name ?? "error"})`);
      }
    }
  }

  function uninstall() {
    for (const [sig, handler] of handlers) proc.removeListener(sig, handler);
    handlers.clear();
    if (exitHandler) proc.removeListener("exit", exitHandler);
    exitHandler = null;
  }

  function install() {
    if (exitHandler || stopping) return;
    for (const sig of signals) {
      const handler = () => {
        run("signal");
        uninstall();
        if (proc.listenerCount(sig) === 0) proc.kill(pid, sig);
      };
      handlers.set(sig, handler);
      proc.prependListener(sig, handler);
    }
    exitHandler = () => run("exit");
    proc.on("exit", exitHandler);
  }

  return {
    // fn(phase): phase is "signal" or "exit"; it must be synchronous and idempotent. Lower order runs first.
    subscribe(fn, { order = 0 } = {}) {
      const sub = { fn, order };
      subscribers.push(sub);
      install();
      return () => {
        const at = subscribers.indexOf(sub);
        if (at >= 0) subscribers.splice(at, 1);
        if (subscribers.length === 0) uninstall();
      };
    },
    isShuttingDown: () => stopping,
    _installed: () => handlers.size > 0
  };
}

let defaultHub = null;
export function getShutdownHub() {
  defaultHub ??= createShutdownHub();
  return defaultHub;
}
