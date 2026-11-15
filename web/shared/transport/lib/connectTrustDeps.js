// The real dependency set of acceptConnectResponse (connectTrust.js), in one place so a test can drive the same wiring
// the login hook uses. `verifyKey` is the HTTP call to the host's /api/verify-key, passed in by the caller.
import { getTrust, setTrust, hostFingerprint } from "./deviceTrust";
import { sealTail, pairingCheckOf } from "./tailSeal";

export const connectTrustDeps = (verifyKey) => ({
  getTrust,
  setTrust,
  pairingCheck: pairingCheckOf,   // keyed with the code's tail: what the code's last two characters are compared with
  fingerprint: hostFingerprint,   // unkeyed: only what a pin stores
  sealTail,
  verifyKey
});
