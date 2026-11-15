// What the browser does with the host keys the backend returns from /api/connect.
//
// The backend is not trusted to name the host's keys: a pairing code carries FP2, 2 characters over a
// hash of both public keys, read off the host's own screen. A code with FP2 must match it; a host paired
// that way stays pinned and a later login must present exactly the pinned keys. A code without FP2
// (8 characters, older hosts) and a host never paired with one keep the old trust-on-first-use behaviour.
//
// Order matters more than the checks: nothing is written and nothing is sent to the backend-supplied
// tunnel URL until the keys are accepted, and the tail only goes to that URL sealed to an accepted key.

import { headOf } from "@/shared/utils/apiKey";

export const CONNECT_TRUST_ERROR = {
  fp2Mismatch: "pairing-fp2-mismatch",
  keysMissing: "host-keys-missing",
  keysChanged: "host-keys-changed",
  fp2Unavailable: "host-fp2-unavailable",
  sealUnsupported: "host-seal-unsupported",
  wrongTail: "wrong-key-tail"
};

// Body of POST /api/connect. Only what the backend routes on: never the TAIL and never FP2, which are the
// two secrets the keys it returns are checked against (it reads token, tempKey and apiKey, see connect/route.js).
export function connectRequestBody({ token, tempKey, apiKey } = {}) {
  const body = { apiKey: headOf(apiKey) };
  if (token) body.token = token;
  if (tempKey) body.tempKey = tempKey;
  return body;
}

// i18n key (under "login.") for a refusal marker, or null when the marker is something else.
export const connectTrustMessageKey = (error) => ({
  [CONNECT_TRUST_ERROR.fp2Mismatch]: "login.hostKeysMismatch",
  [CONNECT_TRUST_ERROR.keysMissing]: "login.hostKeysMissing",
  [CONNECT_TRUST_ERROR.keysChanged]: "login.hostKeysChanged",
  [CONNECT_TRUST_ERROR.fp2Unavailable]: "login.hostFp2Unavailable",
  [CONNECT_TRUST_ERROR.sealUnsupported]: "login.hostSealUnsupported"
}[error] || null);

// "Anchored" = stored by a verified pairing (fp2 present), as opposed to learned from the backend alone.
export const isAnchored = (trust) => !!(trust?.fp2 && trust?.hostPubKey && trust?.hostSealKey);

/**
 * Decide what to do with the keys from the backend. Pure apart from the two hash functions.
 * The code's check value is keyed with its tail (pairingCheck), so the backend, which holds both host public
 * keys but not the tail, cannot prepare substitute keys that pass. `fingerprint` (unkeyed, no secret) is only
 * what gets stored with the pin, because the RTC answer check compares against that form.
 * Returns { action: "pin" | "keep" | "tofu" | "refuse", keys?, reason? }.
 */
export async function decideHostKeys({ trust, codeFp2, tail, hostKeys, pairingCheck, fingerprint }) {
  const hasKeys = !!(hostKeys?.ed && hostKeys?.x);

  if (codeFp2) {
    if (!hasKeys) return { action: "refuse", reason: CONNECT_TRUST_ERROR.keysMissing };
    const computed = tail ? await pairingCheck(tail, hostKeys.ed, hostKeys.x) : undefined;
    // undefined = no tail to key it with (cannot happen for a parsed 10-character code): nothing to compare, so refuse.
    if (computed === undefined) return { action: "refuse", reason: CONNECT_TRUST_ERROR.fp2Mismatch };
    if (computed === null) return { action: "refuse", reason: CONNECT_TRUST_ERROR.fp2Unavailable };
    if (computed !== codeFp2) return { action: "refuse", reason: CONNECT_TRUST_ERROR.fp2Mismatch };
    const anchor = await fingerprint(hostKeys.ed, hostKeys.x);
    if (anchor == null) return { action: "refuse", reason: CONNECT_TRUST_ERROR.fp2Unavailable };
    return { action: "pin", keys: { hostPubKey: hostKeys.ed, hostSealKey: hostKeys.x, fp2: anchor } };
  }

  if (isAnchored(trust)) {
    const same = hostKeys?.ed === trust.hostPubKey && hostKeys?.x === trust.hostSealKey;
    return same ? { action: "keep" } : { action: "refuse", reason: CONNECT_TRUST_ERROR.keysChanged };
  }

  if (hostKeys?.x) return { action: "tofu", keys: { hostSealKey: hostKeys.x, hostPubKey: hostKeys.ed || null } };
  return { action: "tofu" };
}

/**
 * Handle the /api/connect answer. `deps` is injected so the order can be tested:
 *   getTrust(head), setTrust(head, patch), pairingCheck(tail, ed, x), fingerprint(ed, x), sealTail(tail, x), verifyKey(tunnelUrl, body)
 * Returns { ok: true, verified } or { ok: false, error }.
 * `verified` is true when the keys were accepted by FP2 or by an earlier pairing.
 */
export async function acceptConnectResponse({ head, tempKey, tail, fp2, data }, deps) {
  const decision = await decideHostKeys({
    trust: deps.getTrust(head),
    codeFp2: fp2 || null,
    tail: tail || null,
    hostKeys: data?.hostKeys,
    pairingCheck: deps.pairingCheck,
    fingerprint: deps.fingerprint
  });
  if (decision.action === "refuse") return { ok: false, error: decision.reason };

  const verified = decision.action === "pin" || decision.action === "keep";
  // A verified host gets the tail sealed only. A browser that cannot seal (no WebCrypto X25519) would end up
  // pinned to a host it can never log in to, or sending the tail in clear: refuse before writing anything.
  let sealed = null;
  if (verified && tail) {
    sealed = await deps.sealTail(tail, decision.keys?.hostSealKey || deps.getTrust(head)?.hostSealKey);
    if (!sealed) return { ok: false, error: CONNECT_TRUST_ERROR.sealUnsupported };
  }

  if (decision.keys) deps.setTrust(head, decision.keys);
  if (!data?.tunnelUrl || !(tail || tempKey)) return { ok: true, verified };

  // Tail pre-check against the host behind the backend-supplied URL.
  let body;
  if (verified) {
    body = { keyTailSealed: sealed || undefined, tempKey: tempKey || null };
  } else {
    body = { tail: tail || null, tempKey: tempKey || null };
  }
  const verdict = await deps.verifyKey(data.tunnelUrl, body);
  if (verdict === false) return { ok: false, error: CONNECT_TRUST_ERROR.wrongTail };
  return { ok: true, verified };
}
