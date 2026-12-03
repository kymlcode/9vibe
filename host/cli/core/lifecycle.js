import { spawn, execSync } from "child_process";
import path from "path";
import fs from "fs";
import { fileURLToPath } from "url";
import { SERVER_PORT, RETRY_CONFIG, NODE_BIN, nodeSpawnEnv, PATHS } from "../../lib/constants.js";
import { createLogger } from "../../lib/logger.js";
import { computeDelay } from "../utils/backoff.js";

const logger = createLogger("server");
import { killCloudflared, resetRestartCounter } from "../utils/cloudflared.js";
import { stopTunnelHealthWatchdog } from "../utils/tunnelHealth.js";
import { killTray } from "../utils/tray.js";
import { clearState } from "../utils/state.js";
import { clearPid } from "../utils/pids.js";
import { SERVER_HEALTHY_RESET_MS, SHUTDOWN_EXIT_DELAY_MS, SHUTDOWN_CRASH_DELAY_MS, HEARTBEAT_GOODBYE_MAX_MS } from "../config.js";
import { stopSessionHeartbeat } from "../tunnel/urlSync.js";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
// Bundle: dist/cli.cjs → ./server.cjs ; Dev: agent/cli/core/ → ../../dist/server.cjs
const STANDALONE_SERVER = typeof __CLI_VERSION__ !== "undefined"
  ? path.resolve(__dirname, "./server.cjs")
  : path.resolve(__dirname, "../../dist/server.cjs");
const DEV_SERVER = path.resolve(__dirname, "../../index.js");

export function killProcessOnPort(port) {
  try {
    if (process.platform === "win32") {
      execSync(`for /f "tokens=5" %a in ('netstat -aon ^| findstr :${port}') do taskkill /F /PID %a`, { stdio: "ignore", windowsHide: true });
    } else {
      // Listener only: plain `lsof -ti:<port>` also lists every client of the port (a browser tab, this CLI's own SSE link).
      execSync(`lsof -ti tcp:${port} -sTCP:LISTEN | xargs kill -9 2>/dev/null || true`, { stdio: "ignore" });
    }
  } catch {}
}

export async function isHealthyHostRunning(port = SERVER_PORT) {
  try {
    const res = await fetch(`http://127.0.0.1:${port}/api/health`, {
      signal: AbortSignal.timeout(1500),
    });
    if (!res.ok) return false;
    const body = await res.json().catch(() => null);
    return body?.status === "ok";
  } catch {
    return false;
  }
}

