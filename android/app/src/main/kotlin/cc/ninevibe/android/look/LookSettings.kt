package cc.ninevibe.android.look

import android.content.SharedPreferences
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue

/** Where the settings are kept: the app's `settings` preferences on a phone, memory in a test. */
interface SettingsStore {
    fun getString(key: String): String?
    fun putString(key: String, value: String?)
    fun getBoolean(key: String, default: Boolean): Boolean
    fun putBoolean(key: String, value: Boolean)
    fun getFloat(key: String, default: Float): Float
    fun putFloat(key: String, value: Float)
}

class PrefsSettingsStore(private val prefs: SharedPreferences) : SettingsStore {
    override fun getString(key: String): String? = prefs.getString(key, null)
    override fun putString(key: String, value: String?) { prefs.edit().apply { if (value == null) remove(key) else putString(key, value) }.apply() }
    override fun getBoolean(key: String, default: Boolean) = prefs.getBoolean(key, default)
    override fun putBoolean(key: String, value: Boolean) { prefs.edit().putBoolean(key, value).apply() }
    override fun getFloat(key: String, default: Float) = prefs.getFloat(key, default)
    override fun putFloat(key: String, value: Float) { prefs.edit().putFloat(key, value).apply() }
}

class MemorySettingsStore : SettingsStore {
    val values = mutableMapOf<String, Any?>()
    override fun getString(key: String) = values[key] as? String
    override fun putString(key: String, value: String?) { if (value == null) values.remove(key) else values[key] = value }
    override fun getBoolean(key: String, default: Boolean) = values[key] as? Boolean ?: default
    override fun putBoolean(key: String, value: Boolean) { values[key] = value }
    override fun getFloat(key: String, default: Float) = values[key] as? Float ?: default
    override fun putFloat(key: String, value: Float) { values[key] = value }
}

/**
 * The iPhone's `TerminalSettings`: the app's colour scheme (system, day or night), its theme preset for each of day and night,
 * the terminal palette for each, the terminal font size, and the switches of the task alerts. The keys are the iPhone's.
 */
class LookSettings(private val store: SettingsStore) {
    enum class AppearanceMode(val raw: String) { System("system"), Day("day"), Night("night") }
    enum class Slot { Day, Night }

    var appearanceMode by mutableStateOf(AppearanceMode.entries.firstOrNull { it.raw == store.getString(MODE_KEY) } ?: AppearanceMode.System)
        private set
    var dayThemeId by mutableStateOf(TerminalTheme.byId(store.getString(DAY_THEME_KEY))?.id ?: TerminalTheme.DEFAULT_DAY_ID)
        private set
    var nightThemeId by mutableStateOf(TerminalTheme.byId(store.getString(NIGHT_THEME_KEY))?.id ?: TerminalTheme.DEFAULT_NIGHT_ID)
        private set
    var lightAppPresetId by mutableStateOf(AppThemePreset.byId(store.getString(LIGHT_PRESET_KEY))?.id ?: AppThemePreset.DEFAULT_ID)
        private set
    var darkAppPresetId by mutableStateOf(AppThemePreset.byId(store.getString(DARK_PRESET_KEY))?.id ?: AppThemePreset.DEFAULT_ID)
        private set
    /** Terminal themes colour the window, the caret and the selection, while the agents' own text colours stay readable. */
    var preserveNativeCliColors by mutableStateOf(store.getBoolean(PRESERVE_KEY, true))
        private set
    var fontSize by mutableStateOf(readFontSize())
        private set
    var notifyOnAgentDone by mutableStateOf(store.getBoolean(NOTIFY_DONE_KEY, true))
        private set
    var notifyOnAgentBlocked by mutableStateOf(store.getBoolean(NOTIFY_BLOCKED_KEY, true))
        private set
    var notifySoundEnabled by mutableStateOf(store.getBoolean(NOTIFY_SOUND_KEY, true))
        private set

    /** Whether the system is in its light look; set from the composition. */
    var systemIsLight by mutableStateOf(false)

    private fun readFontSize(): Int {
        val saved = store.getFloat(FONT_SIZE_KEY, 0f)
        return if (saved >= MIN_FONT_SIZE && saved <= MAX_FONT_SIZE) saved.toInt() else DEFAULT_FONT_SIZE
    }

