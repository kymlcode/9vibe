// Host proof for the relay control leg. Mirrors host/lib/hostKey.js signRelayChallenge (docs/relay-design.md).
import crypto from "node:crypto";
import { RELAY_LABEL, RELAY_NONCE_BYTES } from "../constants.js";

const ED25519_SPKI_PREFIX = Buffer.from("302a300506032b6570032100", "hex");
export const RELAY_NONCE_PATTERN = /^[A-Za-z0-9_-]{43}$/;

export function newNonce() {
  return crypto.randomBytes(RELAY_NONCE_BYTES).toString("base64url");
}

// Length-prefixed fields, a label of its own: a signature made for a session mutation can never be a relay proof.
export function relayPayload(head, nonce) {
  const field = (v) => `${String(v).length}:${v}`;
  return `${RELAY_LABEL}|${field(head)}${field(nonce)}`;
}

export function verifyRelayProof(publicKeyB64, head, nonce, sigB64) {
  if (typeof sigB64 !== "string" || sigB64.length > 200) return false;
  const raw = Buffer.from(publicKeyB64, "base64");
  if (raw.length !== 32) return false;
  const key = crypto.createPublicKey({ key: Buffer.concat([ED25519_SPKI_PREFIX, raw]), format: "der", type: "spki" });
  return crypto.verify(null, Buffer.from(relayPayload(head, nonce), "utf8"), key, Buffer.from(sigB64, "base64"));
}
