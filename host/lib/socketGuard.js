// A handler registered with `socket.on(...)` runs inside socket.io's own tick: if it throws, or returns a promise that
// rejects, nobody catches it, it becomes an uncaught exception, and the host shuts down on one (cli/core/lifecycle.js).
// Many handlers destructure their payload (`({ dirPath }, callback) => ...`), so ANY admitted device that emits one of
// those events with no payload (or null) could stop the host. Fixing each of the roughly 150 handlers one by one is how
// one gets missed; this wraps them all at the place a connection is created.
//
// It does not hide errors: the first failure of each event name is logged with its message, later ones of the same name
// are only counted (a flood must not fill the log), and the count is readable for diagnostics. A handler that failed
// before answering its acknowledgement leaves the caller to time out, which is what a refused request looks like anyway.

import { createLogger } from "./logger.js";

const logger = createLogger("socketGuard");
const RESERVED = new Set(["error", "disconnect", "disconnecting", "connect", "newListener", "removeListener"]);
const failures = new Map();

/** How often each event's handler failed (for diagnostics and tests). */
export function handlerFailureCounts() { return Object.fromEntries(failures); }

export function resetHandlerFailureCounts() { failures.clear(); }

function report(event, error) {
  const n = (failures.get(event) || 0) + 1;
  failures.set(event, n);
  if (n === 1) logger.error(`handler for "${event}" failed (further failures of this event are only counted): ${error?.stack || error?.message || error}`);
}

function guarded(event, handler) {
  const wrapper = function (...args) {
    try {
      const result = handler.apply(this, args);
      if (result && typeof result.then === "function") result.then(undefined, (error) => report(event, error));
      return result;
    } catch (error) {
      report(event, error);
      return undefined;
    }
  };
  return wrapper;
}

/** Wraps `socket.on` / `once` so every handler registered afterwards cannot take the process down. Safe to call twice. */
export function guardSocketHandlers(socket) {
  if (!socket || socket.__handlersGuarded) return socket;
  Object.defineProperty(socket, "__handlersGuarded", { value: true, enumerable: false });
  for (const method of ["on", "once", "addListener"]) {
    const original = socket[method]?.bind(socket);
    if (typeof original !== "function") continue;
    socket[method] = (event, handler, ...rest) => {
      if (typeof handler !== "function" || RESERVED.has(event)) return original(event, handler, ...rest);
      // socket.io's `off(event, handler)` needs the original: keep the link.
      const wrapper = guarded(event, handler);
      wrapper.listener = handler;
      original(event, wrapper, ...rest);
      return socket;
    };
  }
  return socket;
}
