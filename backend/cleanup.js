import { SESSION_IDLE_DAYS } from "./constants.js";
import { rewriteNow } from "./d1Sqlite.js";

// Replaces the Cloudflare cron: expired pairing codes, old admin-login rows, and sessions nothing has touched for a long time.
export function cleanupExpired(db, now = Date.now()) {
  const run = (sql, ...params) => Number(db.raw.prepare(rewriteNow(sql)).run(...params).changes);
  return {
    tempKeys: run("DELETE FROM temp_keys WHERE expires_at < ?", now),
    loginLog: run("DELETE FROM adminLoginLog WHERE createdAt < datetime('now', '-30 days')"),
    loginLocks: run("DELETE FROM adminLoginLocks WHERE updatedAt < datetime('now', '-7 days') OR (lockedUntil IS NOT NULL AND lockedUntil < datetime('now', '-2 days'))"),
    // session/create needs no signature for a new key, so rows must expire or they fill the disk; a live host heartbeats.
    sessions: run(`DELETE FROM sessions WHERE COALESCE(agentSeenAt, lastAccessAt) < datetime('now', '-${SESSION_IDLE_DAYS} days')`),
  };
}