export function startServerWithRestart(onReady, onServerCrash, onRestarted) {
  let currentProcess = null;
  let isShuttingDown = false;
  let isRestarting = false;
  let isFirstStart = true;
  let failCount = 0;
  let healthyTimer = null;
  let ownsPort = false;

  const spawnServer = () => {
    if (isFirstStart) {
      killProcessOnPort(SERVER_PORT);
      isFirstStart = false;
    }

    const useDevServer = process.env.VIBE9_ENV === "development" && fs.existsSync(DEV_SERVER);
    const serverPath = useDevServer ? DEV_SERVER : STANDALONE_SERVER;

    if (!fs.existsSync(serverPath)) {
      logger.error(`Server not found: ${serverPath}`);
      process.exit(1);
    }

    const spawnEnv = { ...process.env, PORT: String(SERVER_PORT) };
    if (!useDevServer) delete spawnEnv.VIBE9_ENV;

    ownsPort = false;
    currentProcess = spawn(NODE_BIN, [serverPath], {
      // Neutral cwd (#42): the install dir must stay renamable — Windows pins a
      // process's cwd, so children inheriting dist/ block `npm i -g` with EBUSY.
      cwd: PATHS.ROOT,
      stdio: ["ignore", "inherit", "inherit"],
      detached: false,
      windowsHide: true,
      env: nodeSpawnEnv(spawnEnv),
    });

    if (healthyTimer) clearTimeout(healthyTimer);
    healthyTimer = setTimeout(() => {
      failCount = 0;
      ownsPort = true;
    }, SERVER_HEALTHY_RESET_MS);

    currentProcess.on("exit", async (code, signal) => {
      if (healthyTimer) { clearTimeout(healthyTimer); healthyTimer = null; }
      if (isShuttingDown) return;

      // Intentional restart (web-triggered): respawn quietly, no fail-count bump
      if (isRestarting) {
        isRestarting = false;
        logger.info("Restarting server (requested)...");
        setTimeout(() => { spawnServer(); onRestarted?.(); }, 500);
        return;
      }

      logger.error(`Server exited unexpectedly (code: ${code}, signal: ${signal})`);
      ownsPort = false;
      // If another supervisor (e.g. a newly launched TAO.app) already took over port 2308,
      // exit cleanly instead of crash-looping forever against EADDRINUSE.
      if (await isHealthyHostRunning(SERVER_PORT)) {
        logger.warn(`Another healthy TAO server is already listening on port ${SERVER_PORT} — stopping duplicate supervisor`);
        isShuttingDown = true;
        process.exit(0);
        return;
      }

      failCount++;
      const delay = computeDelay(RETRY_CONFIG.server, failCount);
      logger.warn(`Restarting server in ${delay}ms (fail#${failCount})`);

      if (onServerCrash) {
        onServerCrash();
      }

      setTimeout(async () => {
        if (isShuttingDown) return;
        if (await isHealthyHostRunning(SERVER_PORT)) {
          logger.warn(`Another healthy TAO server is already listening on port ${SERVER_PORT} — stopping duplicate supervisor`);
          isShuttingDown = true;
          process.exit(0);
          return;
        }
        spawnServer();
        onRestarted?.();
      }, delay);
    });

    currentProcess.on("error", (err) => {
      logger.error(`Server error: ${err.message}`);
    });

    onReady?.(currentProcess);
  };

  spawnServer();

  return {
    getProcess: () => currentProcess,
    ownsServer: () => ownsPort,
    shutdown: () => {
      isShuttingDown = true;
      if (!currentProcess) return;
      // SIGTERM first → server graceful shutdown (releases caffeinate/sleep inhibitor)
      // Fallback SIGKILL after 2s if server doesn't exit cleanly
      try { currentProcess.kill("SIGTERM"); } catch {}
      setTimeout(() => {
        try { if (currentProcess) currentProcess.kill("SIGKILL"); } catch {}
      }, 2000);
    },
    // Restart ONLY the server child (CLI parent + tunnel + cloudflared untouched).
    // Sets isRestarting so the exit handler respawns quietly instead of crash-retry.
    restart: () => {
      if (!currentProcess) return false;
      isRestarting = true;
      try { currentProcess.kill("SIGTERM"); } catch {}
      // Force if SIGTERM doesn't land within 2s
      setTimeout(() => {
        try { if (currentProcess && isRestarting) currentProcess.kill("SIGKILL"); } catch {}
      }, 2000);
      return true;
    },
  };
}

// Restart only the server child (keeps CLI parent + tunnel + cloudflared alive).
// No-op if the server is already gone (e.g. alreadyRunning mode without a manager).
export function restartServer(serverManager) {
  if (!serverManager?.restart) return false;
  return serverManager.restart();
}

