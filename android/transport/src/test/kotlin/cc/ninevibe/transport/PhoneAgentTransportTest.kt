package cc.ninevibe.transport

import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.net.URI

/** The transport pieces the conversation needs: AI parsing, files, quota, usage, clipboard, agent status and history. */
class PhoneAgentTransportTest {
    private suspend fun admitted(reply: (String, List<Any?>) -> List<Any?>?): Pair<HostConnection, FakeWire> = kotlinx.coroutines.coroutineScope {
        val wire = FakeWire()
        val conn = HostConnection(HostEndpoint(URI("http://127.0.0.1:2308")), DeviceIdentity("d", "d:p"), Credentials("sk-abcd1234-qrstuvwx", "mnpqrstu"), wire)
        val open = async(start = CoroutineStart.UNDISPATCHED) { conn.open() }
        wire.up(); wire.host("device:approved"); wire.host("terminal:ready"); open.await()
        wire.ackReply = reply
        conn to wire
    }

    private fun ok(vararg pairs: Pair<String, Any?>): List<Any?> = listOf(JSONObject().apply { put("success", true); pairs.forEach { (k, v) -> put(k, v) } })

    // status

    @Test fun statusStateParsesEveryEntryAndDefaultsToIdle() {
        val raw = JSONObject().put("a", JSONObject().put("state", "working").put("tool", "claude").put("conversationId", "c1").put("since", 1000))
            .put("b", JSONObject().put("state", "nonsense")).put("", JSONObject().put("state", "done"))
        val parsed = TerminalSession.parseStatusState(listOf(raw))
        assertEquals(setOf("a", "b"), parsed.keys)
        assertEquals(TerminalSession.AgentStatus.State.Working, parsed["a"]!!.state)
        assertEquals("c1", parsed["a"]!!.conversationId)
        assertEquals(1000.0, parsed["a"]!!.since!!, 0.0)
        assertEquals(TerminalSession.AgentStatus.State.Idle, parsed["b"]!!.state)
    }

    @Test fun statusChangeNeedsASessionId() {
        assertNull(TerminalSession.parseStatusChange(listOf(JSONObject().put("state", "done"))))
        val change = TerminalSession.parseStatusChange(listOf(JSONObject().put("sessionId", "s").put("state", "blocked").put("message", "Allow?")))!!
        assertEquals("s", change.first)
        assertEquals(TerminalSession.AgentStatus.State.Blocked, change.second.state)
        assertEquals("Allow?", change.second.message)
    }

    // history and search

    @Test fun agentHistoryAsksWithCwdAndLimitAndTitlesFallBackToTheId() = runBlocking {
        val (conn, wire) = admitted { event, _ ->
            if (event == "getAgentSessions") ok("sessions" to JSONArray()
                .put(JSONObject().put("agent", "claude").put("sessionId", "s1").put("title", "  Fix bug ").put("cwd", "/p").put("resume", "claude --resume s1"))
                .put(JSONObject().put("agent", "codex").put("sessionId", "s2").put("title", "").put("openSessionId", "term-9"))
                .put(JSONObject().put("sessionId", "no-agent"))) else null
        }
        val items = TerminalSession.listAgentSessions(conn, "/p", limit = 5, fresh = true)
        assertEquals(2, items.size)
        assertEquals("Fix bug", items[0].title)
        assertEquals("s2", items[1].title)
        assertTrue(items[1].isLive)
        assertEquals("term-9", items[1].openSessionId)
        val sent = wire.emitted("getAgentSessions").first().first() as Map<*, *>
        assertEquals("/p", sent["cwd"]); assertEquals(5, sent["limit"]); assertEquals(true, sent["fresh"])
    }

    @Test fun searchAgentSessionsReportsTruncation() = runBlocking {
        val (conn, _) = admitted { event, _ -> if (event == "searchAgentSessions") ok("sessions" to JSONArray().put(JSONObject().put("agent", "claude").put("sessionId", "s")), "truncated" to true) else null }
        val r = TerminalSession.searchAgentSessions(conn, "bug")
        assertEquals(1, r.sessions.size); assertTrue(r.truncated)
    }

