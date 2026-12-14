package cc.ninevibe.android.desktop

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PinyinImeTest {
    private fun texts(raw: String, limit: Int = 36) = PinyinIme.candidates(raw, limit).map { it.text }

    @Test fun preeditGetsApostrophes() {
        assertEquals("ni'hao", PinyinIme.formattedPreedit("nihao"))
        assertEquals("ni'hao", PinyinIme.formattedPreedit("NiHao"))
        assertEquals("", PinyinIme.formattedPreedit(""))
    }

    @Test fun exactPhraseComesFirst() {
        val c = PinyinIme.candidates("nihao")
        assertEquals("你好", c.first().text)
        assertEquals(5, c.first().consumedChars)
        assertEquals("拟好", c[1].text)
        assertEquals("远程桌面", PinyinIme.candidates("yuanchengzhuomian").first().text)
    }

    @Test fun abbreviationMatches() {
        val c = texts("nh")
        assertEquals("你好", c.first())
        assertTrue(c.contains("您好"))
        assertEquals("远程桌面", texts("yczm").first())
    }

    @Test fun singleSyllableListsItsCharacters() {
        val c = PinyinIme.candidates("wo")
        assertEquals("我", c.first().text)
        assertTrue(c.all { it.consumedChars == 2 })
    }

    @Test fun midTypingOffersPhraseAndLeadingSyllable() {
        val c = PinyinIme.candidates("nih")
        assertTrue(c.any { it.text == "你好" && it.consumedChars == 3 })
        assertTrue(c.any { it.text == "你" && it.consumedChars == 2 })
    }

    @Test fun limitAndEmptyInput() {
        assertTrue(PinyinIme.candidates("").isEmpty())
        assertTrue(PinyinIme.candidates("123").isEmpty())
        assertEquals(3, PinyinIme.candidates("shi", limit = 3).size)
    }

    @Test fun segmentation() {
        assertEquals(listOf("wo", "shi", "zhong", "guo", "ren"), PinyinIme.segment("woshizhongguoren"))
        assertEquals(listOf("xian"), PinyinIme.segment("xian"))
        // "fangan" is a phrase, so the split stays fang+an.
        assertEquals(listOf("fang", "an"), PinyinIme.segment("fangan"))
        // "xiane" is not, so the n moves to the next syllable.
        assertEquals(listOf("xia", "ne"), PinyinIme.segment("xiane"))
        // Incomplete trailing initials are kept.
        assertEquals(listOf("ni", "zh"), PinyinIme.segment("nizh"))
        assertEquals(listOf("ni", "h"), PinyinIme.segment("nih"))
    }

    @Test fun synthesizesASentence() {
        assertEquals("我们中国", texts("womenzhongguo").first())
    }

    @Test fun chinesePunctuation() {
        assertEquals("，", PinyinIme.chinesePunctuation(","))
        assertEquals("。", PinyinIme.chinesePunctuation("."))
        assertEquals("（", PinyinIme.chinesePunctuation("("))
        assertEquals("a", PinyinIme.chinesePunctuation("a"))
    }

    @Test fun japaneseGreeting() {
        val c = PinyinIme.japaneseCandidates("konnichiwa")
        assertEquals("こんにちは", c.first().text)
        assertEquals(10, c.first().consumedChars)
        assertEquals(listOf("こんにちは", "こんにちわ", "コンニチワ"), c.map { it.text })
    }

    @Test fun japaneseDoubleConsonantAndKatakana() {
        val c = PinyinIme.japaneseCandidates("kitte").map { it.text }
        assertEquals(listOf("きって", "キッテ"), c)
        assertTrue(PinyinIme.japaneseCandidates("sushi").map { it.text }.contains("スシ"))
        assertEquals("かんじ", PinyinIme.japaneseCandidates("kanji").first().text)
        assertEquals("ほん", PinyinIme.japaneseCandidates("honn").first().text)
    }

    @Test fun japaneseKeepsIncompleteRomaji() {
        assertEquals("かk", PinyinIme.japaneseCandidates("kak").first().text)
        assertTrue(PinyinIme.japaneseCandidates("").isEmpty())
    }

    @Test fun modes() {
        assertEquals("hostIME", LandscapeInputMode.HostIme.wire)
        assertEquals("中文", LandscapeInputMode.Pinyin.shortBadge)
        assertEquals("かな · Space", LandscapeInputMode.Japanese.spaceLabel)
        assertTrue(LandscapeInputMode.HostIme.sendsRawToHost)
        assertFalse(LandscapeInputMode.Pinyin.sendsRawToHost)
        assertTrue(LandscapeInputMode.values().all { it.placeholderEn.isNotEmpty() && it.placeholderZh.isNotEmpty() })
    }
}
