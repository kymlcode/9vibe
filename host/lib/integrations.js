// Gate for the automatic pass that writes into other tools' config files at host start.
import { AUTO_INTEGRATIONS_ENV, AUTO_INTEGRATIONS_SETTING } from "./constants.js";
import { readSettings } from "./settings.js";

// The environment wins in both directions so a test or a locked-down machine can force it either way;
// otherwise it is the persisted setting, and absent means off.
export function isAutoIntegrationEnabled(env = process.env, read = readSettings) {
  const forced = env[AUTO_INTEGRATIONS_ENV];
  if (forced === "1") return true;
  if (forced === "0") return false;
  return read()[AUTO_INTEGRATIONS_SETTING] === true;
}