    // transcript

    @Test fun transcriptNumbersItemsFromTheStartIndexAndDropsEmptyOnes() = runBlocking {
        val (conn, wire) = admitted { event, _ ->
            if (event == "getSessionTranscript") ok("source" to "transcript", "agent" to "claude", "title" to "T", "totalCount" to 10, "startIndex" to 7, "truncated" to true,
                "items" to JSONArray().put(JSONObject().put("role", "user").put("text", "hi")).put(JSONObject().put("role", "tool")).put(JSONObject().put("role", "assistant").put("text", "yo").put("timestamp", 5)))
            else null
        }
        val t = TerminalSession.attach("s1", conn).fetchTranscript(maxItems = 50, beforeIndex = 7)
        assertEquals(TerminalSession.SessionTranscript.Source.Transcript, t.source)
        assertEquals(listOf(7, 9), t.items.map { it.id })
        assertTrue(t.truncated); assertEquals(10, t.totalCount)
        val sent = wire.emitted("getSessionTranscript").first().first() as Map<*, *>
        assertEquals(7, sent["beforeIndex"]); assertEquals(50, sent["maxItems"])
    }

    @Test fun aFailedTranscriptRaisesTheHostsReason() = runBlocking {
        val (conn, _) = admitted { event, _ -> if (event == "getSessionTranscript") listOf(JSONObject().put("success", false).put("error", "no such session")) else null }
        try { TerminalSession.attach("s1", conn).fetchTranscript(); fail() } catch (e: HostError.BadReply) { assertEquals("no such session", e.message) }
    }

    // files

    @Test fun fileSearchIgnoresShortQueriesAndMakesRelativePaths() = runBlocking {
        val (conn, wire) = admitted { event, _ ->
            if (event == "searchFiles") ok("files" to JSONArray().put(JSONObject().put("name", "a.kt").put("path", "/p/src/a.kt").put("size", 12)).put(JSONObject().put("name", "x"))) else null
        }
        val files = RemoteFiles { conn }
        assertTrue(files.searchFiles("/p", "a").isEmpty())
        assertTrue(wire.emitted("searchFiles").isEmpty())
        val hits = files.searchFiles("/p", " a.kt ")
        assertEquals(listOf("src/a.kt"), hits.map { it.relativePath })
    }

    @Test fun fileListSendsAnObjectAndReadMapsHostErrors() = runBlocking {
        val (conn, wire) = admitted { event, _ ->
            when (event) {
                "getFiles" -> ok("currentPath" to "/home/u", "parentPath" to "/home", "files" to JSONArray().put(JSONObject().put("name", "d").put("path", "/home/u/d").put("type", "folder")))
                "readFile" -> listOf(JSONObject().put("success", false).put("error", "Access denied"))
                else -> null
            }
        }
        val files = RemoteFiles { conn }
        val listing = files.list(null)
        assertEquals("/home/u", listing.path)
        assertEquals(RemoteFiles.Kind.Folder, listing.entries.single().kind)
        val sent = wire.emitted("getFiles").first().first() as Map<*, *>
        assertFalse(sent.containsKey("dirPath"))
        try { files.readText("/etc/x"); fail() } catch (e: RemoteFiles.FileError) { assertTrue(e is RemoteFiles.FileError.AccessDenied) }
    }

    @Test fun filesWithoutAConnectionSayNotConnected() = runBlocking {
        try { RemoteFiles { null }.list(null); fail() } catch (e: RemoteFiles.FileError) { assertEquals("Not connected to the computer.", e.message) }
    }

    // AI parsing

