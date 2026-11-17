import { browserFetch } from "../../lib/constants.js";
import { createLogger } from "../../lib/logger.js";
import { getHostPublicKeyB64, getHostX25519PublicKeyB64, sessionMutationAuth } from "../../lib/hostKey.js";
import { pairingCheckOf } from "../../lib/tailSeal.js";
import { headOf } from "./apiKey.js";
import { setActivePairing, getActivePairing, generatePairingTail } from "../../lib/pairingCode.js";

const logger = createLogger("session");
const TEMP_KEY_EXPIRY_MINUTES = 30;

/**
 * Create temp key on Worker for API key.
 * The returned { tempKey, oneTimeKey, fp2, expiresAt } carries the bare 6-char
 * tempKey (what clients send to the Worker) and the full pairing code
 * "TEMPKEY + TAIL + CHECK" = 6 + 2 + 2 = 10 characters (what the user sees and
 * what rides the QR fragment):
 *   TEMPKEY  routes to this host at the Worker
 *   TAIL     proves to the host that the person holds the code (never leaves this machine except on screen)
 *   CHECK    (returned as `fp2`) HMAC of THIS host's two public keys keyed with the TAIL, see pairingCheckOf. Neither
 *            the TAIL nor the CHECK ever reaches the Worker, so a client can check the keys the Worker hands back
 *            against it and refuse a swapped key. 10 bits: a backend that knows the real keys but not the tail
 *            passes about 1% of attempts at best (docs/pairing-decision.md), and every miss is visible to the person.
 * @param {string} apiKey - API key
 * @param {string} workerUrl - Worker URL
 * @returns {Promise<{tempKey: string, oneTimeKey: string, expiresAt: number} | null>}
 */
export async function createTempKey(apiKey, workerUrl) {
  const mint = async () => {
    const response = await browserFetch(`${workerUrl}/api/temp-key/create`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify((() => {
        const fields = { apiKey: headOf(apiKey), expiryMinutes: TEMP_KEY_EXPIRY_MINUTES };
        return { ...fields, ...sessionMutationAuth(fields) };
      })())
    });

    if (!response.ok) {
      const error = await response.json().catch(() => null);
      throw new Error(error?.error || `HTTP ${response.status}`);
    }
    return response.json();
  };
  try {
    let data;
    try {
      data = await mint();
    } catch (err) {
      // A missing/dead session row kills every mint — re-register it once and
      // retry, else refreshing the code stays broken until the key is regenerated.
      logger.warn(`Temp key creation failed (${err.message}) — re-registering session`);
      if (!(await registerSession(apiKey, workerUrl))) throw err;
      data = await mint();
    }
    // The TAIL is minted here, with the code, and never leaves this machine
    // except on the user's screen — the Worker is handed the tempKey alone.
    // Same secret an API key carries, with the code's own lifetime.
    const tail = generatePairingTail();
    setActivePairing(data.tempKey, tail, data.expiresAt, workerUrl);
    // Keyed with the tail (see pairingCheckOf): the backend holds both public keys but not the tail.
    // The field keeps the name fp2 because the code layout and the clients' parsers call it that.
    const fp2 = pairingCheckOf(tail, getHostPublicKeyB64(), getHostX25519PublicKeyB64());
    // No separator: read and typed as one token (6 tempKey + 2 tail + 2 check)
    return { ...data, fp2, oneTimeKey: `${data.tempKey}${tail}${fp2}` };
  } catch (error) {
    // logger, not console: the TUI clears the screen and the reason would be lost
    logger.error(`Temp key creation failed: ${error?.message || error}`);
    return null;
  }
}

/** Connect URL for a pairing code.
 *
 *  The whole code (tempKey + tail + fp2) rides the FRAGMENT so it never reaches
 *  the server. Note the Worker holds both host public keys and can therefore
 *  compute fp2 itself: hiding fp2 from it is NOT what protects the pairing (see
 *  docs/pairing-decision.md, "What the unkeyed fp2 did not protect against" and its Fix section).
 *
 *  ?k= repeats just the tempKey for one reason: a web build that predates the
 *  fragment support reads only the query, and it sends that value to the Worker
 *  verbatim (no trimming), so it must see the bare 6-char key. Drop this once
 *  every client is on a build that parses the fragment. */
export function connectUrlOf(workerUrl, data) {
  if (!data?.tempKey) return `${workerUrl}/login`;
  return `${workerUrl}/login?k=${data.tempKey}#${data.oneTimeKey}`;
}

/**
 * Register (or refresh) the session row for a key. A key with no session row
 * resolves no tunnel, so every login with it fails — regenerating a key must
 * register it before the old one is replaced.
 * Only the HEAD is sent; the TAIL never reaches the Worker.
 * @returns {Promise<boolean>} true when the Worker accepted the key
 */
export async function registerSession(apiKey, workerUrl, tunnelUrl, previousKey) {
  try {
    const res = await browserFetch(`${workerUrl}/api/session/create`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      // The public half rides along so the Worker can demand a signature on
      // every later mutation of this row. The Worker will not swap a key it
      // already holds for a different one, unless a pairing code is live —
      // which is how a reinstalled host re-registers after losing hostKey.json.
      body: JSON.stringify({
        apiKey: headOf(apiKey),
        hostPublicKey: getHostPublicKeyB64(),
        hostX25519Key: getHostX25519PublicKeyB64(),
        tempKey: getActivePairing()?.tempKey || undefined
      })
    });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    // Carry the live tunnel over to the new key, else clients resolve nothing
    // until the next urlSync tick.
    if (tunnelUrl) {
      await browserFetch(`${workerUrl}/api/session/update`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          apiKey: headOf(apiKey), tunnelUrl,
          ...sessionMutationAuth({ apiKey: headOf(apiKey), tunnelUrl })
        })
      }).catch(() => {});
    }
    // Retire the replaced key only after the new one is live — a regenerated
    // key must actually revoke the old one, and leaving the row behind would
    // keep it usable (and pile up rows per machine).
    if (previousKey && headOf(previousKey) !== headOf(apiKey)) {
      await browserFetch(`${workerUrl}/api/session/delete`, {
        method: "DELETE",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          apiKey: headOf(previousKey),
          ...sessionMutationAuth({ apiKey: headOf(previousKey) })
        })
      }).catch(() => {});
    }
    return true;
  } catch (error) {
    logger.error(`Session registration failed: ${error?.message || error}`);
    return false;
  }
}
