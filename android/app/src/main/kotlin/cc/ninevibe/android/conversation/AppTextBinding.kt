package cc.ninevibe.android.conversation

import android.content.Context
import cc.ninevibe.conversation.ConversationModel
import cc.ninevibe.conversation.FavoritesStore
import cc.ninevibe.transport.AppText
import cc.ninevibe.transport.RemoteAI
import org.json.JSONArray
import org.json.JSONObject
import cc.ninevibe.android.look.AppLanguages

/**
 * What the JVM modules need from the app: the translation of their English texts (the key is the English text, as on the iPhone)
 * and the favourite models kept on the device.
 */
object AppTextBinding {
    /**
     * Gives the JVM modules the texts of [languageId] (one of `AppLanguages`): `assets/apptext/<id>.json` maps their English text to
     * the translation, made from the iPhone's catalog by `shared/tools/gen-android-strings.mjs`. A text without a translation stays English.
     */
    fun install(context: Context, languageId: String) {
        AppText.languageTag = AppLanguages.tagFor(languageId)
        val table = if (languageId == "en") emptyMap() else load(context, languageId)
        AppText.lookup = { key -> table[key] ?: key }
        ConversationModel.favoritesStore = PrefsFavoritesStore(context.getSharedPreferences("settings", 0))
    }

    private fun load(context: Context, languageId: String): Map<String, String> = try {
        val json = JSONObject(context.assets.open("apptext/$languageId.json").bufferedReader(Charsets.UTF_8).use { it.readText() })
        json.keys().asSequence().associateWith { json.getString(it) }
    } catch (_: java.io.IOException) { emptyMap() }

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