    @Test fun modelOptionsFallBackToTheIdAndPermissionsReadTheCommand() {
        val opts = RemoteAI.parseModelOptions(JSONArray().put(JSONObject().put("id", "m1").put("efforts", JSONArray().put("low").put("high"))).put(JSONObject().put("label", "no id")))
        assertEquals(1, opts.size)
        assertEquals("m1", opts[0].label); assertEquals("m1", opts[0].short); assertEquals(listOf("low", "high"), opts[0].efforts)
        val p = RemoteAI.parsePermission(JSONObject().put("requestId", 7).put("tool", "Bash").put("input", JSONObject().put("command", "ls -la")))!!
        assertEquals("7", p.requestId); assertEquals("Bash: ls -la", p.summary)
        assertEquals("Allow Edit?", RemoteAI.parsePermission(JSONObject().put("requestId", "r").put("toolName", "Edit"))!!.summary)
        assertNull(RemoteAI.parsePermission(JSONObject().put("tool", "Bash")))
    }

    @Test fun enginesAreNormalisedAndLegacyAntigravityTiersSplit() {
        assertEquals("claude", RemoteAI.normalizedEngine("Claude"))
        assertNull(RemoteAI.normalizedEngine(""))
        assertEquals("gemini-4-neon" to "high", RemoteAI.normalizeLegacyModelSelection("antigravity", "gemini-4-neon-high", ""))
        assertEquals("gpt-5.4" to "low", RemoteAI.normalizeLegacyModelSelection("codex", "gpt-5.4", "LOW"))
        assertEquals("Opus 5.5", RemoteAI.shortModelName("Claude Opus 5.5"))
        assertEquals("5.4", RemoteAI.shortModelName("GPT-5.4"))
    }

    @Test fun providersAndFavouritesFloatToTheTop() {
        assertEquals(listOf("codex", "claude", "kimi"), RemoteAI.prioritizeProviders(listOf("claude", "kimi", "codex"), "codex", { it }, { true }))
        assertEquals(listOf("claude", "kimi", "x"), RemoteAI.prioritizeProviders(listOf("x", "kimi", "claude"), "claude", { it }, { it != "x" }))
        assertEquals(listOf("b", "a", "c"), RemoteAI.prioritizeModelsWithFavorites(listOf("a", "b", "c")) { it == "b" })
        assertEquals(RemoteAI.FavoriteModel("claude", "m").compositeKey, RemoteAI.FavoriteModel("Claude", " m\tx").compositeKey)
    }

    // quota and usage

    @Test fun quotaParsesWindowsInTheProvidersOrder() {
        val reply = JSONObject().put("success", true).put("cachedAt", 5).put("providers", JSONObject()
            .put("grok", JSONObject().put("status", "ok").put("session", JSONObject().put("usedPercent", 140).put("windowMinutes", 300)))
            .put("claude", JSONObject().put("provider", "claude").put("status", "ok").put("weekly", JSONObject().put("usedPercent", 30.5).put("windowMinutes", 10080).put("resetsAt", System.currentTimeMillis() + 3_700_000))
                .put("session", JSONObject().put("windowMinutes", 300)))
            .put("zeta", JSONObject().put("status", "weird").put("error", "")))
        val snap = RemoteQuota.parse(reply)
        assertEquals(listOf("claude", "grok", "zeta"), snap.providers.map { it.provider })
        val claude = snap.providers[0]
        assertNull(claude.session)
        assertEquals(30.5, claude.weekly!!.used, 0.0)
        assertEquals("1h 1m".substring(0, 2), claude.weekly!!.resetCountdown()!!.substring(0, 2))
        assertEquals(100.0, snap.providers[1].session!!.used, 0.0)
        assertEquals(RemoteQuota.ProviderQuota.Status.Unavailable, snap.providers[2].status)
        assertNull(snap.providers[2].error)
        assertEquals("Claude Code", claude.displayName)
        assertEquals(5.0, snap.cachedAt!!, 0.0)
    }

    @Test fun quotaCountdownsAreHumanAndAPastResetIsNull() {
        val now = 1_000_000_000_000L
        assertNull(RemoteQuota.Window(10.0, 300, now - 1.0).resetCountdown(now))
        assertEquals("< 1m", RemoteQuota.Window(10.0, 300, now + 30_000.0).resetCountdown(now))
        assertEquals("2h 15m", RemoteQuota.Window(10.0, 300, now + (2 * 3600 + 15 * 60) * 1000.0).resetCountdown(now))
        assertEquals("3d 4h", RemoteQuota.Window(10.0, 300, now + (3 * 86400 + 4 * 3600) * 1000.0).resetCountdown(now))
        assertEquals("2d", RemoteQuota.Window(10.0, 300, now + 2 * 86400 * 1000.0).resetCountdown(now))
    }

