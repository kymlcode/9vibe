package cc.ninevibe.android.look

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue

/**
 * The language the app is shown in: the system's, unless one is picked in the settings (the iPhone's `AppLanguage`).
 *
 * The pick is the app's own locale of the system (`AppCompatDelegate.setApplicationLocales`: Android 13 and later keeps it with the
 * system's per-app language setting, older versions in the app's own storage). The activity is made again with it at once, so every
 * string, the writing direction and the system's own dialogs change together. Because the system's settings can change it too, the
 * pick is read back from there at every start: the newer of the two wins, as on the iPhone.
 *
 * [readApplied] gives the languages set for the app (empty: follow the system), [apply] sets them, [systemLanguages] the person's
 * languages without the pick.
 */
class AppLanguage(
    private val store: SettingsStore,
    private val readApplied: () -> List<String>,
    private val apply: (String?) -> Unit,
    private val systemLanguages: () -> List<String>,
) {
    /** The pick; null follows the system. */
    var choice by mutableStateOf<String?>(null)
        private set
    /** The language shown: the pick, or the first of the system's languages the app has. */
    var code by mutableStateOf("en")
        private set

    init {
        choice = readApplied().firstNotNullOfOrNull { AppLanguages.optionIdFor(it) }
        // Written back so the stored pick is never older than the system's.
        if (store.getString(AppLanguages.CHOICE_KEY) != choice) store.putString(AppLanguages.CHOICE_KEY, choice)
        code = resolve(choice)
    }

    /** The picked language's own name; null when the app follows the system. */
    val choiceName: String? get() = choice?.let(AppLanguages::name)

    /** Shows the app in [newChoice] (null: the system's language) from now on. */
    fun pick(newChoice: String?) {
        val valid = newChoice?.takeIf { id -> AppLanguages.all.any { it.id == id } }
        if (valid == choice) return
        choice = valid
        code = resolve(valid)
        store.putString(AppLanguages.CHOICE_KEY, valid)
        apply(valid)
    }

    /** What "System" would show now, named in its own language. */
    val systemName: String? get() = AppLanguages.name(AppLanguages.resolve(systemLanguages()))

    private fun resolve(pick: String?): String = pick ?: AppLanguages.resolve(systemLanguages())
}
