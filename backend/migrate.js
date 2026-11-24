// Applies schema/000_base.sql, then web/migrations/*.sql in name order, once each, all in one transaction.
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { rewriteNow } from "./d1Sqlite.js";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const SCHEMA_DIR = path.join(HERE, "schema");
const MIGRATIONS_DIR = path.join(HERE, "..", "web", "migrations");

export function migrate(db) {
  const raw = db.raw;
  raw.exec("CREATE TABLE IF NOT EXISTS schema_migrations (name TEXT PRIMARY KEY, appliedAt TEXT DEFAULT CURRENT_TIMESTAMP)");
  const schemaFiles = fs.readdirSync(SCHEMA_DIR).filter((f) => f.endsWith(".sql")).sort()
    .map((f) => ({ name: f, file: path.join(SCHEMA_DIR, f) }));
  const webFiles = fs.readdirSync(MIGRATIONS_DIR).filter((f) => f.endsWith(".sql")).sort()
    .map((f) => ({ name: f, file: path.join(MIGRATIONS_DIR, f) }));
  const files = [...schemaFiles, ...webFiles];
  const done = [];
  // One writer at a time: a second process starting together waits here, then finds everything applied.
  raw.exec("BEGIN IMMEDIATE");
  try {
    const applied = new Set(raw.prepare("SELECT name FROM schema_migrations").all().map((r) => r.name));
    for (const { name, file } of files) {
      if (applied.has(name)) continue;
      try {
        raw.exec(rewriteNow(fs.readFileSync(file, "utf8")));
      } catch (e) {
        throw new Error(`migration ${name} failed: ${e.message}`);
      }
      raw.prepare("INSERT INTO schema_migrations (name) VALUES (?)").run(name);
      done.push(name);
    }
    raw.exec("COMMIT");
  } catch (e) {
    if (raw.isTransaction) raw.exec("ROLLBACK");
    throw e;
  }
  return done;
}
