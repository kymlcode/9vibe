package cc.ninevibe.android.look

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class AppLanguagesTest {
    @Test fun theListIsTheIphonesInTheSameOrderWithTheSameNames() {
        val swift = listOf("../../ios/App/Sources/Model/AppLanguage.swift", "../ios/App/Sources/Model/AppLanguage.swift").map(::File).first { it.exists() }.readText()
        val body = swift.substringAfter("static let all: [Option] = [").substringBefore("\n    ]")
        val parsed = Regex("""Option\(id: "([^"]+)", name: "([^"]+)"\)""").findAll(body).map { it.groupValues[1] to it.groupValues[2] }.toList()
        assertEquals(24, parsed.size)
        assertEquals(parsed, AppLanguages.all.map { it.id to it.name })
        assertEquals(swift.substringAfter("static let choiceKey = \"").substringBefore("\""), AppLanguages.CHOICE_KEY)
    }

    @Test fun chineseTagsPickTheScript() {
        assertEquals("zh-Hans", AppLanguages.optionIdFor("zh-CN")); assertEquals("zh-Hans", AppLanguages.optionIdFor("zh")); assertEquals("zh-Hans", AppLanguages.optionIdFor("zh-SG"))
        assertEquals("zh-Hant", AppLanguages.optionIdFor("zh-TW")); assertEquals("zh-Hant", AppLanguages.optionIdFor("zh-HK")); assertEquals("zh-Hant", AppLanguages.optionIdFor("zh-MO"))
        assertEquals("zh-Hant", AppLanguages.optionIdFor("zh-Hant")); assertEquals("zh-Hans", AppLanguages.optionIdFor("zh-Hans-CN")); assertEquals("zh-Hant", AppLanguages.optionIdFor("zh_TW"))
        assertEquals("zh-Hans", AppLanguages.optionIdFor("zh-Hans-HK"))
    }

    @Test fun regionsAndOldCodesReachTheirLanguage() {
        assertEquals("pt", AppLanguages.optionIdFor("pt-BR")); assertEquals("en", AppLanguages.optionIdFor("en-GB")); assertEquals("de", AppLanguages.optionIdFor("de-AT"))
        assertEquals("he", AppLanguages.optionIdFor("iw")); assertEquals("id", AppLanguages.optionIdFor("in")); assertEquals("id", AppLanguages.optionIdFor("in-ID"))
        assertNull(AppLanguages.optionIdFor("sw")); assertNull(AppLanguages.optionIdFor("")); assertNull(AppLanguages.optionIdFor("xx-YY"))
    }

    @Test fun theFirstLanguageTheAppHasWinsElseEnglish() {
        assertEquals("de", AppLanguages.resolve(listOf("sw", "de-DE", "fr")))
        assertEquals("en", AppLanguages.resolve(listOf("sw", "yo")))
        assertEquals("en", AppLanguages.resolve(emptyList()))
    }

    @Test fun rightToLeftLanguages() {
        listOf("ar", "he", "fa").forEach { assertTrue(AppLanguages.isRightToLeft(it)) }
        listOf("en", "zh-Hans", "ja", "de").forEach { assertFalse(AppLanguages.isRightToLeft(it)) }
    }

    private fun language(applied: MutableList<String>, system: List<String> = listOf("en-US"), store: MemorySettingsStore = MemorySettingsStore(), calls: MutableList<String?> = mutableListOf()) =
        AppLanguage(store, { applied.toList() }, { id -> calls += id; applied.clear(); if (id != null) applied += id }, { system })

    @Test fun followsTheSystemUntilOnePicked() {
        val calls = mutableListOf<String?>()
        val lang = language(mutableListOf(), system = listOf("fr-FR", "en"), calls = calls)
        assertNull(lang.choice); assertEquals("fr", lang.code); assertEquals("Français", lang.systemName); assertNull(lang.choiceName)
        lang.pick("ja")
        assertEquals("ja", lang.choice); assertEquals("ja", lang.code); assertEquals("日本語", lang.choiceName); assertEquals(listOf<String?>("ja"), calls)
        lang.pick("ja"); assertEquals("the same pick does nothing again", 1, calls.size)
        lang.pick(null)
        assertNull(lang.choice); assertEquals("fr", lang.code); assertEquals(listOf("ja", null), calls)
    }

    @Test fun anUnknownPickIsIgnoredAndTheStoredPickFollowsWhatTheSystemHolds() {
        val store = MemorySettingsStore()
        val lang = language(mutableListOf(), store = store)
        lang.pick("klingon"); assertNull(lang.choice)
        lang.pick("zh-Hant"); assertEquals("zh-Hant", store.getString("appLanguage"))
        // The system's own per-app setting changed it to German while the app was away.
        val after = language(mutableListOf("de"), store = store)
        assertEquals("de", after.choice); assertEquals("de", store.getString("appLanguage"))
        // A pick the system no longer holds is gone too.
        val gone = language(mutableListOf(), store = store)
        assertNull(gone.choice); assertNull(store.getString("appLanguage"))
    }
}
