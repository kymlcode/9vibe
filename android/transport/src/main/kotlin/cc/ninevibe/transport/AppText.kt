package cc.ninevibe.transport

/**
 * The texts the JVM modules put in front of a person (an error from the host is shown as it came). The key is the English
 * text, with `%s` where a value goes, as on the iPhone (`AppText.string`); the app installs [lookup] to translate it.
 */
object AppText {
    @Volatile var lookup: (String) -> String = { it }

    /** The language tag the app shows (`en`, `zh-CN`, `zh-Hant`...), for the few strings written out by hand. */
    @Volatile var languageTag: String = "en"

    fun string(key: String): String = lookup(key)

    fun string(key: String, vararg args: Any?): String = String.format(lookup(key), *args)
}
