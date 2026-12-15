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
        // Files and Git (A9): the iPhone's own Chinese.
        "Repository" to "代码仓库",
        "Staged all changes" to "已暂存全部更改",
        "Committed changes" to "已提交更改",
        "Pulled latest changes" to "已拉取最新更改",
        "Pushed to remote" to "已推送到远程",
        "Discarded changes" to "已放弃更改",
        "Switched to %s" to "已切换至分支 %s",
        "This folder is not a Git repository." to "当前文件夹不是 Git 仓库。",
        "The computer refused access to this repository." to "电脑拒绝访问该仓库。",
        "The folder has changes you have not seen yet. Look at it again before deleting it." to "该文件夹中出现了你还没看到的新改动。请重新查看后再删除。",
        "Git operation failed." to "Git 操作失败。",
        "The computer could not tell whether the folder has changes. It is only deleted when it has none." to "电脑无法判断该文件夹是否有改动。只有在没有改动时才会删除。",
        "All changes in the folder are committed. Files git ignores, like .env, are deleted too." to "文件夹中的改动都已提交。git 忽略的文件（如 .env）也会一并删除。",
        "Changes that are in no commit and will be lost: %s. Files git ignores, like .env, are deleted too." to "尚未提交、删除后会丢失的改动：%s 处。git 忽略的文件（如 .env）也会一并删除。",
        "Commits that exist only on the branch %s: %s. The branch stays." to "仅存在于分支 %s 上的提交：%s 个。该分支会保留。",
        "Commits that are on no branch: %s. They are kept on a new branch." to "不属于任何分支的提交：%s 个。它们会保留在一个新分支上。",
        "These sessions also run in the folder and end: %s" to "以下会话也在该文件夹中运行，会一并结束：%s",
        "Enter a commit message." to "请输入提交说明。",
        // Port page (A10): the first two and the timeout are the iPhone's own Chinese; the rest has no iPhone counterpart (hand-written).
        "Blocked request outside allowed port" to "已拦截允许端口之外的请求",
        "External navigation blocked: %s" to "已阻止外部跳转：%s",
        "The computer did not answer in time." to "电脑没有及时响应。",
        "Port must be between 1024 and 65535." to "端口号必须在 1024 到 65535 之间。",
        "The body of this %s request could not be captured, so it was not sent." to "无法获取此 %s 请求的内容，因此未发送。",
        "This page was the answer to a form. It cannot be sent again from here: go back to the form and submit it once more." to "此页面是表单提交后的结果，无法从这里再次发送：请回到表单重新提交。",
        "Unexpected response (%s)" to "意外的响应（%s）",
        "Too many redirects" to "重定向次数过多",
        "Request failed" to "请求失败",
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