    @Test fun aRefusedQuotaOrUsageReplyIsAnError() {
        try { RemoteQuota.parse(JSONObject().put("success", false).put("error", "off")); fail() } catch (e: HostError.BadReply) { assertEquals("off", e.message) }
        try { RemoteUsage.parse("nope"); fail() } catch (e: HostError.BadReply) { assertEquals("Malformed usage:get reply", e.message) }
    }

    @Test fun usageParsesTotalsProvidersPeriodsAndModels() = runBlocking {
        val reply = JSONObject().put("success", true).put("windowDays", 7).put("generatedAt", 1_700_000_000_000L).put("isHourly", true)
            .put("tokens", JSONObject().put("uncachedInputTokens", 100).put("cachedInputTokens", 50).put("cacheCreationTokens", 5).put("outputTokens", 20))
            .put("totalTokens", 175).put("costUsd", 1.5).put("sessions", 3).put("scannedFiles", 9).put("cacheSavingsUsd", 0.2)
            .put("providers", JSONArray().put(JSONObject().put("provider", "claude").put("totalTokens", 175).put("costUsd", 1.5).put("sessions", 3).put("tokenShare", 1).put("costShare", 1)).put(JSONObject().put("totalTokens", 1)))
            .put("periods", JSONArray().put(JSONObject().put("key", "d1").put("dateMs", 5).put("totalTokens", 10).put("byProvider", JSONObject().put("claude", JSONObject().put("totalTokens", 10).put("costUsd", 0.5)))))
            .put("models", JSONArray().put(JSONObject().put("provider", "claude").put("model", "opus").put("isCostUnknown", true)).put(JSONObject().put("provider", "claude").put("model", "")))
        val (conn, wire) = admitted { event, _ -> if (event == "usage:get") listOf(reply) else null }
        val s = RemoteUsage { conn }.fetch(windowDays = 30, force = true)
        assertEquals(175, s.tokens.totalTokens); assertEquals(1.5, s.costUsd, 0.0); assertTrue(s.isHourly)
        assertEquals(1, s.providers.size); assertEquals("Claude Code", s.providers[0].displayName)
        assertEquals(0.5, s.periods[0].byProvider["claude"]!!.costUsd, 0.0)
        assertEquals(listOf("opus"), s.models.map { it.model }); assertTrue(s.models[0].isCostUnknown)
        val sent = wire.emitted("usage:get").first().first() as Map<*, *>
        assertEquals(30, sent["windowDays"]); assertEquals(true, sent["force"])
    }

    @Test fun usageNumbersAreFormattedAsOnTheIPhone() {
        assertEquals("999", RemoteUsage.formatTokens(999)); assertEquals("1.5K", RemoteUsage.formatTokens(1500)); assertEquals("12K", RemoteUsage.formatTokens(12_345))
        assertEquals("2.5M", RemoteUsage.formatTokens(2_500_000)); assertEquals("3.00B", RemoteUsage.formatTokens(3_000_000_000))
        assertEquals("$0.00", RemoteUsage.formatUsd(0.0)); assertEquals("$0.0050", RemoteUsage.formatUsd(0.005)); assertEquals("$12.34", RemoteUsage.formatUsd(12.344)); assertEquals("$1,234", RemoteUsage.formatUsd(1234.4))
        assertEquals("<1%", RemoteUsage.formatPercent(0.004)); assertEquals("0%", RemoteUsage.formatPercent(0.0)); assertEquals("45%", RemoteUsage.formatPercent(0.45))
    }

    // clipboard

