package cc.ninevibe.android.term

import org.junit.Assert.assertEquals
import org.junit.Test

class PreviewLinesTest {
    @Test fun controlSequencesAreCutOut() {
        assertEquals("hello", PreviewLines.strip("\u001B[1;32mhello\u001B[0m"))
        assertEquals("title kept", PreviewLines.strip("\u001B]0;window title\u0007title kept"))
        assertEquals("a b", PreviewLines.strip("a\u001B]8;;http://x\u001B\\ b"))
        assertEquals("ab", PreviewLines.strip("a\u0001\u0002b"))
        assertEquals("tab\tkept", PreviewLines.strip("tab\tkept"))
    }

    @Test fun theLastThreeReadableLinesStay() {
        var lines = emptyList<String>()
        lines = PreviewLines.merge(lines, "one\r\ntwo\r\n\r\n   \r\n")
        assertEquals(listOf("one", "two"), lines)
        lines = PreviewLines.merge(lines, "\u001B[31mthree\u001B[0m\nfour\n")
        assertEquals(listOf("two", "three", "four"), lines)
    }

    @Test fun outputWithoutTextChangesNothing() {
        val before = listOf("a", "b")
        assertEquals(before, PreviewLines.merge(before, "\u001B[2J\u001B[H\r\n  \r\n"))
    }
}

class PreviewStreamTest {
    private fun feedAll(parts: List<ByteArray>): List<String> { val s = PreviewLines.Stream(); var r = emptyList<String>(); parts.forEach { r = s.feed(it) }; return r }

    @Test fun aCharacterCutInTwoComesOutWhole() {
        val bytes = "你好 world\n".toByteArray(Charsets.UTF_8)
        for (cut in 1 until bytes.size) {
            val got = feedAll(listOf(bytes.copyOfRange(0, cut), bytes.copyOfRange(cut, bytes.size)))
            assertEquals("cut at $cut", listOf("你好 world"), got)
        }
        val emoji = "ok 😀 done\n".toByteArray(Charsets.UTF_8)
        for (cut in 1 until emoji.size) assertEquals(listOf("ok 😀 done"), feedAll(listOf(emoji.copyOfRange(0, cut), emoji.copyOfRange(cut, emoji.size))))
    }

    @Test fun anEscapeSequenceCutInTwoLeavesNoGarbage() {
        val text = "\u001B[1;32mgreen\u001B[0m\r\n\u001B]0;title\u0007after\n\u001B]8;;http://x\u001B\\link\n"
        val bytes = text.toByteArray()
        val whole = feedAll(listOf(bytes))
        assertEquals(listOf("green", "after", "link"), whole)
        for (cut in 1 until bytes.size) assertEquals("cut at $cut", whole, feedAll(listOf(bytes.copyOfRange(0, cut), bytes.copyOfRange(cut, bytes.size))))
    }

    @Test fun everyChunkingGivesTheSameLines() {
        val bytes = "\u001B[2J\u001B[Hbuild 日本語 ok\r\n\u001B(Bnext \u001B[31mred\u001B[0m\nlast".toByteArray()
        val whole = feedAll(listOf(bytes))
        assertEquals(listOf("build 日本語 ok", "next red", "last"), whole)
        feedAll(bytes.map { byteArrayOf(it) }).let { assertEquals("byte by byte", whole, it) }
    }

    @Test fun aLineSplitAcrossChunksIsOneLineAndShownWhileItIsWritten() {
        val s = PreviewLines.Stream()
        assertEquals(listOf("hel"), s.feed("hel".toByteArray()))
        assertEquals(listOf("hello wor"), s.feed("lo wor".toByteArray()))
        assertEquals(listOf("hello world"), s.feed("ld\n".toByteArray()))
        assertEquals(listOf("hello world", "x"), s.feed("x".toByteArray()))
    }

    @Test fun onlyTheLastThreeStayAndBlankOutputChangesNothing() {
        val s = PreviewLines.Stream()
        s.feed("1\n2\n3\n4\n".toByteArray())
        assertEquals(listOf("2", "3", "4"), s.lines)
        assertEquals(listOf("2", "3", "4"), s.feed("\u001B[2J\r\n  \r\n".toByteArray()))
    }

    @Test fun brokenBytesDoNotStopTheStream() {
        val s = PreviewLines.Stream()
        assertEquals(listOf("a�b"), s.feed(byteArrayOf('a'.code.toByte(), 0xFF.toByte(), 'b'.code.toByte())))
    }
}
