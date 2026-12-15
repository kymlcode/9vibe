package cc.ninevibe.android.look

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LookSettingsTest {
    private fun fresh(store: MemorySettingsStore = MemorySettingsStore()) = LookSettings(store) to store

    @Test fun defaultsAreTheIphones() {
        val (look, _) = fresh()
        assertEquals(LookSettings.AppearanceMode.System, look.appearanceMode)
        assertEquals("catppuccin-latte", look.dayThemeId); assertEquals("catppuccin-mocha", look.nightThemeId)
        assertEquals("t3-code", look.lightAppPresetId); assertEquals("t3-code", look.darkAppPresetId)
        assertEquals(14, look.fontSize)
        assertTrue(look.preserveNativeCliColors)
        assertTrue(look.notifyOnAgentDone); assertTrue(look.notifyOnAgentBlocked); assertTrue(look.notifySoundEnabled)
        assertEquals(listOf(11, 13, 14, 16, 18, 20), LookSettings.FONT_PRESETS)
    }

    @Test fun choicesAreKeptUnderTheIphonesKeys() {
        val (look, store) = fresh()
        look.chooseAppearanceMode(LookSettings.AppearanceMode.Night)
        look.assign(TerminalTheme.byId("dracula")!!, LookSettings.Slot.Night)
        look.assign(TerminalTheme.byId("ayu-dark")!!, LookSettings.Slot.Day)
        look.assignAppPreset("ocean", LookSettings.Slot.Night)
        look.assignAppPreset("grove", LookSettings.Slot.Day)
        look.chooseFontSize(18); look.choosePreserveNativeCliColors(false)
        look.chooseNotifyOnAgentDone(false); look.chooseNotifyOnAgentBlocked(false); look.chooseNotifySoundEnabled(false)
        assertEquals("night", store.getString("terminalAppearanceMode"))
        assertEquals("dracula", store.getString("terminalNightThemeID")); assertEquals("ayu-dark", store.getString("terminalDayThemeID"))
        assertEquals("ocean", store.getString("appDarkThemePresetID")); assertEquals("grove", store.getString("appLightThemePresetID"))
        assertEquals(18f, store.getFloat("terminalFontSize", 0f)); assertFalse(store.getBoolean("terminalPreserveNativeCLIColors", true))
        assertFalse(store.getBoolean("notifyOnAgentDone", true)); assertFalse(store.getBoolean("notifyOnAgentBlocked", true)); assertFalse(store.getBoolean("notifySoundEnabled", true))
        // A new start reads them back.
        val again = LookSettings(store)
        assertEquals(LookSettings.AppearanceMode.Night, again.appearanceMode); assertEquals("dracula", again.nightThemeId); assertEquals(18, again.fontSize)
        assertEquals("ocean", again.darkAppPresetId); assertEquals("grove", again.lightAppPresetId); assertFalse(again.preserveNativeCliColors)
    }

    @Test fun anAppThemeForNoSlotTakesBothAndAnUnknownOneNone() {
        val (look, _) = fresh()
        look.assignAppPreset("iris")
        assertEquals("iris", look.lightAppPresetId); assertEquals("iris", look.darkAppPresetId)
        look.assignAppPreset("nonsense", LookSettings.Slot.Day)
        assertEquals("iris", look.lightAppPresetId)
    }

    @Test fun theFontSizeStaysBetweenTenAndTwentyTwo() {
        val (look, store) = fresh()
        look.chooseFontSize(3); assertEquals(10, look.fontSize)
        look.chooseFontSize(99); assertEquals(22, look.fontSize)
        store.putFloat("terminalFontSize", 500f)
        assertEquals("a stored size out of range reads as the default, as on the iPhone", 14, LookSettings(store).fontSize)
        store.putFloat("terminalFontSize", 2f)
        assertEquals(14, LookSettings(store).fontSize)
    }

    @Test fun unknownStoredIdsFallBackToTheDefaults() {
        val store = MemorySettingsStore().apply { putString("terminalDayThemeID", "gone"); putString("appDarkThemePresetID", "gone"); putString("terminalAppearanceMode", "weird") }
        val look = LookSettings(store)
        assertEquals("catppuccin-latte", look.dayThemeId); assertEquals("t3-code", look.darkAppPresetId); assertEquals(LookSettings.AppearanceMode.System, look.appearanceMode)
    }

    @Test fun theLookFollowsTheModeAndTheSystem() {
        val (look, _) = fresh()
        look.assignAppPreset("ocean", LookSettings.Slot.Night); look.assignAppPreset("ember", LookSettings.Slot.Day)
        look.assign(TerminalTheme.byId("dracula")!!, LookSettings.Slot.Night)
        look.systemIsLight = true
        assertTrue(look.isAppLight); assertEquals(AppThemePreset.byId("ember")!!.light, look.appTheme); assertEquals(look.dayTheme, look.activeTheme); assertEquals(LookSettings.Slot.Day, look.activeSlot)
        look.systemIsLight = false
        assertFalse(look.isAppLight); assertEquals(AppThemePreset.byId("ocean")!!.dark, look.appTheme); assertEquals("dracula", look.activeTheme.id); assertEquals("Ocean", look.activePresetName)
        look.chooseAppearanceMode(LookSettings.AppearanceMode.Day)
        assertTrue(look.isAppLight); assertEquals(look.dayTheme, look.activeTheme)
        look.chooseAppearanceMode(LookSettings.AppearanceMode.Night)
        assertFalse(look.isAppLight); assertEquals(look.nightTheme, look.activeTheme)
    }
}
