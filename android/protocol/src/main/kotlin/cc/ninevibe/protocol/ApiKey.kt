package cc.ninevibe.protocol

/**
 * A session key as the host mints it: `sk-<machine8>-<rand8>-<rand8>` (shared/protocol.md section 3a). The first two
 * segments are the HEAD (routing, not secret); the third is the TAIL (the device secret). Same rules as
 * `host/cli/utils/apiKey.js`: machine id `[a-z0-9]{8}`, the random parts use a-z without `o` and 1-9 without `0`.
 */
data class ApiKey(val head: String, val tail: String?) {
    val hasTail: Boolean get() = tail != null

    /** Never the tail: this may end up in a log. */
    override fun toString() = "ApiKey(head=$head, tail=${if (tail == null) "none" else "•••"})"

    companion object {
        /** A full key or a bare HEAD; surrounding whitespace ignored, case folded. Anything else (a v1 key too) is null. */
        fun parse(text: String): ApiKey? {
            val parts = text.trim().lowercase().split("-")
            if ((parts.size != 3 && parts.size != 4) || parts[0] != "sk") return null
            if (parts[1].length != 8 || !parts[1].all(::isMachineChar)) return null
            if (parts[2].length != 8 || !parts[2].all(::isRandomChar)) return null
            if (parts.size == 4 && (parts[3].length != 8 || !parts[3].all(::isRandomChar))) return null
            return ApiKey("sk-${parts[1]}-${parts[2]}", if (parts.size == 4) parts[3] else null)
        }

        /** `sk-abcd1234-wxyzmnpq` for display: the HEAD only, or a placeholder. */
        fun masked(head: String): String = parse(head)?.takeIf { !it.hasTail }?.head ?: "sk-••••••••"

        private fun isMachineChar(c: Char) = c in 'a'..'z' || c in '0'..'9'
        private fun isRandomChar(c: Char) = (c in 'a'..'z' && c != 'o') || c in '1'..'9'
    }
}
