import { KEYED_SESSION_IDLE_DAYS, KEYLESS_SESSION_IDLE_DAYS, VAULT_IDLE_DAYS } from "./constants.js";
import { rewriteNow } from "./d1Sqlite.js";

// Replaces the Cloudflare cron: expired pairing codes, old admin-login rows, idle sessions, and dormant sync vaults.
export function cleanupExpired(db, now = Date.now()) {
  const run = (sql, ...params) => Number(db.raw.prepare(rewriteNow(sql)).run(...params).changes);
  const idle = (days) => `COALESCE(agentSeenAt, lastAccessAt) < datetime('now', '-${days} days')`;
  const vaultCutoff = now - VAULT_IDLE_DAYS * 24 * 60 * 60 * 1000;
  return {
    tempKeys: run("DELETE FROM temp_keys WHERE expires_at < ?", now),
    loginLog: run("DELETE FROM adminLoginLog WHERE createdAt < datetime('now', '-30 days')"),
    loginLocks: run("DELETE FROM adminLoginLocks WHERE updatedAt < datetime('now', '-7 days') OR (lockedUntil IS NOT NULL AND lockedUntil < datetime('now', '-2 days'))"),
    // session/create takes a new key without a signature, so rows must expire. A keyless row is junk or a host that
    // never registered a key; a row with a key is a real host's pin and is kept long, because deleting it lets the next
    // caller of session/create pin THEIR key to that HEAD and lock the real host out.
    sessionsKeyless: run(`DELETE FROM sessions WHERE hostPublicKey IS NULL AND ${idle(KEYLESS_SESSION_IDLE_DAYS)}`),
    sessionsKeyed: run(`DELETE FROM sessions WHERE hostPublicKey IS NOT NULL AND ${idle(KEYED_SESSION_IDLE_DAYS)}`),
    // A code whose session is gone can still be verified and would never be cleaned while unexpired.
    orphanTempKeys: run("DELETE FROM temp_keys WHERE api_key NOT IN (SELECT apiKey FROM sessions)"),
    vaults: run("DELETE FROM sync_vaults WHERE updated_at < ?", vaultCutoff),
  };
}
