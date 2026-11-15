// Run: VIBE9_BACKEND_DB=/var/lib/9vibe/backend.sqlite node backend/index.js (env: docs/backend-selfhost.md)
import path from "node:path";
import { cleanupExpired } from "./cleanup.js";
import { CLEANUP_INTERVAL_MS, DEFAULT_BIND_HOST, DEFAULT_DB_FILE, DEFAULT_PORT } from "./constants.js";
import { createBackend } from "./createBackend.js";

const dbFile = process.env.VIBE9_BACKEND_DB || path.resolve(DEFAULT_DB_FILE);
const backend = createBackend({ dbFile, trustProxy: process.env.VIBE9_BACKEND_TRUST_PROXY === "1", env: process.env });
const port = await backend.listen(Number(process.env.VIBE9_BACKEND_PORT || DEFAULT_PORT), process.env.VIBE9_BACKEND_HOST || DEFAULT_BIND_HOST);
console.log(JSON.stringify({ ready: true, port, dbFile }));

const timer = setInterval(() => {
  try {
    console.log(JSON.stringify({ cleanup: cleanupExpired(backend.db) }));
  } catch (e) {
    console.error(`[backend] cleanup failed, will retry: ${e.message}`);
  }
}, CLEANUP_INTERVAL_MS);
timer.unref();
const stop = async () => {
  await backend.close();
  process.exit(0);
};
process.on("SIGINT", stop);
process.on("SIGTERM", stop);
