package cc.ninevibe.android.look

import java.util.Locale

/**
 * The languages of the app: the iPhone's `AppLanguage.all` (the 23 languages of the web app, Chinese in both scripts, and English).
 * Each is named in itself, so anyone finds theirs whatever the app is shown in. `id` is also the language tag the app is set to.
 */
object AppLanguages {
    data class Option(val id: String, val name: String)

    val all: List<Option> = listOf(
        Option("en", "English"), Option("zh-Hans", "简体中文"), Option("zh-Hant", "繁體中文"), Option("ja", "日本語"), Option("ko", "한국어"),
        Option("de", "Deutsch"), Option("es", "Español"), Option("fr", "Français"), Option("it", "Italiano"), Option("pt", "Português"),
        Option("nl", "Nederlands"), Option("sv", "Svenska"), Option("pl", "Polski"), Option("ru", "Русский"), Option("uk", "Українська"),
        Option("tr", "Türkçe"), Option("ar", "العربية"), Option("he", "עברית"), Option("fa", "فارسی"), Option("hi", "हिन्दी"),
        Option("th", "ไทย"), Option("vi", "Tiếng Việt"), Option("id", "Bahasa Indonesia"), Option("ms", "Bahasa Melayu"),
    )

    const val CHOICE_KEY = "appLanguage"

    fun name(id: String): String? = all.firstOrNull { it.id == id }?.name

    private val traditionalRegions = setOf("TW", "HK", "MO")
    private val legacyLanguages = mapOf("iw" to "he", "in" to "id", "ji" to "yi")

    /** The option a language tag stands for (`zh-CN` is Simplified, `zh-TW` Traditional, `pt-BR` Portuguese), or null when the app has none. */
    fun optionIdFor(tag: String): String? {
        val locale = Locale.forLanguageTag(tag.replace('_', '-'))
        val language = legacyLanguages[locale.language] ?: locale.language
        if (language.isEmpty()) return null
        if (language == "zh") {
            return when {
                locale.script == "Hant" -> "zh-Hant"
                locale.script == "Hans" -> "zh-Hans"
                locale.country in traditionalRegions -> "zh-Hant"
                else -> "zh-Hans"
            }
        }
        return all.firstOrNull { it.id == language }?.id
    }

    /** The language shown for the person's languages in order of preference: the first the app has, else English. */
    fun resolve(preferences: List<String>): String = preferences.firstNotNullOfOrNull { optionIdFor(it) } ?: "en"

    /** The language tag of the language shown, for the few texts written by hand. */
    fun tagFor(id: String): String = id

    /** True for the languages written from right to left; what shows another computer or code is kept left to right. */
    fun isRightToLeft(id: String): Boolean = id in setOf("ar", "he", "fa")
}
