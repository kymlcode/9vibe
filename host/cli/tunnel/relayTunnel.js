// The relay behind the quick-tunnel contract: spawnQuickTunnel() returns { child, tunnelUrl } and the four CLI modes stay as
// they are. One relay client per process: the restart handler, the background reconnect and the command poller all land here.
import { EventEmitter } from "node:events";
import { WORKER_URL } from "../config.js";
import { signRelayChallenge } from "../../lib/hostKey.js";
import { headOf } from "../utils/apiKey.js";
import { loadKey } from "../utils/state.js";
import { TUNNEL_MODE_CLOUDFLARED, TUNNEL_MODE_ENV } from "./constants.js";
import { createRelayClient } from "./relayClient.js";
import { createRelayRoute } from "./relayRoute.js";

let client = null;
let child = null;

export const relayEnabled = () => process.env[TUNNEL_MODE_ENV] !== TUNNEL_MODE_CLOUDFLARED;
export const isRelayUp = () => !!client?.isUp();
export const relayState = () => client?.state() ?? null;

// What callers expect of a tunnel process: kill(), killed, exitCode, pid. There is no process here.
class RelayChild extends EventEmitter {
  pid = undefined;
  killed = false;
  exitCode = null;
  kill() {
    stopRelayTunnel();
    return true;
  }
}

export function stopRelayTunnel() {
  if (!client) return;
  client.stop();
  client = null;
  if (child) {
    child.killed = true;
    child.exitCode = 0;
    child.emit("exit", 0, null);
    child = null;
  }
}

const currentHead = () => headOf(loadKey().key) || null;

/**
 * Same contract as spawnQuickTunnel, except that it resolves at once: the relay reconnects by itself, with its own back-off of
 * 1 to 30 s, so a slow or unreachable backend must not be turned into a failed spawn (callers answer a failure with the
 * trycloudflare retry loop, which waits minutes). Readiness is a separate question: waitRelayUp().
 */
export function spawnRelayTunnel(localPort, { relayWs = WORKER_URL.replace(/^http/, "ws"), tunnelUrl = new URL(WORKER_URL).origin, timing } = {}) {
  if (!client) {
    const relayUrl = new URL(relayWs).origin;
    client = createRelayClient({ relayUrl, localPort, getHead: currentHead, sign: signRelayChallenge, route: createRelayRoute({ relayUrl }), timing });
    child = new RelayChild();
  }
  return Promise.resolve({ child, tunnelUrl });
}

/** True once the control leg is authenticated, false when it is not within `timeoutMs` (the client keeps trying either way). */
export function waitRelayUp(timeoutMs) {
  if (!client) return Promise.resolve(false);
  return client.waitReady(timeoutMs).then(() => true, () => false);
}
