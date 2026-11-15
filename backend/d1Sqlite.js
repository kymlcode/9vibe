// A D1-shaped adapter over node:sqlite: prepare().bind().first()/all()/run(), exec(). Only what web/app/api uses.
import { DatabaseSync } from "node:sqlite";
import { SQLITE_BUSY_TIMEOUT_MS, STATEMENT_CACHE_MAX } from "./constants.js";

const plain = (row) => (row ? { ...row } : null);

// D1 rejects undefined and non-primitive bind values; node:sqlite would store NULL or shift positional parameters.
function checkBinds(values) {
  for (const v of values) {
    const ok = v === null || typeof v === "string" || typeof v === "number" || typeof v === "bigint" || typeof v === "boolean";
    if (!ok) throw new TypeError(`D1_TYPE_ERROR: type ${v === undefined ? "undefined" : typeof v} is not supported`);
  }
  return values;
}

function statement(cached, sql, params) {
  return {
    bind: (...values) => statement(cached, sql, checkBinds(values)),
    async first(column) {
      const row = plain(cached(sql).get(...params));
      return column && row ? row[column] : row;
    },
    async all() {
      const results = cached(sql).all(...params).map(plain);
      return { results, success: true, meta: { changes: 0 } };
    },
    async run() {
      const r = cached(sql).run(...params);
      return { results: [], success: true, meta: { changes: Number(r.changes), last_row_id: Number(r.lastInsertRowid) } };
    },
  };
}

// D1 runs SQL on its own clock; here "now" is Date.now() so tests that move the clock move the database with it.
export const rewriteNow = (sql) => sql.replaceAll("datetime('now'", "datetime(clock_now(), 'unixepoch'");

export function openDatabase(file) {
  const raw = new DatabaseSync(file);
  raw.function("clock_now", () => Math.floor(Date.now() / 1000));
  raw.exec(`PRAGMA busy_timeout = ${SQLITE_BUSY_TIMEOUT_MS}; PRAGMA journal_mode = WAL; PRAGMA foreign_keys = ON;`);
  const cache = new Map();
  let closed = false;
  const cached = (sql) => {
    let stmt = cache.get(sql);
    if (!stmt) {
      if (cache.size >= STATEMENT_CACHE_MAX) cache.clear();
      stmt = raw.prepare(rewriteNow(sql));
      cache.set(sql, stmt);
    }
    return stmt;
  };
  return {
    raw,
    prepare: (sql) => statement(cached, sql, []),
    async exec(sql) {
      raw.exec(sql);
      return { count: 1 };
    },
    close() {
      if (closed) return;
      closed = true;
      cache.clear();
      raw.close();
    },
  };
}
