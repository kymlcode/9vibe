-- Phase 1 User Account & Authentication System + Phase 2 Billing/Entitlement Skeleton
-- Supports Email OTP (primary), Sign in with Apple, Google OAuth, and GitHub OAuth.
-- Pre-built entitlement & billing ledger schema ready for Apple StoreKit 2, Creem (3-day trial), and Alipay.

CREATE TABLE IF NOT EXISTS auth_keys (
  kid              TEXT PRIMARY KEY,
  private_key_pem  TEXT NOT NULL,
  public_key_b64   TEXT NOT NULL,
  created_at       INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS users (
  id                 TEXT PRIMARY KEY,
  email              TEXT,
  email_verified_at  INTEGER,
  display_name       TEXT,
  avatar_url         TEXT,
  status             TEXT NOT NULL DEFAULT 'active',
  trial_used_at      INTEGER,
  created_at         INTEGER NOT NULL,
  updated_at         INTEGER NOT NULL,
  deleted_at         INTEGER
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_users_active_email
  ON users(email) WHERE email IS NOT NULL AND deleted_at IS NULL;

CREATE TABLE IF NOT EXISTS user_identities (
  id            TEXT PRIMARY KEY,
  user_id       TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  provider      TEXT NOT NULL,
  provider_sub  TEXT NOT NULL,
  email         TEXT,
  display_name  TEXT,
  avatar_url    TEXT,
  created_at    INTEGER NOT NULL,
  last_used_at  INTEGER NOT NULL,
  UNIQUE(provider, provider_sub)
);
CREATE INDEX IF NOT EXISTS idx_user_identities_user_id ON user_identities(user_id);

CREATE TABLE IF NOT EXISTS auth_sessions (
  id                  TEXT PRIMARY KEY,
  user_id             TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  device_id           TEXT NOT NULL,
  platform            TEXT NOT NULL,
  device_name         TEXT,
  refresh_token_hash  TEXT NOT NULL UNIQUE,
  token_family_id     TEXT NOT NULL,
  rotated_at          INTEGER,
  created_at          INTEGER NOT NULL,
  last_used_at        INTEGER NOT NULL,
  expires_at          INTEGER NOT NULL,
  revoked_at          INTEGER,
  ip_address          TEXT
);
CREATE INDEX IF NOT EXISTS idx_auth_sessions_user_id ON auth_sessions(user_id);
CREATE INDEX IF NOT EXISTS idx_auth_sessions_family ON auth_sessions(token_family_id);
CREATE INDEX IF NOT EXISTS idx_auth_sessions_expires ON auth_sessions(expires_at);

CREATE TABLE IF NOT EXISTS email_otp_codes (
  id            TEXT PRIMARY KEY,
  email         TEXT NOT NULL,
  code_hash     TEXT NOT NULL,
  purpose       TEXT NOT NULL DEFAULT 'login',
  user_id       TEXT,
  attempts      INTEGER NOT NULL DEFAULT 0,
  max_attempts  INTEGER NOT NULL DEFAULT 5,
  created_at    INTEGER NOT NULL,
  expires_at    INTEGER NOT NULL,
  consumed_at   INTEGER,
  request_ip    TEXT
);
CREATE INDEX IF NOT EXISTS idx_email_otp_email_created ON email_otp_codes(email, created_at);
CREATE INDEX IF NOT EXISTS idx_email_otp_expires ON email_otp_codes(expires_at);

CREATE TABLE IF NOT EXISTS oauth_states (
  state             TEXT PRIMARY KEY,
  provider          TEXT NOT NULL,
  code_verifier     TEXT NOT NULL,
  client_challenge  TEXT NOT NULL,
  client_state      TEXT NOT NULL,
  redirect_uri      TEXT NOT NULL,
  mode              TEXT NOT NULL DEFAULT 'login',
  link_user_id      TEXT,
  device_id         TEXT,
  platform          TEXT,
  device_name       TEXT,
  created_at        INTEGER NOT NULL,
  expires_at        INTEGER NOT NULL,
  consumed_at       INTEGER
);
CREATE INDEX IF NOT EXISTS idx_oauth_states_expires ON oauth_states(expires_at);

CREATE TABLE IF NOT EXISTS oauth_exchange_codes (
  code              TEXT PRIMARY KEY,
  user_id           TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  provider          TEXT NOT NULL,
  mode              TEXT NOT NULL DEFAULT 'login',
  client_challenge  TEXT NOT NULL,
  device_id         TEXT,
  platform          TEXT,
  device_name       TEXT,
  created_at        INTEGER NOT NULL,
  expires_at        INTEGER NOT NULL,
  consumed_at       INTEGER
);
CREATE INDEX IF NOT EXISTS idx_oauth_exchange_expires ON oauth_exchange_codes(expires_at);

CREATE TABLE IF NOT EXISTS user_hosts (
  user_id       TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  api_key_head  TEXT NOT NULL,
  label         TEXT,
  linked_at     INTEGER NOT NULL,
  last_seen_at  INTEGER NOT NULL,
  PRIMARY KEY (user_id, api_key_head)
);
CREATE INDEX IF NOT EXISTS idx_user_hosts_head ON user_hosts(api_key_head);

-- Phase 2 Billing & Entitlement Skeleton (Apple StoreKit 2 + Creem + Alipay)
CREATE TABLE IF NOT EXISTS billing_customers (
  id                    TEXT PRIMARY KEY,
  user_id               TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  provider              TEXT NOT NULL,
  external_customer_id  TEXT NOT NULL,
  created_at            INTEGER NOT NULL,
  UNIQUE(provider, external_customer_id)
);
CREATE INDEX IF NOT EXISTS idx_billing_customers_user ON billing_customers(user_id);

CREATE TABLE IF NOT EXISTS entitlements (
  user_id                   TEXT PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
  tier                      TEXT NOT NULL DEFAULT 'free',
  status                    TEXT NOT NULL DEFAULT 'none',
  provider                  TEXT,
  plan_id                   TEXT,
  auto_renew                INTEGER NOT NULL DEFAULT 0,
  trial_started_at          INTEGER,
  trial_ends_at             INTEGER,
  current_period_start      INTEGER,
  current_period_end        INTEGER,
  external_subscription_id  TEXT,
  updated_at                INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS billing_events (
  id            TEXT PRIMARY KEY,
  provider      TEXT NOT NULL,
  event_type    TEXT NOT NULL,
  user_id       TEXT,
  external_id   TEXT,
  payload_json  TEXT,
  processed_at  INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_billing_events_user ON billing_events(user_id);