    val dayTheme: TerminalTheme get() = TerminalTheme.byId(dayThemeId)!!
    val nightTheme: TerminalTheme get() = TerminalTheme.byId(nightThemeId)!!
    val lightAppPreset: AppThemePreset get() = AppThemePreset.byId(lightAppPresetId)!!
    val darkAppPreset: AppThemePreset get() = AppThemePreset.byId(darkAppPresetId)!!

    /** Whether the app's own surfaces are in the day (light) look now. */
    val isAppLight: Boolean get() = when (appearanceMode) {
        AppearanceMode.System -> systemIsLight
        AppearanceMode.Day -> true
        AppearanceMode.Night -> false
    }

    /** The palette of the app's surfaces now. */
    val appTheme: AppTheme get() = if (isAppLight) lightAppPreset.light else darkAppPreset.dark

    /** The terminal palette every terminal shows now. */
    val activeTheme: TerminalTheme get() = when (appearanceMode) {
        AppearanceMode.System -> if (systemIsLight) dayTheme else nightTheme
        AppearanceMode.Day -> dayTheme
        AppearanceMode.Night -> nightTheme
    }

    val activeSlot: Slot get() = if (isAppLight) Slot.Day else Slot.Night

    /** The name of the app theme that is showing, the detail of the Appearance row. */
    val activePresetName: String get() = if (isAppLight) lightAppPreset.name else darkAppPreset.name

    fun chooseAppearanceMode(mode: AppearanceMode) { appearanceMode = mode; store.putString(MODE_KEY, mode.raw) }

    fun assign(theme: TerminalTheme, slot: Slot) = when (slot) {
        Slot.Day -> { dayThemeId = theme.id; store.putString(DAY_THEME_KEY, theme.id) }
        Slot.Night -> { nightThemeId = theme.id; store.putString(NIGHT_THEME_KEY, theme.id) }
    }

    /** Picks an app theme for one of day and night, or for both when [slot] is null. An unknown id changes nothing. */
    fun assignAppPreset(presetId: String, slot: Slot? = null) {
        val valid = AppThemePreset.byId(presetId)?.id ?: return
        if (slot != Slot.Night) { lightAppPresetId = valid; store.putString(LIGHT_PRESET_KEY, valid) }
        if (slot != Slot.Day) { darkAppPresetId = valid; store.putString(DARK_PRESET_KEY, valid) }
    }

    fun chooseFontSize(size: Int) {
        fontSize = size.coerceIn(MIN_FONT_SIZE, MAX_FONT_SIZE)
        store.putFloat(FONT_SIZE_KEY, fontSize.toFloat())
    }

    fun choosePreserveNativeCliColors(on: Boolean) { preserveNativeCliColors = on; store.putBoolean(PRESERVE_KEY, on) }
    fun chooseNotifyOnAgentDone(on: Boolean) { notifyOnAgentDone = on; store.putBoolean(NOTIFY_DONE_KEY, on) }
    fun chooseNotifyOnAgentBlocked(on: Boolean) { notifyOnAgentBlocked = on; store.putBoolean(NOTIFY_BLOCKED_KEY, on) }
    fun chooseNotifySoundEnabled(on: Boolean) { notifySoundEnabled = on; store.putBoolean(NOTIFY_SOUND_KEY, on) }

    companion object {
        const val MIN_FONT_SIZE = 10
        const val MAX_FONT_SIZE = 22
        const val DEFAULT_FONT_SIZE = 14
        /** The sizes the quick buttons of the font page set. */
        val FONT_PRESETS = listOf(11, 13, 14, 16, 18, 20)

        const val DAY_THEME_KEY = "terminalDayThemeID"
        const val NIGHT_THEME_KEY = "terminalNightThemeID"
        const val LIGHT_PRESET_KEY = "appLightThemePresetID"
        const val DARK_PRESET_KEY = "appDarkThemePresetID"
        const val MODE_KEY = "terminalAppearanceMode"
        const val FONT_SIZE_KEY = "terminalFontSize"
        const val PRESERVE_KEY = "terminalPreserveNativeCLIColors"
        const val NOTIFY_DONE_KEY = "notifyOnAgentDone"
        const val NOTIFY_BLOCKED_KEY = "notifyOnAgentBlocked"
        const val NOTIFY_SOUND_KEY = "notifySoundEnabled"
    }
}
