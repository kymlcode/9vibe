package cc.ninevibe.protocol

/**
 * What a person types, pastes or scans to pair with a host (shared/protocol.md section 3b): `TEMPKEY + TAIL + FP2`,
 * 6 + 2 + 2 characters. `tempKey` is the only part the backend sees; `tail` proves to the host that the person holds the
 * code; `fp2` is the code's check over the host's public keys, keyed with the tail ([HostFingerprint.pairingCheck]).
 *
 * Mirrors `web/features/hosts/lib/parsePairingInput.js` rule for rule (`shared/vectors/9vibe/pairing.json` holds that
 * parser's answers). An 8-character code from an older host has no `fp2`; refusing it is the caller's decision.
 */
data class PairingInput(val tempKey: String, val tail: String? = null, val fp2: String? = null) {
    /** Never the tail or the check (CLAUDE.md: neither is logged). */
    override fun toString() = "PairingInput(tempKey=$tempKey, tail=${if (tail == null) "none" else "••"}, check=${if (fp2 == null) "none" else "••"})"

    companion object {
        fun parse(raw: String): PairingInput? {
            val s = jsTrim(raw)
            // A link or fragment: the code is whatever follows the last '#' (a code never contains one).
            val hash = s.lastIndexOf('#')
            if (hash >= 0) code(s.substring(hash + 1))?.let { return it }
            code(s)?.let { return it }

            // A bare `?k=` / `&k=` link carries the temp key only.
            var i = 0
            while (i + 3 <= s.length) {
                if ((s[i] == '?' || s[i] == '&') && (s[i + 1] == 'k' || s[i + 1] == 'K') && s[i + 2] == '=') {
                    val from = i + 3
                    if (from + 6 <= s.length && s.substring(from, from + 6).all(::isTempKeyChar) &&
                        (from + 6 == s.length || !isTempKeyChar(s[from + 6]))
                    ) return PairingInput(upper(s.substring(from, from + 6)))
                }
                i++
            }
            if (s.length == 6 && s.all(::isTempKeyChar)) return PairingInput(upper(s))
            return null
        }

        /** 6 temp-key characters, an optional '-', 2 tail characters, then optionally ('-'?, 2 check characters). */
        private fun code(s: String): PairingInput? {
            var i = 0
            fun take(n: Int, ok: (Char) -> Boolean): String? {
                if (i + n > s.length || !s.substring(i, i + n).all(ok)) return null
                return s.substring(i, i + n).also { i += n }
            }
            fun dash() { if (i < s.length && s[i] == '-') i++ }

            val temp = take(6, ::isTempKeyChar) ?: return null
            dash()
            val tail = take(2, ::isTempKeyChar) ?: return null
            if (i == s.length) return PairingInput(upper(temp), upper(tail))
            dash()
            val fp = take(2, ::isFp2Char) ?: return null
            if (i != s.length) return null
            return PairingInput(upper(temp), upper(tail), upper(fp))
        }

        private fun isLetter(c: Char) = c in 'A'..'Z' || c in 'a'..'z'

        /** A-N, P-Z, 1-9 in either case: no O, no 0. */
        private fun isTempKeyChar(c: Char) = c in '1'..'9' || (isLetter(c) && c.lowercaseChar() != 'o')

        /** The check alphabet `ABCDEFGHJKLMNPQRSTUVWXYZ23456789`: no I, O, 0, 1, either case. */
        private fun isFp2Char(c: Char) = c in '2'..'9' || (isLetter(c) && c.lowercaseChar() != 'o' && c.lowercaseChar() != 'i')

        private fun upper(s: String) = String(CharArray(s.length) { val c = s[it]; if (c in 'a'..'z') c - 32 else c })

        /** JavaScript's `String.prototype.trim` (WhiteSpace + LineTerminator). */
        private fun jsTrim(raw: String): String {
            fun isSpace(c: Char) = when (c.code) {
                in 0x09..0x0D, 0x20, 0xA0, 0x1680, in 0x2000..0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF -> true
                else -> false
            }
            return raw.trimStart(::isSpace).trimEnd(::isSpace)
        }
    }
}
