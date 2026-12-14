package cc.ninevibe.conversation

import cc.ninevibe.transport.TerminalSession.TranscriptItem
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The small pure types of the phone conversation: citations, the composer drawer trigger, mentions, skills, agents and the timeline. */
class PhoneTypesTest {
    private fun item(id: Int, role: TranscriptItem.Role, text: String = "t") = TranscriptItem(id, role, text = text)

    // citations

    @Test fun aCitationIsComposedAsAQuoteWithTheNoteBeforeTheBody() {
        val one = ChatCitation(entryID = "e", quotedText = "line1\nline2", comment = " why ")
        assertEquals("[Citation]\n> line1\n> line2\nNote: why\n\nfix it", ChatCitation.composePrompt(listOf(one), "fix it"))
        val two = ChatCitation(entryID = "e", quotedText = "b")
        assertEquals("[Citation 1]\n> line1\n> line2\nNote: why\n\n[Citation 2]\n> b", ChatCitation.composePrompt(listOf(one, two), "  "))
        assertEquals("body", ChatCitation.composePrompt(emptyList(), "body"))
    }

    @Test fun aChipLabelQuotesAndShortensByCodePoints() {
        assertEquals("“hello”", ChatCitation(entryID = "e", quotedText = " hello ").chipLabel())
        assertEquals("note · “abcde…”", ChatCitation(entryID = "e", quotedText = "abcdefgh", comment = "note").chipLabel(quoteLimit = 5))
        assertEquals("“😀😀…”", ChatCitation(entryID = "e", quotedText = "😀😀😀").chipLabel(quoteLimit = 2))
    }

    // composer trigger

    @Test fun theDrawerOpensOnAtHashAndSlashAtTheCursor() {
        assertEquals(ComposerTriggerDetector.Match(ComposerTriggerDetector.Kind.File, "src/a", 5, 11), ComposerTriggerDetector.detect("look @src/a", 11))
        assertEquals(ComposerTriggerDetector.Kind.Skill, ComposerTriggerDetector.detect("use #sk", 7)!!.kind)
        val cmd = ComposerTriggerDetector.detect("/mod", 4)!!
        assertEquals(ComposerTriggerDetector.Kind.Command, cmd.kind); assertEquals("mod", cmd.query); assertEquals(4, cmd.length)
        assertEquals(ComposerTriggerDetector.Kind.Command, ComposerTriggerDetector.detect("a\n/c", 4)!!.kind)
    }

    @Test fun aSlashInTheMiddleOfALineOrAPathIsNoCommand() {
        assertNull(ComposerTriggerDetector.detect("see /tmp", 8))
        assertNull(ComposerTriggerDetector.detect("/usr/bin", 8))
        assertNull(ComposerTriggerDetector.detect("plain", 5))
        assertNull(ComposerTriggerDetector.detect("@a b", 4))
        assertNull(ComposerTriggerDetector.detect("@a", 0))
    }

    // mentions

    @Test fun mentionsNeedABoundaryAndLoseTrailingPunctuation() {
        val m = InlineMention.extract("read @src/a.kt, then #review-skill. email a@b.com")
        assertEquals(listOf(InlineMention.Kind.File to "src/a.kt", InlineMention.Kind.Skill to "review-skill."), m.map { it.kind to it.value }.take(2).let { it })
        assertEquals(2, m.size)
        assertEquals(5, m[0].start); assertEquals(1 + "src/a.kt".length, m[0].length)
        assertTrue(InlineMention.extract("@").isEmpty())
        assertEquals("x", InlineMention.extract("(@x)")[0].value)
    }

    // skills

    @Test fun skillFrontmatterReadsNameAndMultilineDescription() {
        val text = "---\nname: review\ndescription: >\n  Reviews a diff\n  carefully\nmetadata:\n  name: ignored\n---\nbody"
        val s = SkillFrontmatter.parse(text, "folder")
        assertEquals("review", s.name); assertEquals("Reviews a diff carefully", s.description)
        assertEquals("folder", SkillFrontmatter.parse("no front matter", "folder").name)
    }

    // agents

