-- Stage 4b: end-to-end encrypted cross-computer workspace sync vaults.
-- The server stores only opaque client-encrypted ciphertext keyed by vault_id = hex(sha256(ed25519_pub)[0..16]).
CREATE TABLE IF NOT EXISTS sync_vaults (
  vault_id    TEXT PRIMARY KEY,
  pub_key     TEXT NOT NULL,
  revision    INTEGER NOT NULL DEFAULT 0,
  ciphertext  TEXT NOT NULL,
  updated_at  INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_sync_vaults_updated_at ON sync_vaults(updated_at);
