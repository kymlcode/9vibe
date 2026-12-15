package cc.ninevibe.android.look

import cc.ninevibe.transport.TerminalSession.AgentStatus.State
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AgentAlertsTest {
    private val texts = object : AlertTexts {
        override fun neededInput(terminalTitle: String) = "Needs input · $terminalTitle"
        override fun taskCompleted(terminalTitle: String) = "Task completed · $terminalTitle"
        override fun waitingForConfirmation(agent: String, computer: String) = "$agent on $computer is waiting for your confirmation."
        override fun finishedItsTurn(agent: String, computer: String) = "$agent on $computer finished its turn."
        override fun genericAgent() = "Agent"
    }

    private fun record(t: Long, state: State = State.Done, terminal: String = "t1", message: String? = null, agent: String? = "claude") =
        AgentAlertRecord(computerId = "c1", computerName = "Mac", terminalId = terminal, terminalTitle = "build", agent = agent, state = state, message = message, timestampMs = t)

    @Test fun onlyANewMoveIntoDoneOrBlockedNotifies() {
        val p = AgentNotificationPolicy()
        assertTrue(p.shouldNotify(State.Working, State.Done, false))
        assertTrue(p.shouldNotify(null, State.Blocked, false))
        assertFalse("same state again", p.shouldNotify(State.Done, State.Done, false))
        assertFalse(p.shouldNotify(State.Done, State.Working, false))
        assertFalse(p.shouldNotify(State.Working, State.Idle, false))
        assertFalse(p.shouldNotify(State.Working, State.Sleep, false))
    }

    @Test fun nothingWhileThePersonLooksAtThatTerminal() {
        assertFalse(AgentNotificationPolicy().shouldNotify(State.Working, State.Done, true))
        assertFalse(AgentNotificationPolicy().shouldNotify(State.Working, State.Blocked, true))
    }

    @Test fun eachKindCanBeSwitchedOff() {
        assertFalse(AgentNotificationPolicy(notifyOnDone = false).shouldNotify(State.Working, State.Done, false))
        assertTrue(AgentNotificationPolicy(notifyOnDone = false).shouldNotify(State.Working, State.Blocked, false))
        assertFalse(AgentNotificationPolicy(notifyOnBlocked = false).shouldNotify(State.Working, State.Blocked, false))
        assertTrue(AgentNotificationPolicy(notifyOnBlocked = false).shouldNotify(State.Working, State.Done, false))
    }

    @Test fun theSameAlertWithinTwoSecondsIsOneAndAnotherTerminalOrStateIsNot() {
        val feed = AgentAlertFeed()
        assertTrue(feed.append(record(1_000)))
        assertFalse(feed.append(record(2_999)))
        assertTrue(feed.append(record(3_000)))
        assertTrue(feed.append(record(3_100, terminal = "t2")))
        assertTrue(feed.append(record(3_200, state = State.Blocked)))
        assertEquals(4, feed.recent.size)
        assertEquals("newest first", State.Blocked, feed.recent.first().state)
    }

    @Test fun onlyTheThirtyNewestAreKept() {
        val feed = AgentAlertFeed()
        repeat(45) { feed.append(record(it * 10_000L, terminal = "t$it")) }
        assertEquals(30, feed.recent.size)
        assertEquals("t44", feed.recent.first().terminalId); assertEquals("t15", feed.recent.last().terminalId)
        feed.clear(); assertTrue(feed.recent.isEmpty())
    }

    @Test fun agentsAreNamedAsOnTheIphone() {
        fun name(raw: String?) = AgentAlertFeed.agentDisplayName(raw, texts)
        assertEquals("Claude Code", name("claude-code")); assertEquals("Codex", name("codex")); assertEquals("Codex", name("OpenAI")); assertEquals("Antigravity", name("agy"))
        assertEquals("OpenCode", name("opencode")); assertEquals("Agent", name(null)); assertEquals("Agent", name("  ")); assertEquals("Aider", name("Aider"))
    }

    @Test fun contentSaysWhatHappenedAndLoudnessFollowsTheSwitch() {
        val done = AgentAlertFeed.content(record(0), playSound = true, texts = texts)
        assertEquals("Task completed · build", done.title); assertEquals("Claude Code on Mac finished its turn.", done.body); assertEquals("Mac", done.subtitle)
        assertFalse(done.blocked); assertTrue(done.playSound); assertEquals("9vibe.agent.c1.t1", done.identifier)
        val blocked = AgentAlertFeed.content(record(0, State.Blocked), playSound = false, texts = texts)
        assertEquals("Needs input · build", blocked.title); assertEquals("Claude Code on Mac is waiting for your confirmation.", blocked.body); assertTrue(blocked.blocked); assertFalse(blocked.playSound)
        assertEquals("what the agent said wins", "Run the tests?", AgentAlertFeed.content(record(0, State.Blocked, message = "Run the tests?"), true, texts).body)
        assertEquals("a blank message does not", "Claude Code on Mac finished its turn.", AgentAlertFeed.content(record(0, message = "   "), true, texts).body)
    }

    @Test fun ageOfAnAlert() {
        assertEquals("Just now", AgentAlertFeed.relativeTime(0, 59_000, "Just now"))
        assertEquals("1m", AgentAlertFeed.relativeTime(0, 60_000, "Just now"))
        assertEquals("59m", AgentAlertFeed.relativeTime(0, 3_599_000, "Just now"))
        assertEquals("1h", AgentAlertFeed.relativeTime(0, 3_600_000, "Just now"))
        assertEquals("23h", AgentAlertFeed.relativeTime(0, 86_399_000, "Just now"))
        assertEquals("a time in the future is just now", "Just now", AgentAlertFeed.relativeTime(10_000, 0, "Just now"))
    }
}
