package cc.ninevibe.android

import cc.ninevibe.android.model.HubGrouping
import cc.ninevibe.android.model.Failure
import cc.ninevibe.android.model.Phase
import cc.ninevibe.android.ui.CalmStatus
import cc.ninevibe.android.ui.LoadingKind
import cc.ninevibe.android.ui.Tone
import cc.ninevibe.android.ui.loadingBaseline
import cc.ninevibe.android.ui.loadingStage
import cc.ninevibe.transport.RejectReason
import cc.ninevibe.transport.TerminalSession
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.TimeZone

class HubTest {
    private fun t(id: String, ws: String? = null, name: String = id) = TerminalSession.Summary(id, name, null, null, null, workspaceId = ws)
    private fun f(id: String, name: String = id, path: String? = null) = TerminalSession.HostWorkspace(id, name, path)

    @Test fun terminalsGroupByFolderInTheHostsOrderAndTheRestFollowAsOther() {
        val groups = HubGrouping.groups(listOf(t("a", "w2"), t("b"), t("c", "w1"), t("d", "gone")), listOf(f("w1", "App", "/p"), f("w2", "Docs")), "Workspace", "Other terminals")
        assertEquals(listOf("w1", "w2", HubGrouping.OTHER_ID), groups.map { it.id })
        assertEquals(listOf("c"), groups[0].sessions.map { it.id })
        assertEquals("/p", groups[0].path)
        assertEquals(listOf("a"), groups[1].sessions.map { it.id })
        assertEquals("Other terminals", groups[2].title)
        assertNull(groups[2].workspaceId)
        assertEquals("a terminal of a deleted folder is not lost", listOf("b", "d"), groups[2].sessions.map { it.id })
    }

    @Test fun anEmptyFolderStaysAndOtherIsLeftOutWhenEveryTerminalHasAFolder() {
        val groups = HubGrouping.groups(listOf(t("a", "w1")), listOf(f("w1"), f("w2")), "Workspace", "Other terminals")
        assertEquals(listOf("w1", "w2"), groups.map { it.id })
        assertTrue(groups[1].sessions.isEmpty())
    }

    @Test fun withoutFoldersOneGroupCalledWorkspaceHoldsEverything() {
        val groups = HubGrouping.groups(listOf(t("a"), t("b")), emptyList(), "Workspace", "Other terminals")
        assertEquals(1, groups.size)
        assertEquals("Workspace", groups[0].title)
        assertEquals(2, groups[0].sessions.size)
        assertEquals("even with nothing running there is the one group", 1, HubGrouping.groups(emptyList(), emptyList(), "Workspace", "Other").size)
    }

    @Test fun closeAllOtherEndsOnlyTerminalsOutsideKnownFolders() {
        assertEquals(listOf("b", "d"), HubGrouping.ungroupedIds(listOf(t("a", "w1"), t("b"), t("d", "gone")), listOf(f("w1"))))
    }

    @Test fun aTerminalTitleIsItsNameOrTheFallback() {
        assertEquals("build", HubGrouping.displayTitle("  build ", "Terminal"))
        assertEquals("Terminal", HubGrouping.displayTitle("  ", "Terminal"))
        assertEquals("Terminal", HubGrouping.displayTitle(null, "Terminal"))
    }

    @Test fun ageReadsJustNowMinutesHoursThenDate() {
        val now = 1_800_000_000_000L
        val utc = TimeZone.getTimeZone("UTC")
        fun age(ago: Long) = HubGrouping.relativeTime((now - ago).toDouble(), now, "Just now", { "${it}m" }, { "${it}h" }, utc)
        assertEquals("Just now", age(59_000))
        assertEquals("1m", age(60_000))
        assertEquals("59m", age(59 * 60_000L))
        assertEquals("1h", age(3_600_000L))
        assertEquals("23h", age(23 * 3_600_000L))
        assertEquals("01/18", HubGrouping.relativeTime(1_768_700_000_000.0, now, "Just now", { "${it}m" }, { "${it}h" }, utc))
        assertNull(HubGrouping.relativeTime(null, now, "Just now", { "" }, { "" }, utc))
    }

    @Test fun theStatusColourFollowsThePhase() {
        assertEquals(Tone.Idle, CalmStatus.tone(null, false))
        assertEquals(Tone.Idle, CalmStatus.tone(Phase.Idle, false))
        assertEquals(Tone.Connected, CalmStatus.tone(Phase.Connected, false))
        assertEquals(Tone.Connecting, CalmStatus.tone(Phase.Connecting, false))
        assertEquals(Tone.Connecting, CalmStatus.tone(Phase.AwaitingApproval, false))
        assertEquals("a failure that retries by itself still looks like connecting", Tone.Connecting, CalmStatus.tone(Phase.Failed(Failure.Lost), true))
        for (f in listOf(Failure.Lost, Failure.Unreachable, Failure.HostOffline, Failure.TimedOut)) assertEquals(Tone.Offline, CalmStatus.tone(Phase.Failed(f), false))
        for (f in listOf<Failure>(Failure.HostKeyChanged, Failure.ComputerGone, Failure.CodeRefused, Failure.NoKey, Failure.Rejected(RejectReason.Mismatch), Failure.Other("x")))
            assertEquals(Tone.Attention, CalmStatus.tone(Phase.Failed(f), false))
    }

    @Test fun theDeviceCodeIsTheFirstTwelveCharacters() {
        assertEquals("0123456789ab", CalmStatus.deviceCode("0123456789abcdef"))
        assertEquals("short", CalmStatus.deviceCode("short"))
    }

    @Test fun theWaitingTextAdvancesWithTheWaitAndTheBarNeverFills() {
        val c = LoadingKind.Computer("Mac")
        assertEquals(listOf(0, 0, 1, 1, 2), listOf(0.0, 1.7, 1.8, 4.9, 5.0).map { loadingStage(c, it) })
        assertEquals(listOf(0, 1, 2, 2), listOf(0.0, 2.5, 7.0, 30.0).map { loadingStage(LoadingKind.Screen, it) })
        assertEquals(listOf(0, 1), listOf(2.4, 2.5).map { loadingStage(LoadingKind.Reconnecting, it) })
        assertEquals(0.18, loadingBaseline(0.0), 1e-9)
        assertTrue(loadingBaseline(1.0) > loadingBaseline(0.5))
        assertEquals(0.86, loadingBaseline(1000.0), 1e-9)
    }
}
