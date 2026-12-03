-- Cloud Connect pairing-gate metadata: records when a user and/or host completed their first QR mobile pairing
-- so subsequent devices signing into the same TAO account can auto-connect without scanning a QR code.

ALTER TABLE users ADD COLUMN first_mobile_paired_at INTEGER;
ALTER TABLE user_hosts ADD COLUMN first_qr_paired_at INTEGER;