export function shutdownAll({ serverManager, tunnelProcess, exit = true, code = 0 } = {}) {
  const ownsServer = serverManager?.ownsServer ? serverManager.ownsServer() : true;
  try { stopTunnelHealthWatchdog(); } catch {}
  try { serverManager?.shutdown?.(); } catch {}
  try { tunnelProcess?.kill?.(); } catch {}
  if (ownsServer) {
    try { killCloudflared(); } catch {}
    try { killTray(); } catch {}
    try { killProcessOnPort(SERVER_PORT); } catch {}
    try { resetRestartCounter(); } catch {}
    try { clearState(); } catch {}
    try { clearPid("agent"); } catch {}
    try { clearPid("cloudflared"); } catch {}
  }
  // Final "offline" beat before exit — never shortens the usual flush window,
  // only extends it (bounded) while the beat is in flight; if it never lands,
  // the Worker's grace window catches up.
  const goodbye = ownsServer ? stopSessionHeartbeat({ offline: true }) : null;
  if (exit) {
    const flush = new Promise((r) => setTimeout(r, SHUTDOWN_EXIT_DELAY_MS));
    const beat = goodbye
      ? Promise.race([goodbye, new Promise((r) => setTimeout(r, HEARTBEAT_GOODBYE_MAX_MS))])
      : null;
    Promise.all([flush, beat]).finally(() => process.exit(code));
  }
}

let exitHandlerRegistered = false;

// Recoverable network/WebSocket/pipe errors that must NOT kill a long-lived host process.
const RECOVERABLE_ERROR_CODES = new Set([
  "EPIPE", "ECONNRESET", "ECONNABORTED", "ETIMEDOUT", "ENOTFOUND", "EAI_AGAIN",
  "ENETUNREACH", "EHOSTUNREACH", "ERR_SOCKET_CLOSED", "ERR_STREAM_PREMATURE_CLOSE",
]);

export function isRecoverableHostError(err) {
  if (!err) return false;
  if (typeof err.code === "string" && RECOVERABLE_ERROR_CODES.has(err.code)) return true;
  const msg = String(err.message || err);
  return /WebSocket is not open|socket hang up|EPIPE|ECONNRESET|ETIMEDOUT/i.test(msg);
}

// Cleanup on every shutdown path. Windows X-button needs readline iface to fire SIGHUP;
// without this, tray + cloudflared leak and lock dist/ files for next `npm i -g`.
export function setupExitHandler(serverManager, tunnelProcess) {
  if (exitHandlerRegistered) return;
  exitHandlerRegistered = true;

  let shuttingDown = false;
  const onSignal = (sig) => {
    if (shuttingDown) return;
    shuttingDown = true;
    logger.info(`Stopping TAO (${sig})...`);
    shutdownAll({ serverManager, tunnelProcess });
    logger.info("Server stopped");
  };

  process.on("SIGINT", () => onSignal("SIGINT"));
  process.on("SIGTERM", () => onSignal("SIGTERM"));
  // Ignore SIGHUP when running non-interactively (e.g. under Mac menu bar app / LaunchAgent) so
  // closing an unrelated terminal or session event never takes the host down.
  if (process.stdin.isTTY) {
    process.on("SIGHUP", () => onSignal("SIGHUP"));
  } else {
    process.on("SIGHUP", () => logger.warn("Ignoring SIGHUP in background/app mode"));
  }

  if (process.platform === "win32") {
    process.on("SIGBREAK", () => onSignal("SIGBREAK"));
    try {
      import("readline").then(({ createInterface }) => {
        const rl = createInterface({ input: process.stdin, output: process.stdout });
        rl.on("SIGINT", () => onSignal("SIGINT"));
        if (process.stdin.isTTY) process.stdin.unref?.();
      }).catch(() => {});
    } catch {}
  }

  process.on("uncaughtException", (err) => {
    logger.error(`Uncaught exception: ${err?.stack || err?.message || err}`);
    if (isRecoverableHostError(err)) {
      logger.warn("Survived recoverable error — keeping TAO host running");
      return;
    }
    onSignal("uncaughtException");
    setTimeout(() => process.exit(1), SHUTDOWN_CRASH_DELAY_MS);
  });
  process.on("unhandledRejection", (err) => {
    logger.error(`Unhandled rejection: ${err?.stack || err?.message || err}`);
    if (isRecoverableHostError(err)) {
      logger.warn("Survived recoverable rejection — keeping TAO host running");
      return;
    }
    // Log unhandled promise rejections without tearing down an otherwise healthy host.
    logger.warn("Continuing after unhandled rejection to keep host reachable");
  });
}
