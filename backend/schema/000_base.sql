-- RECONSTRUCTED. The upstream repo never shipped the CREATE TABLE of `sessions` and `temp_keys` (web/migrations start with
-- ALTER TABLE ... ADD COLUMN, so the tables were made by hand in the D1 console). This is rebuilt from the columns that
-- web/app/api/**/route.js and web/migrations/*.sql read and write; it has not been compared with a real D1 dump.
CREATE TABLE IF NOT EXISTS sessions (
  id           INTEGER PRIMARY KEY AUTOINCREMENT,
  machineId    TEXT NOT NULL,
  apiKey       TEXT NOT NULL UNIQUE,
  tunnelUrl    TEXT,
  lastAccessAt TEXT DEFAULT CURRENT_TIMESTAMP,
  expiresAt    TEXT,
  createdAt    TEXT DEFAULT CURRENT_TIMESTAMP
);
-- expires_at and created_at are epoch milliseconds (temp-key/create binds Date.now()), not datetime strings.
CREATE TABLE IF NOT EXISTS temp_keys (
  temp_key   TEXT PRIMARY KEY,
  api_key    TEXT NOT NULL UNIQUE,
  expires_at INTEGER NOT NULL,
  created_at INTEGER NOT NULL
);
