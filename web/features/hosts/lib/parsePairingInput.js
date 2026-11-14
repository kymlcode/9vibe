// One-time pairing input → { tempKey, tail, fp2? }. A 6-char code routes to the host's
// temp key; the optional 2-char TAIL is the device's proof of the key it holds; the
// optional trailing 2-char FP2 is the host's key fingerprint (the host mints codes of
// 6 + 2 + 2 = 10 characters; 8-character codes from older hosts have no FP2).
// Shared by the login page and the in-app "add host" modal.
//
// FP2 is parsed here but the web client does not check it yet (it still trusts the host
// keys the Worker returns). The iOS app does check it: shared/protocol.md section 3b.
export function parsePairingInput(raw) {
  const str = String(raw || "").trim();
  const split = (code) => {
    const parsed = {
      tempKey: code.slice(0, 6).toUpperCase(),
      tail: code.slice(6, 8).toUpperCase()
    };
    if (code.length === 10) parsed.fp2 = code.slice(8, 10).toUpperCase();
    return parsed;
  };

  // FP2 alphabet is the 32-char confusable-free one (no I, O, 0, 1), see host/lib/tailSeal.js.
  const hashMatch = /#([A-NP-Z1-9]{6}-?[a-np-z1-9]{2}(?:-?[A-HJ-NP-Z2-9]{2})?)$/i.exec(str);
  if (hashMatch) return split(hashMatch[1].replace(/-/g, ""));

  const codeMatch = /^([A-NP-Z1-9]{6}-?[a-np-z1-9]{2}(?:-?[A-HJ-NP-Z2-9]{2})?)$/i.exec(str);
  if (codeMatch) return split(codeMatch[1].replace(/-/g, ""));

  const kMatch = /[?&]k=([A-NP-Z1-9]{6})(?:[^A-NP-Z1-9]|$)/i.exec(str);
  if (kMatch) return { tempKey: kMatch[1].toUpperCase() };
  if (/^[A-NP-Z1-9]{6}$/i.test(str)) return { tempKey: str.toUpperCase() };
  return null;
}
