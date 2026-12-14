package cc.ninevibe.conversation

import cc.ninevibe.transport.RemoteAI
import cc.ninevibe.transport.TerminalSession.TranscriptItem.Role
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class ConversationModelTest {
    private suspend fun deliver(host: FakeComputer, event: Event) {
        host.wire.deliver("ai:event", event + mapOf("sessionId" to "t", "epoch" to 1))
        settle()
    }

    private suspend fun say(host: FakeComputer, epoch: Int, event: Event) {
        host.wire.deliver("ai:event", event + mapOf("sessionId" to "t", "epoch" to epoch))
        settle()
    }

    private suspend fun structured(
        scope: CoroutineScope, events: List<Event>, running: Boolean = false, style: ConversationStyle = ConversationStyle.phone,
    ): Pair<FakeComputer, ConversationModel> {
        val host = FakeComputer("claude-ui")
        val first = log(events, running = running)
        host.answer = { name, _ -> if (name == "ai:create") first else mapOf("ok" to true) }
        host.connect()
        val model = ConversationModel(host, "t", style, scope)
        assertTrue(model.attachStructuredAI(forceModeSwitch = false))
        return host to model
    }

    private fun texts(model: ConversationModel) = model.items.map { it.text }

    // reconnecting

    @Test fun liveMessagesGoOnAfterAReconnect() = modelTest { scope ->
        val (host, model) = structured(scope, turn(1))
        model.startLive()
        host.drop()
        val missed = log(turn(1) + turn(2))
        host.answer = { name, _ -> if (name == "ai:create") missed else mapOf("ok" to true) }
        host.connect()
        until("what was said without a connection is read") { model.items.lastOrNull()?.text == "answer 2" }
        deliver(host, event(7, "user_message", mapOf("text" to "question 3")))
        deliver(host, event(8, "delta", mapOf("text" to "answer 3")))
        assertEquals(listOf("question 3", "answer 3"), model.items.takeLast(2).map { it.text })
        model.stopLive()
    }

    @Test fun aConversationThatWasHiddenReadsWhatItMissed() = modelTest { scope ->
        val (host, model) = structured(scope, turn(1))
        // The host still names the terminal's own agent; the session was made from here.
        model.attachStructuredAI(forceModeSwitch = true)
        host.summaries["t"] = host.summaries["t"]!!.copy(agent = "claude")
        model.startLive()
        model.stopLive()
        deliver(host, event(4, "user_message", mapOf("text" to "not heard")))
        assertEquals(2, model.items.size)
        val missed = log(turn(1) + turn(2))
        host.answer = { name, _ -> if (name == "ai:create") missed else mapOf("ok" to true) }
        model.startLive()
        until("read again") { model.items.lastOrNull()?.text == "answer 2" }
        model.stopLive()
    }

    @Test fun olderMessagesStayOnlyWhenTheyMeetTheNewWindow() = modelTest { scope ->
        val (host, model) = structured(scope, turn(1) + turn(2))
        // The new window goes on where the old one ends.
        var next = log(turn(3), hasMore = true)
        host.answer = { name, _ -> if (name == "ai:create") next else mapOf("ok" to false, "error" to "no") }
        model.attachStructuredAI(forceModeSwitch = false)
        assertEquals(listOf("question 1", "question 2", "question 3"), model.items.filter { it.role == Role.User }.map { it.text })
        assertFalse(model.hasMoreHistory)
        // Turn 4 is in neither: what is older is loaded on demand instead of leaving a hole nobody sees.
        next = log(turn(5), hasMore = true)
        model.attachStructuredAI(forceModeSwitch = false)
        assertEquals(listOf("question 5", "answer 5"), texts(model))
        assertTrue(model.hasMoreHistory)
        // The host numbered its log anew: the same numbers mean something else.
        next = log(turn(6), hasMore = true, epoch = 2)
        model.attachStructuredAI(forceModeSwitch = false)
        assertEquals(listOf("question 6", "answer 6"), texts(model))
    }

    // old events and the running turn

    @Test fun earlierTurnsDoNotEndTheRunningOne() = modelTest { scope ->
        val host = FakeComputer("claude-ui")
        val now = log(
            turn(1) + listOf(event(4, "user_message", mapOf("text" to "question 2")), event(5, "permission_resolved")),
            running = true, permission = mapOf("requestId" to "p1", "toolName" to "Bash"),
        )
        host.answer = { name, _ -> if (name == "ai:create") now else mapOf("ok" to true) }
        host.connect()
        val model = ConversationModel(host, "t", ConversationStyle.desktop, scope)
        model.attachStructuredAI(forceModeSwitch = false)
        assertTrue(model.isTurnRunning)
        val elapsed = System.currentTimeMillis() - model.turnStartedAt!!
        assertTrue("started about 5 s ago, was $elapsed ms", Math.abs(elapsed - 5000) <= 1000)
        assertEquals("p1", model.activePermission?.requestId)
        deliver(host, event(6, "turn_complete"))
        assertFalse(model.isTurnRunning)
        assertNull(model.activePermission)
    }

    @Test fun aHostThatReadsItsLogAnewStartsNoTurn() = modelTest { scope ->
        val (host, model) = structured(scope, turn(1))
        deliver(host, mapOf("event" to "conversation_reset", "data" to mapOf("hasMore" to false, "fromSeq" to 1, "isTurnRunning" to false)))
        assertTrue(model.timelineEntries.isEmpty())
        // A log made from a transcript has no "turn_complete".
        deliver(host, event(1, "user_message", mapOf("text" to "question 1", "replay" to true)))
        deliver(host, event(2, "delta", mapOf("text" to "answer 1", "replay" to true)))
        deliver(host, event(3, "error", mapOf("message" to "an old one", "replay" to true)))
        assertEquals(listOf("question 1", "answer 1", "an old one"), texts(model))
        assertFalse(model.isTurnRunning)
        assertNull(model.lastError)
        deliver(host, event(4, "user_message", mapOf("text" to "question 2")))
        assertTrue(model.isTurnRunning)
    }

    // sending

    @Test fun theWaitingMessageGoesWhenTheAgentHasItAlsoWithACitation() = modelTest { scope ->
        val (host, model) = structured(scope, turn(1))
        val sent = ChatCitation.composePrompt(listOf(ChatCitation(entryID = "m1", quotedText = "answer 1")), "why?")
        model.sendPrompt(sent, displayText = "why?")
        assertEquals(listOf("why?"), model.pendingPrompts)
        assertTrue(model.isTurnRunning)
        deliver(host, event(4, "user_message", mapOf("text" to sent)))
        assertEquals("not twice on screen until the turn ends", emptyList<String>(), model.pendingPrompts)
        assertEquals(1, host.wire.emitted("ai:prompt").size)
    }

    @Test fun aRefusedSecondMessageDoesNotEndTheTurn() = modelTest { scope ->
        val (host, model) = structured(scope, turn(1) + listOf(event(4, "user_message", mapOf("text" to "question 2"))), running = true)
        host.answer = { name, _ -> if (name == "ai:prompt") mapOf("ok" to false, "error" to "busy") else mapOf("ok" to true) }
        try {
            model.sendPrompt("and this")
            fail("the host refused it")
        } catch (_: RemoteAI.AIError) {
        }
        assertEquals(emptyList<String>(), model.pendingPrompts)
        assertTrue(model.isTurnRunning)
    }

    @Test fun whatNoStructuredSessionTakesGoesToTheTerminalWithItsFiles() = modelTest { scope ->
        val host = FakeComputer("claude")
        host.answer = { name, _ -> if (name == "setSessionMode") mapOf("success" to false, "error" to "in use") else mapOf("success" to true, "ok" to true) }
        host.connect()
        val model = ConversationModel(host, "t", ConversationStyle.phone, scope)
        model.sendPrompt("look", attachments = listOf(RemoteAI.Attachment("a.png", "image/png", byteArrayOf(1))))
        until("typed") { host.typed == listOf("look", "\r") }
        assertEquals(listOf("a.png"), host.attached)
        assertFalse(model.isTurnRunning)
    }

    @Test fun withoutAConnectionNothingIsSentAndNothingWaits() = modelTest { scope ->
        val (host, model) = structured(scope, turn(1))
        host.drop()
        try {
            model.sendPrompt("hello")
            fail("not sent")
        } catch (_: RemoteAI.AIError) {
        }
        assertEquals(emptyList<String>(), model.pendingPrompts)
        assertFalse(model.isTurnRunning)
        model.sendPrompt("/status")
        assertEquals("/status", model.allItems.last().title)
    }

    @Test fun aMessageSentWhileTheSessionIsOpeningNeverReachesTheShell() = modelTest { scope ->
        val host = FakeComputer("claude-ui")
        val first = log(turn(1))
        host.answer = { name, _ -> if (name == "ai:create") first else mapOf("ok" to true) }
        host.connect()
        val model = ConversationModel(host, "t", ConversationStyle.phone, scope)
        host.wire.holdAcks = true
        val opening = scope.async { model.attachStructuredAI(forceModeSwitch = false) }
        until("asked") { host.wire.emitted("ai:create").size == 1 }
        val sending = scope.async { model.sendPrompt("delete the old files") }
        until("sent") { host.wire.emitted("ai:prompt").size == 1 }
        host.wire.holdAcks = false
        host.wire.releaseAll()
        opening.await()
        sending.await()
        assertEquals(emptyList<String>(), host.typed)
        assertEquals(listOf("question 1", "answer 1"), texts(model))
        assertEquals(listOf("delete the old files"), model.pendingPrompts)
        assertTrue("the answer was made before the message came", model.isTurnRunning)
    }

    @Test fun whenTheTurnEndsWhileAMessageFailsItStaysEnded() = modelTest { scope ->
        val (host, model) = structured(scope, turn(1) + listOf(event(4, "user_message", mapOf("text" to "question 2"))), running = true)
        host.answer = { name, _ -> if (name == "ai:prompt") mapOf("ok" to false, "error" to "busy") else mapOf("ok" to true) }
        host.wire.holdAcks = true
        val sending = scope.async { runCatching { model.sendPrompt("and this") } }
        until("sent") { host.wire.emitted("ai:prompt").size == 1 }
        deliver(host, event(5, "turn_complete"))
        host.wire.holdAcks = false
        host.wire.releaseAll()
        sending.await()
        assertFalse(model.isTurnRunning)
    }

    @Test fun aRefusedMessageDoesNotWaitForever() = modelTest { scope ->
        val (host, model) = structured(scope, turn(1))
        model.sendPrompt("hi")
        deliver(host, event(4, "prompt_refused", mapOf("text" to "hi", "reason" to "not now")))
        assertEquals(emptyList<String>(), model.pendingPrompts)
        assertEquals("not now", model.lastError)
    }

    @Test fun aMessageBehindTheRunningTurnStaysWhenTheHostReadsItsLogAnew() = modelTest { scope ->
        val (host, model) = structured(scope, turn(1) + listOf(event(4, "user_message", mapOf("text" to "question 2"))), running = true)
        model.sendPrompt("and this")
        model.sendPrompt("/status")
        deliver(host, mapOf("event" to "conversation_reset", "data" to mapOf(
            "fromSeq" to 1, "epoch" to 2, "isTurnRunning" to true, "queue" to listOf(mapOf("text" to "and this")),
        )))
        assertEquals(listOf("and this"), model.pendingPrompts)
        assertEquals("/status", model.allItems.last().title)
        // `/clear`, from any device.
        deliver(host, mapOf("event" to "conversation_reset", "data" to mapOf("fromSeq" to 0, "epoch" to 3, "isTurnRunning" to false)))
        assertEquals(emptyList<String>(), model.pendingPrompts)
        assertTrue(model.allItems.isEmpty())
    }

    // opening

    @Test fun aConversationOpenedBeforeTheConnectionReadsTheLogAndThenFollows() = modelTest { scope ->
        val host = FakeComputer("claude-ui")
        val first = log(turn(1))
        host.answer = { name, _ -> if (name == "ai:create") first else mapOf("ok" to true) }
        val model = ConversationModel(host, "t", ConversationStyle.phone, scope)
        model.startLive()
        delay(50)
        host.connect()
        until("read") { model.items.lastOrNull()?.text == "answer 1" }
        assertTrue(model.isStructuredAI)
        deliver(host, event(4, "user_message", mapOf("text" to "question 2")))
        deliver(host, event(5, "permission_request", mapOf("requestId" to "p1", "toolName" to "Bash")))
        assertEquals("question 2", model.items.last().text)
        model.answer(ApprovalDecision.Deny)
        until("answered") { host.wire.emitted("ai:permission").size == 1 }
        assertEquals("deny", host.wire.lastPayload("ai:permission")?.get("behavior"))
        assertEquals(emptyList<String>(), host.typed)
        model.stopLive()
    }

    @Test fun whatIsSaidWhileTheLogIsReadIsNeitherLostNorDoubled() = modelTest { scope ->
        val (host, model) = structured(scope, turn(1))
        val log2 = log(
            turn(1) + listOf(event(4, "user_message", mapOf("text" to "question 2")), event(5, "delta", mapOf("text" to "one "))),
            running = true, epoch = 2,
        )
        host.answer = { name, _ -> if (name == "ai:create") log2 else mapOf("ok" to true) }
        host.wire.holdAcks = true
        val reading = scope.async { model.attachStructuredAI(forceModeSwitch = false) }
        until("asked") { host.wire.emitted("ai:create").size == 2 }
        // The host tells everybody that it read its log anew, then answers.
        say(host, 2, mapOf("event" to "conversation_reset", "data" to mapOf("fromSeq" to 1, "epoch" to 2, "isTurnRunning" to true, "queue" to emptyList<Any>())))
        say(host, 2, event(1, "user_message", mapOf("text" to "question 1", "replay" to true)))
        say(host, 2, event(5, "delta", mapOf("text" to "one ", "replay" to true)))
        say(host, 2, event(6, "delta", mapOf("text" to "two ")))
        assertEquals("the conversation on screen stays until the answer is there", 2, model.items.size)
        host.wire.holdAcks = false
        host.wire.releaseAll()
        say(host, 2, event(7, "delta", mapOf("text" to "three")))
        reading.await()
        assertEquals(listOf("question 1", "answer 1", "question 2", "one two three"), texts(model))
        assertTrue(model.isTurnRunning)
    }

    @Test fun aRefusedSessionIsNotAskedForEveryTwoSeconds() = modelTest { scope ->
        val host = FakeComputer("claude-ui")
        host.answer = { name, _ -> if (name == "ai:create") mapOf("ok" to false, "error" to "no") else mapOf("success" to true) }
        host.connect()
        val model = ConversationModel(host, "t", ConversationStyle.phone.copy(atRest = 0.1), scope)
        model.startLive()
        delay(1500)
        assertEquals(1, host.wire.emitted("ai:create").size)
        model.stopLive()
    }

    @Test fun aHiddenConversationDoesNotListenEvenWhenItWasStillOpening() = modelTest { scope ->
        val host = FakeComputer("claude-ui")
        val first = log(turn(1))
        host.answer = { name, _ -> if (name == "ai:create") first else mapOf("ok" to true) }
        host.connect()
        val model = ConversationModel(host, "t", ConversationStyle.phone, scope)
        host.wire.holdAcks = true
        model.startLive()
        until("asked") { host.wire.emitted("ai:create").size == 1 }
        model.stopLive()
        host.wire.holdAcks = false
        host.wire.releaseAll()
        until("read") { model.items.size == 2 }
        model.refreshModelCatalog()
        deliver(host, event(4, "user_message", mapOf("text" to "not heard")))
        assertEquals(2, model.items.size)
        val missed = log(turn(1) + turn(2))
        host.answer = { name, _ -> if (name == "ai:create") missed else mapOf("ok" to true) }
        model.startLive()
        until("read again") { model.items.lastOrNull()?.text == "answer 2" }
        model.stopLive()
    }

    // the chosen model

    @Test fun oldEventsDoNotChangeTheChosenModelOrProvider() = modelTest { scope ->
        val old = listOf(
            event(1, "provider_switched", mapOf("toEngine" to "claude", "model" to "opus")),
            event(2, "options_changed", mapOf("model" to "haiku")),
        )
        val (host, model) = structured(scope, old + listOf(event(3, "user_message", mapOf("text" to "question 1"))))
        model.switchModel("sonnet")
        model.attachStructuredAI(forceModeSwitch = false)
        assertEquals("sonnet", model.activeModel)
        val again = log(old)
        host.answer = { name, _ ->
            when (name) {
                "ai:switchProvider" -> mapOf("ok" to true, "engine" to "codex", "lazy" to true, "model" to "gpt", "session" to emptyMap<String, Any?>())
                "ai:create" -> again
                else -> mapOf("ok" to true)
            }
        }
        model.switchProvider("codex", model = "gpt")
        model.attachStructuredAI(forceModeSwitch = false)
        model.sendPrompt("go on")
        val sent = host.wire.lastPayload("ai:prompt")
        assertEquals("codex", sent?.get("engine"))
        assertEquals("gpt", sent?.get("model"))
    }

    @Test fun anOlderAnswerDoesNotUndoAChangeOfProvider() = modelTest { scope ->
        val (host, model) = structured(scope, turn(1))
        val late = log(turn(1)) + mapOf("modelOptions" to listOf(mapOf("id" to "opus", "label" to "Opus")))
        host.answer = { name, _ ->
            when (name) {
                "ai:switchProvider" -> mapOf(
                    "ok" to true, "engine" to "codex", "lazy" to true, "model" to "gpt",
                    "modelOptions" to listOf(mapOf("id" to "gpt", "label" to "GPT")), "session" to emptyMap<String, Any?>(),
                )
                "ai:create" -> late
                else -> mapOf("ok" to true)
            }
        }
        host.wire.holdAcks = true
        val reading = scope.async { model.attachStructuredAI(forceModeSwitch = false) }
        until("asked") { host.wire.emitted("ai:create").size == 2 }
        val switching = scope.async { model.switchProvider("codex", model = "gpt") }
        until("chosen") { host.wire.heldAckCount == 2 }
        host.wire.holdAcks = false
        host.wire.releaseHeldAcks(listOf(1))
        switching.await()
        host.wire.releaseHeldAcks(listOf(0))
        reading.await()
        assertEquals(listOf("gpt"), model.modelOptions.map { it.id })
        assertEquals("codex", model.engineId)
    }

    // earlier messages

    @Test fun whatWasSaidBeforeTheFirstLiveEventCanBeLoaded() = modelTest { scope ->
        val host = FakeComputer("claude")
        host.answer = { name, _ ->
            if (name == "getSessionTranscript") mapOf("success" to true, "items" to emptyList<Any>())
            else mapOf("ok" to true, "success" to true, "activeEngine" to "claude")
        }
        host.connect()
        val model = ConversationModel(host, "t", ConversationStyle.phone, scope)
        model.refreshModelCatalog()
        model.sendPrompt("question 5")
        for (e in turn(5)) deliver(host, e)
        val next = log(turn(6), hasMore = true)
        host.answer = { name, _ -> if (name == "ai:create") next else mapOf("ok" to false, "error" to "not now") }
        model.attachStructuredAI(forceModeSwitch = false)
        assertEquals(listOf("question 5", "answer 5", "question 6", "answer 6"), texts(model))
        assertTrue(model.hasMoreHistory)
    }

    @Test fun earlierMessagesOfAStructuredSession() = modelTest { scope ->
        val host = FakeComputer("claude-ui")
        val newest = log((13..14).flatMap { turn(it) }, running = true, hasMore = true)
        host.answer = { name, request ->
            when (name) {
                "ai:create" -> newest
                "aiHistory" -> {
                    val before = (request["before"] as? Number)?.toInt() ?: 0
                    val last = (before - 1) / 3
                    mapOf("ok" to true, "events" to turn(last), "hasMore" to (last > 1), "epoch" to 1)
                }
                else -> mapOf("ok" to true)
            }
        }
        host.connect()
        val model = ConversationModel(host, "t", ConversationStyle.phone, scope)
        model.attachStructuredAI(forceModeSwitch = false)
        assertEquals("two turns are too few to open with; four more parts are read", "question 9", model.items.first().text)
        assertTrue(model.hasMoreHistory)
        val newestId = model.items.last().id
        model.loadEarlierHistory()
        model.loadEarlierHistory()
        assertEquals("question 1", model.items.first().text)
        assertEquals("a row stays the same row", newestId, model.items.last().id)
        assertFalse(model.hasMoreHistory)
        assertTrue("old turns that are read later do not end this one", model.isTurnRunning)
    }

    @Test fun aFailedReadOfEarlierMessagesCanBeTriedAgain() = modelTest { scope ->
        val host = FakeComputer("claude")
        var answers = true
        host.answer = { name, request ->
            if (name != "getSessionTranscript") mapOf("success" to true)
            else if (!answers) null
            else {
                val count = minOf((request["maxItems"] as? Number)?.toInt() ?: 0, 900)
                mapOf(
                    "success" to true, "source" to "transcript", "totalCount" to 900, "truncated" to (count < 900),
                    "items" to (0 until count).map { mapOf("role" to if (it % 2 == 0) "user" else "assistant", "text" to "row ${900 - count + it}") },
                )
            }
        }
        host.connect()
        val model = ConversationModel(host, "t", ConversationStyle.phone, scope)
        model.refresh()
        assertEquals("row 300", model.items.first().text)
        answers = false
        model.loadEarlierHistory()
        assertNotNull(model.historyLoadError)
        assertEquals(ConversationModel.BASE_ITEM_LIMIT, model.itemLimit)
        assertTrue(model.hasMoreHistory)
        answers = true
        model.loadEarlierHistory()
        assertEquals("row 0", model.items.first().text)
        assertNull(model.historyLoadError)
        assertFalse(model.hasMoreHistory)
    }

    // the two styles

    @Test fun onlyTheDesktopFollowsTheTerminalAndShowsWorkLogs() = modelTest { scope ->
        for (style in listOf(ConversationStyle.desktop, ConversationStyle.phone)) {
            val host = FakeComputer("claude")
            val rows = listOf(
                mapOf("role" to "user", "text" to "go"), mapOf("role" to "thinking", "text" to "hm"),
                mapOf("role" to "tool", "title" to "Read", "text" to "a"), mapOf("role" to "tool", "title" to "Edit", "text" to "a"),
                mapOf("role" to "assistant", "text" to "done"),
            )
            host.answer = { name, _ ->
                if (name == "getSessionTranscript") mapOf("success" to true, "source" to "transcript", "totalCount" to rows.size, "items" to rows)
                else mapOf("success" to true)
            }
            host.connect()
            val model = ConversationModel(host, "t", style, scope)
            model.startLive()
            until("read") { model.items.size == 5 }
            assertEquals(if (style.followsTerminalOutput) 3 else 4, model.timelineEntries.size)
            val reads = host.wire.emitted("getSessionTranscript").size
            host.wire.deliver("output", mapOf("sessionId" to "t", "data" to "x"))
            delay(600)
            assertEquals(if (style.followsTerminalOutput) 1 else 0, host.wire.emitted("getSessionTranscript").size - reads)
            model.stopLive()
        }
    }
}