    @Test fun agentsAreRecognisedByTagThenTitle() {
        assertEquals(AgentBrand.Claude, AgentBrand.from("claude-code"))
        assertEquals(AgentBrand.Antigravity, AgentBrand.from("agy"))
        assertEquals(AgentBrand.Claude, AgentBrand.from(null, "✳ fixing"))
        assertEquals(AgentBrand.Codex, AgentBrand.from("", "Codex 2"))
        assertEquals(AgentBrand.Terminal, AgentBrand.from("tmux", "zsh"))
        assertEquals(AgentKind.shell, AgentKind.resolve("/bin/zsh"))
        assertEquals(AgentKind.claude, AgentKind.resolve("claude-ui"))
        assertNull(AgentKind.resolve("  "))
    }

    @Test fun onlyAgentsThatTookATurnAreStacked() {
        assertEquals(listOf(AgentBrand.Claude, AgentBrand.Codex), AgentBrand.resolveAll(listOf("claude", "codex", "claude", "tmux"), "gemini"))
        assertEquals(listOf(AgentBrand.Gemini), AgentBrand.resolveAll(emptyList(), "gemini"))
        assertEquals(listOf(AgentBrand.Cursor), AgentBrand.resolveAll(null, null, "cursor 3"))
        assertTrue(AgentBrand.resolveAll(null, "zsh").isEmpty())
    }

    @Test fun claudeTitlesLoseTheirSpinnerGlyph() {
        assertEquals("Fix tests", AgentBrand.cleanTitle("✳ Fix tests", AgentBrand.Claude))
        assertEquals("✳ Fix tests", AgentBrand.cleanTitle("✳ Fix tests", AgentBrand.Codex))
        assertEquals("✳", AgentBrand.cleanTitle("✳", AgentBrand.Claude))
    }

    @Test fun modelIdsReadAsWords() {
        assertEquals("Claude Opus 4 6", prettyModelName("claude-opus-4-6"))
        assertEquals("GPT 5.4 Mini", prettyModelName("openai/gpt-5.4-mini"))
        assertEquals("o3", prettyModelName("o3"))
    }

    @Test fun everyAgentHasSlashCommandsAndTheModelOneComesFirstWhereItExists() {
        assertEquals("/model", SlashCommand.catalog(AgentBrand.Claude).first().command)
        assertEquals(listOf("/clear", "/status"), SlashCommand.catalog(AgentBrand.Terminal).map { it.command })
        assertTrue(SlashCommand.catalog(AgentBrand.Gemini).any { it.command == "/status" })
    }

    // timeline

    @Test fun phoneTimelineFoldsOnlyConsecutiveToolSteps() {
        val items = listOf(item(1, TranscriptItem.Role.User), item(2, TranscriptItem.Role.Tool), item(3, TranscriptItem.Role.Tool), item(4, TranscriptItem.Role.Assistant), item(5, TranscriptItem.Role.Tool))
        val entries = TimelineEntry.build(items)
        assertEquals(4, entries.size)
        assertEquals(listOf(2, 3), (entries[1] as TimelineEntry.Tools).items.map { it.id })
        assertEquals("m1", entries[0].id)
    }

    @Test fun desktopTimelineGroupsWorkIntoLogsAndLiftsPlans() {
        val items = listOf(
            item(1, TranscriptItem.Role.User), item(2, TranscriptItem.Role.Thinking), item(3, TranscriptItem.Role.Tool),
            item(4, TranscriptItem.Role.Assistant, "Done <proposed_plan># Plan\n- a</proposed_plan>"),
        )
        val feed = TimelineEntry.buildActivityFeed(items, isTurnRunning = false)
        assertTrue(feed[0] is TimelineEntry.Message)
        val log = feed[1] as TimelineEntry.WorkLog
        assertEquals(2, log.group.items.size); assertTrue(!log.group.isRunning)
        assertTrue(feed.any { it is TimelineEntry.Plan })
        val running = TimelineEntry.buildActivityFeed(items.take(3), isTurnRunning = true)
        assertTrue((running.last() as TimelineEntry.WorkLog).group.isRunning)
    }

    @Test fun thePhoneStyleReadsLessOftenThanTheDesktop() {
        assertTrue(ConversationStyle.phone.atRest > ConversationStyle.desktop.atRest)
        assertEquals(ConversationStyle.Timeline.ToolGroups, ConversationStyle.phone.timeline)
        assertTrue(!ConversationStyle.phone.followsTerminalOutput)
    }
}
