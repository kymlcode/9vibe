package cc.ninevibe.android.conversation

import android.content.Context
import cc.ninevibe.conversation.ConversationModel
import cc.ninevibe.conversation.FavoritesStore
import cc.ninevibe.transport.AppText
import cc.ninevibe.transport.RemoteAI
import org.json.JSONArray
import org.json.JSONObject
import java.util.Locale

/**
 * What the JVM modules need from the app: the translation of their English texts (the key is the English text, as on the iPhone)
 * and the favourite models kept on the device.
 */
object AppTextBinding {
    private val zh: Map<String, String> = mapOf(
        "%s is currently unavailable." to "%s 当前不可用。", "An error occurred." to "发生错误。",
        "Conversation rewind is not supported." to "不支持回退对话。", "Could not attach structured AI session to rewind." to "无法连接结构化 AI 会话以进行回退。",
        "Diff" to "差异", "Effort: %s" to "强度：%s", "Engine: %s" to "引擎：%s", "Environment OK." to "环境正常。", "Error" to "错误",
        "File change" to "文件改动", "Implementation Plan" to "实施计划", "Mode: %s" to "模式：%s", "Model: %s" to "模型：%s",
        "Not connected to the computer." to "未连接到电脑。", "Output" to "输出", "Running %s diagnostics…" to "正在运行 %s 诊断…",
        "Session ID: %s" to "会话 ID：%s", "Stop the current turn before switching providers." to "请先停止当前回复，再切换厂商。",
        "Structured AI" to "结构化 AI", "Switched session to Plan mode." to "已将会话切换到计划模式。",
        "This agent does not support rewinding conversation turns yet." to "该代理暂不支持回退对话轮次。", "Unsupported provider: %s" to "不支持的厂商：%s",
        "Working directory: %s" to "工作目录：%s", "default" to "默认", "Project" to "项目", "Personal" to "个人",
        "Switch active model" to "切换当前模型", "Compact conversation context" to "压缩对话上下文", "Clear conversation history" to "清除对话记录",
        "Switch to plan mode" to "切换到计划模式", "Review recent code changes" to "审查最近的代码改动", "Show session token usage & cost" to "显示本次会话的 token 用量与费用",
        "Show CLI session status" to "显示 CLI 会话状态", "Check CLI installation & health" to "检查 CLI 安装与运行状况", "Switch Codex model & reasoning effort" to "切换 Codex 模型与推理强度",
        "Start a fresh conversation" to "开始新对话", "Review working tree diff" to "审查工作区差异", "Toggle planning mode" to "开关计划模式",
        "Show active session status" to "显示当前会话状态", "Check Codex environment" to "检查 Codex 环境", "Switch Antigravity model" to "切换 Antigravity 模型",
        "Plan changes before executing" to "先规划修改再执行", "Check Antigravity CLI health" to "检查 Antigravity CLI 运行状况", "Clear conversation output" to "清除对话输出",
        "Show session status" to "显示会话状态",
    )

    fun install(context: Context) {
        val lang = Locale.getDefault()
        AppText.languageTag = lang.toLanguageTag()
        AppText.lookup = if (lang.language == "zh") { key -> zh[key] ?: key } else { key -> key }
        ConversationModel.favoritesStore = PrefsFavoritesStore(context.getSharedPreferences("settings", 0))
    }

    /** The iPhone's `tao.favoriteModels.v1`: a JSON list of engine and model. */
    private class PrefsFavoritesStore(private val prefs: android.content.SharedPreferences) : FavoritesStore {
        override fun load(): List<RemoteAI.FavoriteModel> {
            val raw = prefs.getString(KEY, null) ?: return emptyList()
            return try {
                val a = JSONArray(raw)
                (0 until a.length()).mapNotNull { a.optJSONObject(it) }.map { RemoteAI.FavoriteModel(it.optString("engine"), it.optString("model")) }
            } catch (_: org.json.JSONException) { emptyList() }
        }

        override fun save(favorites: List<RemoteAI.FavoriteModel>) {
            val a = JSONArray()
            favorites.forEach { a.put(JSONObject().put("engine", it.engine).put("model", it.model)) }
            prefs.edit().putString(KEY, a.toString()).apply()
        }

        private companion object { const val KEY = "tao.favoriteModels.v1" }
    }
}
