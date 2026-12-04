import chalk from "chalk";
import qrcode from "qrcode-terminal";
import { STEP, DEBUG } from "../../lib/constants.js";
import { createLogger } from "../../lib/logger.js";
import { createTempKey, connectUrlOf } from "../utils/token.js";
import { setStep } from "../core/localApi.js";
import { COLORS, WORKER_URL, TUI } from "../config.js";

const logger = createLogger("session");

export function showQRCode(url, title = "📱 Scan QR to connect:") {
  console.log(COLORS.orange(`\n${title}`));
  qrcode.generate(url, { small: true, type: "terminal", margin: 0 }, (qr) => {
    console.log(qr.trim());
  });
}

export function buildQRString(url) {
  return new Promise((resolve) => {
    qrcode.generate(url, { small: true, type: "terminal", margin: 0 }, (qr) => {
      resolve(COLORS.orangeDim("📱 Scan QR to connect:") + "\n" + qr.trim());
    });
  });
}

/** `temp` is null when no one-time code could be made. */
export function printConnectionInfo(permanentKey, temp, { isTTY = Boolean(process.stdout.isTTY) } = {}) {
  // Output that goes to a file is a log: the key and the code must not be in it.
  if (!isTTY) {
    console.log("Ready to pair. The key and the code are shown in the app, or by `9vibe key` and `9vibe otk`.");
    return;
  }
  const width = Math.min(TUI.headerWidth, process.stdout.columns || 55);
  if (temp) {
    showQRCode(connectUrlOf(WORKER_URL, temp));
    console.log(chalk.gray(`\nQR will expire in 10 minutes (one-time use)\n`));
  } else {
    console.log(chalk.red("\n❌ Failed to create one-time key — generate a new one from the menu"));
  }
  console.log(COLORS.orange("═".repeat(width)));
  console.log(chalk.white("App URL".padEnd(14)) + chalk.gray(`${WORKER_URL}/login`));
  if (temp) console.log(chalk.white("One-Time Key".padEnd(14)) + COLORS.orange.bold(temp.oneTimeKey));
  console.log(chalk.white("Key".padEnd(14)) + chalk.gray(permanentKey));
  console.log(COLORS.orange("═".repeat(width)));
}

export async function showConnectionInfo(selectedKey, tunnelUrl) {
  const tempKeyData = await createTempKey(selectedKey, WORKER_URL);

  // A failed temp key must never hold the UI on the progress screen: the server
  // and tunnel are already up, only the QR is missing. Reach READY without one —
  // the user regenerates it from the UI.
  if (!tempKeyData) {
    logger.warn("Temp key creation failed — showing UI without a QR");
    await setStep(STEP.READY, { tunnelUrl, permanentKey: selectedKey, workerUrl: WORKER_URL });
  } else {
    await setStep(STEP.READY, {
      tunnelUrl,
      oneTimeKey: tempKeyData.oneTimeKey,
      oneTimeKeyExpiresAt: tempKeyData.expiresAt,
      permanentKey: selectedKey,
      qrUrl: connectUrlOf(WORKER_URL, tempKeyData),
      workerUrl: WORKER_URL,
    });
  }
  printConnectionInfo(selectedKey, tempKeyData);
}

export async function buildMenuHeader(oneTimeKey, permanentKey, connectUrl, tunnelUrl = "") {
  const w = Math.min(TUI.headerWidth, process.stdout.columns || TUI.headerWidth);
  const lines = [];

  if (oneTimeKey && connectUrl) {
    lines.push(await buildQRString(connectUrl));
    lines.push(chalk.gray("\nQR expires in 30 minutes (one-time use)\n"));
  } else {
    lines.push(chalk.gray("\n(One-time key used — generate a new one from menu)\n"));
  }

  lines.push(
    COLORS.orange("═".repeat(w)),
    chalk.white("App URL".padEnd(14)) + chalk.gray(`${WORKER_URL}/login`),
  );

  if (DEBUG.showTunnelUrlInMenu) {
    lines.push(chalk.white("Tunnel".padEnd(14)) + (tunnelUrl ? chalk.cyan(tunnelUrl) : chalk.gray("—")));
  }

  lines.push(
    chalk.white("One-Time Key".padEnd(14)) + (oneTimeKey ? COLORS.orange.bold(oneTimeKey) + chalk.dim("  (expires in 30m)") : chalk.gray("—")),
    chalk.white("Key".padEnd(14)) + chalk.dim(permanentKey),
    COLORS.orange("═".repeat(w)),
  );
  return lines.join("\n");
}
