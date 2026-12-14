package cc.ninevibe.transport

import java.util.Locale

/** The AI cost and token statistics of the computer (`usage:get`, `host/features/quotaTracker/usageScanner.js`). */
class RemoteUsage(private val connection: () -> HostConnection?) {
    data class TokenTotals(
        val uncachedInputTokens: Long = 0, val cachedInputTokens: Long = 0, val cacheCreationTokens: Long = 0,
        val outputTokens: Long = 0, val reasoningTokens: Long = 0,
    ) { val totalTokens: Long get() = uncachedInputTokens + cachedInputTokens + cacheCreationTokens + outputTokens }

    data class CategoryCost(val input: Double, val cacheRead: Double, val cacheWrite: Double, val output: Double, val unsplit: Double)

    data class ProviderTotals(
        val provider: String, val tokens: TokenTotals, val totalTokens: Long, val costUsd: Double, val sessions: Int, val tokenShare: Double, val costShare: Double,
    ) {
        val displayName: String get() = displayName(provider)
    }

    data class PeriodValue(val totalTokens: Long, val costUsd: Double)

    data class PeriodTotals(val key: String, val dateMs: Double, val totalTokens: Long, val costUsd: Double, val byProvider: Map<String, PeriodValue>)

    data class ModelTotals(
        val provider: String, val model: String, val tokens: TokenTotals, val totalTokens: Long, val unpricedTokens: Long, val costUsd: Double,
        val cacheSavingsUsd: Double, val sessions: Int, val tokenShare: Double, val costShare: Double, val isCostUnknown: Boolean,
    ) { val id: String get() = "$provider:$model" }

    data class Summary(
        val windowDays: Int, val generatedAtMs: Double, val isHourly: Boolean, val tokens: TokenTotals, val totalTokens: Long, val costUsd: Double,
        val cacheSavingsUsd: Double, val unpricedShare: Double, val sessions: Int, val categoryCost: CategoryCost,
        val providers: List<ProviderTotals>, val periods: List<PeriodTotals>, val models: List<ModelTotals>, val scannedFiles: Int,
    )

    suspend fun fetch(windowDays: Int = 7, force: Boolean = false, timeoutMillis: Long = 25_000): Summary {
        val conn = connection() ?: throw HostError.NotAdmitted
        return parse(conn.request("usage:get", mapOf("windowDays" to windowDays, "force" to force), timeoutMillis))
    }

    companion object {
        fun displayName(provider: String): String = when (provider.lowercase()) {
            "claude" -> "Claude Code"; "codex" -> "Codex"; "antigravity" -> "Antigravity"; "opencode" -> "OpenCode"; "cursor" -> "Cursor"
            "grok" -> "Grok"; "gemini" -> "Gemini CLI"; "kimi" -> "Kimi Code"
            else -> provider.replaceFirstChar { it.uppercase() }
        }

        fun parse(reply: Any?): Summary {
            val dict = JsonMaps.mapOf(reply) ?: throw HostError.BadReply("Malformed usage:get reply")
            if (dict["success"] != true) throw HostError.BadReply(dict["error"] as? String ?: "usage:get failed")
            val gen = dbl(dict["generatedAt"]) ?: System.currentTimeMillis().toDouble()
            val providers = (JsonMaps.rows(dict["providers"]) ?: emptyList()).mapNotNull { row ->
                val p = (row["provider"] as? String)?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
                ProviderTotals(p, tokens(row["tokens"]), lng(row["totalTokens"]), dbl(row["costUsd"]) ?: 0.0, JsonMaps.int(row["sessions"]) ?: 0, dbl(row["tokenShare"]) ?: 0.0, dbl(row["costShare"]) ?: 0.0)
            }
            val periods = (JsonMaps.rows(dict["periods"]) ?: emptyList()).mapNotNull { row ->
                val key = (row["key"] as? String)?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
                val by = LinkedHashMap<String, PeriodValue>()
                JsonMaps.mapOf(row["byProvider"])?.forEach { (k, v) -> JsonMaps.mapOf(v)?.let { d -> by[k] = PeriodValue(lng(d["totalTokens"]), dbl(d["costUsd"]) ?: 0.0) } }
                PeriodTotals(key, dbl(row["dateMs"]) ?: gen, lng(row["totalTokens"]), dbl(row["costUsd"]) ?: 0.0, by)
            }
            val models = (JsonMaps.rows(dict["models"]) ?: emptyList()).mapNotNull { row ->
                val p = row["provider"] as? String ?: return@mapNotNull null
                val m = (row["model"] as? String)?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
                ModelTotals(p, m, tokens(row["tokens"]), lng(row["totalTokens"]), lng(row["unpricedTokens"]), dbl(row["costUsd"]) ?: 0.0, dbl(row["cacheSavingsUsd"]) ?: 0.0,
                    JsonMaps.int(row["sessions"]) ?: 0, dbl(row["tokenShare"]) ?: 0.0, dbl(row["costShare"]) ?: 0.0, row["isCostUnknown"] == true)
            }
            val cat = JsonMaps.mapOf(dict["categoryCost"])
            return Summary(
                JsonMaps.int(dict["windowDays"]) ?: 7, gen, dict["isHourly"] == true, tokens(dict["tokens"]), lng(dict["totalTokens"]), dbl(dict["costUsd"]) ?: 0.0,
                dbl(dict["cacheSavingsUsd"]) ?: 0.0, dbl(dict["unpricedShare"]) ?: 0.0, JsonMaps.int(dict["sessions"]) ?: 0,
                CategoryCost(dbl(cat?.get("input")) ?: 0.0, dbl(cat?.get("cacheRead")) ?: 0.0, dbl(cat?.get("cacheWrite")) ?: 0.0, dbl(cat?.get("output")) ?: 0.0, dbl(cat?.get("unsplit")) ?: 0.0),
                providers, periods, models, JsonMaps.int(dict["scannedFiles"]) ?: 0,
            )
        }

        private fun tokens(raw: Any?): TokenTotals {
            val d = JsonMaps.mapOf(raw) ?: return TokenTotals()
            return TokenTotals(lng(d["uncachedInputTokens"]), lng(d["cachedInputTokens"]), lng(d["cacheCreationTokens"]), lng(d["outputTokens"]), lng(d["reasoningTokens"]))
        }

        private fun lng(raw: Any?): Long = (raw as? Number)?.toLong() ?: 0L
        private fun dbl(raw: Any?): Double? = (raw as? Number)?.toDouble()?.takeIf { it.isFinite() }

        fun formatTokens(count: Long): String {
            val d = count.toDouble()
            return when {
                d >= 1_000_000_000 -> String.format(Locale.US, "%.2fB", d / 1_000_000_000)
                d >= 1_000_000 -> String.format(Locale.US, "%.1fM", d / 1_000_000)
                d >= 10_000 -> String.format(Locale.US, "%.0fK", d / 1_000)
                d >= 1_000 -> String.format(Locale.US, "%.1fK", d / 1_000)
                else -> "$count"
            }
        }

        fun formatUsd(usd: Double): String = when {
            usd == 0.0 -> "$0.00"
            usd < 0.01 -> String.format(Locale.US, "$%.4f", usd)
            usd >= 1000 -> "$" + String.format(Locale.US, "%,.0f", usd)
            else -> String.format(Locale.US, "$%.2f", usd)
        }

        fun formatPercent(ratio: Double): String {
            val pct = ratio * 100
            if (pct > 0 && pct < 1) return "<1%"
            return String.format(Locale.US, "%.0f%%", Math.round(pct).toDouble())
        }
    }
}
