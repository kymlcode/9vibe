// The relay behind the quick-tunnel contract: spawnQuickTunnel() returns { child, tunnelUrl } and the four CLI modes stay as
// they are. One relay client per process: the restart handler, the background reconnect and the command poller all land here.
import { EventEmitter } from "node:events";
import { WORKER_URL } from "../config.js";
import { signRelayChallenge } from "../../lib/hostKey.js";
import { headOf } from "../utils/apiKey.js";
import { loadKey } from "../utils/state.js";
import { RELAY_READY_TIMEOUT_MS, TUNNEL_MODE_CLOUDFLARED, TUNNEL_MODE_ENV } from "./constants.js";
import { createRelayClient } from "./relayClient.js";

let client = null;
let child = null;

export const relayEnabled = () => process.env[TUNNEL_MODE_ENV] !== TUNNEL_MODE_CLOUDFLARED;
export const isRelayUp = () => !!client?.isUp();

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

/** Same contract as spawnQuickTunnel: resolves once the host is reachable, rejects (and cleans up) when it is not. */
export async function spawnRelayTunnel(localPort, { relayWs = WORKER_URL.replace(/^http/, "ws"), tunnelUrl = new URL(WORKER_URL).origin, timeoutMs = RELAY_READY_TIMEOUT_MS } = {}) {
  if (!client) {
    client = createRelayClient({ relayUrl: new URL(relayWs).origin, localPort, getHead: currentHead, sign: signRelayChallenge });
    child = new RelayChild();
  }
  try {
    await client.waitReady(timeoutMs);
  } catch (e) {
    stopRelayTunnel();
    throw e;
  }
  return { child, tunnelUrl };
}
