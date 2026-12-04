// Relay tunnel (docs/relay-design.md). VIBE9_TUNNEL=cloudflared brings the old quick tunnel back.
export const TUNNEL_MODE_ENV = "VIBE9_TUNNEL";
export const TUNNEL_MODE_CLOUDFLARED = "cloudflared";

export const RELAY_PATHS = { control: "/relay/host", data: "/relay/data" };
// What the host dials locally: fixed, never taken from the client or the relay.
export const RELAY_LOCAL_PATH = "/socket.io/?EIO=4&transport=websocket";
export const RELAY_ID_PATTERN = /^[0-9a-f]{32}$/;

export const RELAY_READY_TIMEOUT_MS = 30_000;
export const RELAY_RECONNECT = { baseMs: 1000, maxMs: 30_000, replacedMs: 60_000, jitter: 0.5 };
export const RELAY_CLOSE = { replaced: 4409 };
// A control leg that has not answered the previous ping by the next tick is dead: 25 to 50 s.
export const RELAY_PING_INTERVAL_MS = 25_000;
// The key can change under a running host (regenerate); the relay must follow it, as the backend only knows the HEAD it was told.
export const RELAY_KEY_WATCH_MS = 5000;
export const RELAY_HANDSHAKE_TIMEOUT_MS = 15_000;
export const RELAY_CONTROL_MAX_PAYLOAD = 64 * 1024;

export const RELAY_MAX_BRIDGES = 64;
export const RELAY_BRIDGE_OPEN_TIMEOUT_MS = 10_000;
// The host's Socket.IO accepts 100 MB per message; one bridge frame is capped well below that.
export const RELAY_BRIDGE_MAX_PAYLOAD = 16 * 1024 * 1024;
export const RELAY_BRIDGE_MAX_QUEUED_FRAMES = 64;
// Bytes allowed to wait in a bridge before the sender is paused. A big buffer is a queue in front of everything else on the
// connection (answers, pings): at 340 KB/s, 4 MB is 12 s of delay and the app times out. Keep it near one second of a slow link.
export const RELAY_HIGH_WATER_BYTES = 256 * 1024;
export const RELAY_LOW_WATER_BYTES = 64 * 1024;
export const RELAY_BACKPRESSURE_POLL_MS = 5;
export const RELAY_UPSTREAM_DEFLATE = { threshold: 1024, zlibDeflateOptions: { level: 1 }, serverNoContextTakeover: true, clientNoContextTakeover: true };
// Sent when the relay gave no usable address: cf-connecting-ip must stay present or the connection looks local.
export const RELAY_FALLBACK_ADDRESS = "0.0.0.0";
// Through a proxy program or past it (relayRoute.js).
export const RELAY_ROUTE = { probePath: "/api/health", probes: 3, measureTimeoutMs: 6000, refreshMs: 10 * 60_000, firstWaitMs: 2500 };
