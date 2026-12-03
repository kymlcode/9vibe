-- Cached user avatar bytes stored on the self-hosted backend so avatars load fast and reliably across regions.
ALTER TABLE users ADD COLUMN avatar_blob BLOB;
ALTER TABLE users ADD COLUMN avatar_mime TEXT;
ALTER TABLE users ADD COLUMN avatar_updated_at INTEGER;