    @Test fun clipboardSyncReadsTextAndPushRefusesEmptyAndHugeText() = runBlocking {
        assertEquals("hi", RemoteClipboard.parseSync(listOf(mapOf("text" to "hi", "origin" to "x"))))
        assertEquals("the real wire delivers a JSONObject", "from json", RemoteClipboard.parseSync(listOf(JSONObject().put("text", "from json").put("origin", "mac"))))
        assertNull(RemoteClipboard.parseSync(listOf("x")))
        assertNull(RemoteClipboard.parseSync(listOf(JSONObject().put("origin", "mac"))))
        val (conn, wire) = admitted { _, _ -> null }
        try { RemoteClipboard.push("", conn); fail() } catch (e: RemoteClipboard.ClipboardError) { assertTrue(e is RemoteClipboard.ClipboardError.EmptyText) }
        try { RemoteClipboard.push("x".repeat(RemoteClipboard.MAX_TEXT_BYTES + 1), conn); fail() } catch (e: RemoteClipboard.ClipboardError) { assertTrue(e is RemoteClipboard.ClipboardError.TooLarge) }
        RemoteClipboard.push("copy me", conn)
        val sent = wire.emitted.first { it.first == "clipboard:set" }.second.first()
        assertNotNull(sent)
        assertEquals("copy me", (JsonMaps.mapOf(sent))!!["text"])
    }

    @Test fun theSyncGateStopsEchoesInBothDirections() {
        val gate = ClipboardSyncGate()
        assertFalse("empty text is never synced", gate.acceptFromHost(""))
        assertTrue(gate.acceptFromHost("from mac"))
        assertFalse("the same text again", gate.acceptFromHost("from mac"))
        assertFalse("what the computer sent is not sent back", gate.shouldPushToHost("from mac"))
        assertTrue(gate.shouldPushToHost("from phone"))
        assertFalse("the computer reports the phone's own text", gate.acceptFromHost("from phone"))
        assertFalse("too large", gate.shouldPushToHost("x".repeat(RemoteClipboard.MAX_TEXT_BYTES + 1)))
        gate.reset()
        assertTrue(gate.acceptFromHost("from phone"))
    }

    // host runtime

    @Test fun serverInfoCarriesTheHostRuntimeAndTheCaps() {
        val info = HostServerInfo.parse(listOf(JSONObject("""{"version":"1.4.2","platform":"darwin","daemonMode":true,"artifactEnabled":true,"canSelfUpdate":true,
            "updateAvailable":{"latest":"1.5.0"},"mcpClients":["claude","codex"],"caps":{"direct":1,"punch":1}}""")))!!
        assertEquals("1.4.2", info.version); assertEquals("macOS", info.platformLabel)
        assertTrue(info.daemonMode); assertTrue(info.artifactEnabled); assertTrue(info.canSelfUpdate); assertFalse(info.remoteAvailable)
        assertEquals("1.5.0", info.updateAvailable); assertEquals(listOf("claude", "codex"), info.mcpClients)
        assertTrue(info.supportsDirect); assertTrue(info.supportsPunch)
        assertEquals("1.6", HostServerInfo.parse(listOf(JSONObject("""{"updateAvailable":"1.6"}""")))!!.updateAvailable)
        assertEquals("Windows", HostServerInfo(false, false, platform = "win32").platformLabel)
        assertEquals("plan9", HostServerInfo(false, false, platform = "plan9").platformLabel)
    }

    @Test fun theArtifactSwitchReturnsWhatTheHostReportsAndRestartIsAFireAndForgetEvent() = runBlocking {
        val (conn, wire) = admitted { event, items ->
            if (event == "setArtifactEnabled") ok("enabled" to !((items.first() as Map<*, *>)["enabled"] as Boolean)) else null
        }
        assertFalse(TerminalSession.setArtifactEnabled(conn, true))     // the scripted host answers the opposite
        assertEquals(mapOf("enabled" to true), wire.emitted("setArtifactEnabled").single().first())
        TerminalSession.requestHostRestart(conn)
        assertTrue(wire.emitted.any { it.first == "requestRestart" })
        val (refusing, _) = admitted { event, _ -> if (event == "setArtifactEnabled") listOf(JSONObject().put("success", false)) else null }
        try { TerminalSession.setArtifactEnabled(refusing, true); fail() } catch (_: HostError.BadReply) {}
    }
}
