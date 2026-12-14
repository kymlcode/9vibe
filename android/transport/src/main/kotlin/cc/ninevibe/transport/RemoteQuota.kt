package cc.ninevibe.transport

/** The live AI subscription quota of the computer (`quota:get`): Claude Code, Codex, Kimi Code and Grok CLI rolling windows. */
class RemoteQuota(private val connection: () -> HostConnection?) {
    data class Window(val usedPercent: Double, val windowMinutes: Int, val resetsAt: Double? = null) {
        val used: Double = usedPercent.coerceIn(0.0, 100.0)
        val remainingPercent: Double get() = maxOf(0.0, 100.0 - used)

        /** "2h 15m", "3d 4h", "< 1m"; null when unknown or past. */
        fun resetCountdown(nowMillis: Long = System.currentTimeMillis()): String? {
            val at = resetsAt?.takeIf { it.isFinite() && it > 0 } ?: return null
            val resetMs = if (at > 1e11) at else at * 1000
            val seconds = ((resetMs - nowMillis) / 1000).toLong()
            if (seconds <= 0) return null
            if (seconds < 60) return "< 1m"
            val minutes = seconds / 60; val hours = minutes / 60; val days = hours / 24
            if (days > 0) { val h = hours % 24; return if (h > 0) "${days}d ${h}h" else "${days}d" }
            if (hours > 0) { val m = minutes % 60; return if (m > 0) "${hours}h ${m}m" else "${hours}h" }
            return "${minutes}m"
        }
    }

    data class ProviderQuota(
        val provider: String, val status: Status, val error: String? = null,
        val session: Window? = null, val weekly: Window? = null, val monthly: Window? = null, val updatedAt: Double? = null,
    ) {
        enum class Status { Ok, Unavailable, Error }

        val hasAnyWindow: Boolean get() = session != null || weekly != null || monthly != null
        val displayName: String get() = when (provider.lowercase()) {
            "claude" -> "Claude Code"; "codex" -> "Codex"; "kimi" -> "Kimi Code"; "grok" -> "Grok CLI"
            else -> provider.replaceFirstChar { it.uppercase() }
        }
    }

    data class Snapshot(val providers: List<ProviderQuota>, val cachedAt: Double? = null)

    /** Asks for the host's cached or fresh quota snapshot. */
    suspend fun fetch(timeoutMillis: Long = 20_000): Snapshot {
        val conn = connection() ?: throw HostError.NotAdmitted
        return parse(conn.request("quota:get", emptyMap<String, Any?>(), timeoutMillis))
    }

    companion object {
        private val preferredOrder = listOf("claude", "codex", "kimi", "grok")

        fun parse(reply: Any?): Snapshot {
            val dict = JsonMaps.mapOf(reply) ?: throw HostError.BadReply("Malformed quota:get reply")
            if (dict["success"] != true) throw HostError.BadReply(dict["error"] as? String ?: "quota:get failed")
            val raw = JsonMaps.mapOf(dict["providers"]) ?: emptyMap()
            val list = ArrayList<ProviderQuota>()
            for ((key, value) in raw) {
                val row = JsonMaps.mapOf(value) ?: continue
                val name = (row["provider"] as? String)?.takeIf { it.isNotEmpty() } ?: key
                val status = when ((row["status"] as? String)?.lowercase()) { "ok" -> ProviderQuota.Status.Ok; "error" -> ProviderQuota.Status.Error; else -> ProviderQuota.Status.Unavailable }
                list.add(ProviderQuota(name, status, (row["error"] as? String)?.takeIf { it.isNotEmpty() }, window(row["session"]), window(row["weekly"]), window(row["monthly"]), double(row["updatedAt"])))
            }
            list.sortWith { l, r ->
                val li = preferredOrder.indexOf(l.provider.lowercase()).let { if (it < 0) Int.MAX_VALUE else it }
                val ri = preferredOrder.indexOf(r.provider.lowercase()).let { if (it < 0) Int.MAX_VALUE else it }
                if (li != ri) li.compareTo(ri) else l.provider.compareTo(r.provider, ignoreCase = true)
            }
            return Snapshot(list, double(dict["cachedAt"]))
        }

        private fun window(raw: Any?): Window? {
            val d = JsonMaps.mapOf(raw) ?: return null
            val used = double(d["usedPercent"])?.takeIf { it.isFinite() } ?: return null
            return Window(used, JsonMaps.int(d["windowMinutes"]) ?: 300, double(d["resetsAt"]))
        }

        internal fun double(raw: Any?): Double? = (raw as? Number)?.toDouble()?.takeIf { it.isFinite() }
    }
}
