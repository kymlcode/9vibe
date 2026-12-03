-- Store PKCE-protected OAuth completion outcome on oauth_states so native apps can recover via POST /api/auth/oauth/poll
-- whenever a browser tab/sheet stays open after password/2FA login or a proxy blocks localhost callbacks.
ALTER TABLE oauth_states ADD COLUMN result_code TEXT;
ALTER TABLE oauth_states ADD COLUMN result_error TEXT;
ALTER TABLE oauth_states ADD COLUMN result_error_description TEXT;
CREATE INDEX IF NOT EXISTS idx_oauth_states_client_state ON oauth_states(client_state, created_at);
