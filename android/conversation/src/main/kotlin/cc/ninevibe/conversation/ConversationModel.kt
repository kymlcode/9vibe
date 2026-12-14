package cc.ninevibe.conversation

import cc.ninevibe.transport.HostConnection
import cc.ninevibe.transport.JsonMaps
import cc.ninevibe.transport.RemoteAI
import cc.ninevibe.transport.TerminalSession
import cc.ninevibe.transport.TerminalSession.TranscriptItem
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.util.UUID
import kotlin.properties.ReadWriteProperty
import kotlin.reflect.KProperty

/** The favourite models cached on the device for the moment before the host answers. The app installs a persistent one. */
interface FavoritesStore {
    fun load(): List<RemoteAI.FavoriteModel>
    fun save(favorites: List<RemoteAI.FavoriteModel>)

    class Memory : FavoritesStore {
        private var cached: List<RemoteAI.FavoriteModel> = emptyList()
        override fun load() = cached
        override fun save(favorites: List<RemoteAI.FavoriteModel>) { cached = favorites }
    }
}

/**
 * One session of a computer, shown as a conversation. The port of the iPhone's `ConversationModel`.
 *
 * It has two sources and changes between them by itself:
 * 1. **Structured** (`ai:*`): the host runs the agent itself and sends every message, thought and tool call as a live event.
 *    Model, effort and permission mode are changed with `ai:options`, never by sending `/model` as a message.
 * 2. **Transcript**: the agent runs in a terminal and its transcript (or the terminal's output) is read again and again.
 *    Sending a message to a supported agent changes to 1; a plain shell stays here.
 *
 * Everything runs in [scope], which must run one thing at a time in order (the app's main dispatcher; a `runBlocking` loop in
 * tests), as the iPhone model runs on the main actor. [onChange] is called after every change of what is shown.
 */
class ConversationModel(
    internal var session: ConversationHost,
    val terminalId: String,
    val style: ConversationStyle,
    internal val scope: CoroutineScope,
    internal val clock: () -> Long = System::currentTimeMillis,
) {
    sealed class Load {
        object Idle : Load()
        object Loading : Load()
        object Loaded : Load()
        data class Failed(val message: String) : Load()
    }

    /** A message sent from here that the conversation does not show yet. */
    internal data class PendingPrompt(
        val shown: String,
        /** What the agent gets: the text with citations and notes about skills. */
        val sent: String,
        /** The host has taken it. */
        val isAccepted: Boolean = false,
        val id: String = UUID.randomUUID().toString(),
    )

    val computerId: String = session.computerId

    /** Called on the scope after any change of what is shown. */
    var onChange: (() -> Unit)? = null
    internal fun changed() { onChange?.invoke() }

    private fun <T> obs(initial: T) = object : ReadWriteProperty<Any?, T> {
        private var v = initial
        override fun getValue(thisRef: Any?, property: KProperty<*>): T = v
        override fun setValue(thisRef: Any?, property: KProperty<*>, value: T) {
            if (v != value) { v = value; changed() }
        }
    }

    // What is shown

    /**
     * Code here that changes the items anywhere but at the end (adding, or changing the last item) bumps [itemsRevision].
     * The list is live: copy it before keeping it.
     */
    internal val itemList = ArrayList<TranscriptItem>()
    val items: List<TranscriptItem> get() = itemList
    internal fun setItems(next: List<TranscriptItem>) {
        itemList.clear(); itemList.addAll(next); changed()
    }
    internal fun touchItems() = changed()

    var timelineEntries: List<TimelineEntry> by obs(emptyList()); internal set
    /** The agent's current task list (only with the activity feed). */
    var taskSteps: List<TaskProgressStep> by obs(emptyList()); internal set
    var turnStartedAt: Long? by obs(null); internal set
    var lastTurnDurationSeconds: Double? by obs(null); internal set
    var source: TerminalSession.SessionTranscript.Source? by obs(null); internal set
    var transcriptAgent: String? by obs(null); internal set
    var totalCount: Int by obs(0); internal set
    var truncated: Boolean by obs(false); internal set
    var load: Load by obs(Load.Idle); internal set
    var lastUpdated: Long? by obs(null); internal set
    var lastError: String? by obs(null); internal set
    /** A person asked to read everything again, and it is being done. */
    var isRefreshing: Boolean by obs(false); internal set
    var isLoadingEarlier: Boolean by obs(false); internal set
    var historyLoadError: String? by obs(null); internal set
    internal var pending: List<PendingPrompt> by obs(emptyList())
    /** Incremented when the whole timeline was exchanged, so that views can put their scroll position right. */
    var layoutResetNonce: Int by obs(0); internal set

    // The structured session

    var isStructuredAI: Boolean by obs(false); internal set
    var isTurnRunning: Boolean by obs(false); internal set
    var activeModel: String by obs(""); internal set
    var activeEffort: String by obs(""); internal set
    var permissionMode: String? by obs(null); internal set
    var modelOptions: List<RemoteAI.ModelOption> by obs(emptyList()); internal set
    /** Every provider that is installed on the computer, whether it can be used now or not. */
    var availableProviders: List<RemoteAI.ProviderCatalog> by obs(emptyList()); internal set
    /** Kept on the host for all devices, and here for the moment before it answers. */
    var favoriteModels: List<RemoteAI.FavoriteModel> by obs(favoritesStore.load()); internal set
    /** The providers that really took a turn here, in order. */
    var agentsUsed: List<String> by obs(emptyList()); internal set
    var activeEngineOverride: String? by obs(null); internal set
    var activePermission: RemoteAI.PermissionRequest? by obs(null); internal set
    var rewindSupport: RemoteAI.RewindSupport? by obs(null); internal set
    var isReverting: Boolean by obs(false); internal set

    // The composer

    /** Kept here by an app that has no other place for what is typed but not sent. */
    var draft: String by obs("")
    var citations: List<ChatCitation> by obs(emptyList())

    // Where the loaded window is

    /** How many transcript items the host is asked for. Grows only with a host that cannot page ([nextItemLimit]). */
    var itemLimit: Int = BASE_ITEM_LIMIT; internal set
    internal var olderExhausted = false
    internal var structuredHasMore = false
    internal var oldestLoadedSeq = 0
    internal var transcriptStartIndex = 0
    internal var transcriptSupportsCursor = false
    internal var hasPaginatedTranscript = false

    private var pollJob: Job? = null
    private var outputDebounce: Job? = null
    private var subscriptions: List<HostConnection.Subscription> = emptyList()
    /** The connection [subscriptions] belong to, and the one the structured session was last read over. */
    private var subscribedConnection: HostConnection? = null
    private var attachedConnection: HostConnection? = null
    private var catalogConnection: HostConnection? = null
    private var fetching = false
    /** The structured session being read. Only one at a time; everybody else waits for its result. */
    internal var attaching: Deferred<Boolean>? = null
    /** Changed when the terminal is the agent's own screen again: an answer asked for before that is not wanted any more. */
    private var attachGeneration = 0
    private var attachFailures = 0
    private var attachNotBefore = Long.MIN_VALUE
    private var isStopped = false
    /** Live events that came while the session was being read. The answer may contain them already. */
    private var heldEvents: List<RemoteAI.WireEvent> = emptyList()
    /** The generation of the host's log that [structuredEvents] are from. */
    internal var logEpoch: Int? = null
    /** The turn on screen is the one a message on its way is going to start; the host has not said so yet. */
    internal var isTurnAssumed = false
    /** Messages the host has not answered for yet. */
    internal var messagesOnTheirWay = 0
    internal var switchingProvider = false
    internal var refreshingCatalog = false
    internal var switchGeneration = 0L
    internal var hasExplicitModelSelection = false
    internal var userLockedUIMode = false
    internal var fastPollUntil = Long.MIN_VALUE
    internal var nextItemID = FIRST_UNNUMBERED_ID
    private var nextLocalItemID = 9_000_000
    internal val toolItemIndexByCallID = HashMap<String, Int>()
    /** Answers to commands handled here, such as `/status`. */
    internal val localItems = ArrayList<TranscriptItem>()
    internal var structuredEvents = ArrayList<RemoteAI.WireEvent>()
    private class Settled(val items: List<TranscriptItem>, val entries: List<TimelineEntry>, var revision: Int)
    /** What [settledEntries] built last, from which items (up to the question), and at which [itemsRevision]. */
    private var settled: Settled? = null
    /** Bumped by every change of the items that is not at their end; until it changes, the settled entries are not compared. */
    internal var itemsRevision = 0
    /** [timelineEntries] begin with the settled entries (no code but [rebuildTimelineEntries] sets them). */
    private var timelineEntriesHaveSettledHead = false

    internal fun now(): Long = clock()

    val status: TerminalSession.AgentStatus? get() = session.agentStatus(terminalId)
    val summary: TerminalSession.Summary? get() = session.summary(terminalId)
    val isConnected: Boolean get() = session.isConnected
    val computerName: String get() = session.computerName

    val agent: AgentKind?
        get() = AgentKind.resolve(activeEngineOverride)
            ?: AgentKind.resolve(summary?.agent)
            ?: AgentKind.resolve(status?.tool)
            ?: AgentKind.resolve(transcriptAgent)
            ?: AgentKind.resolve(session.inferredAgent(terminalId))

    /** The agent, when the host can run it in a structured session. */
    val engineId: String?
        get() = RemoteAI.normalizedEngine(activeEngineOverride)
            ?: RemoteAI.normalizedEngine(summary?.agent)
            ?: RemoteAI.normalizedEngine(status?.tool)
            ?: RemoteAI.normalizedEngine(transcriptAgent)
            ?: RemoteAI.normalizedEngine(agent?.id)

    val pendingPrompts: List<String> get() = pending.map { it.shown }
    val allItems: List<TranscriptItem> get() = if (localItems.isEmpty()) itemList.toList() else itemList + localItems
    val hasConversation: Boolean get() = itemList.isNotEmpty() || localItems.isNotEmpty()

    /** The terminal was opened as a structured session (`claude-ui`), not as the agent's own screen (`claude`). */
    internal val isHostInUIMode: Boolean get() = summary?.agent?.lowercase()?.endsWith("-ui") == true
    private val hasChat: Boolean get() = itemList.any { it.role == TranscriptItem.Role.User || it.role == TranscriptItem.Role.Assistant }
    internal val workingDirectory: String? get() = summary?.cwd ?: summary?.workspacePath

    internal val isTurnEffectivelyActive: Boolean get() = isTurnRunning || (!isStructuredAI && status?.state == TerminalSession.AgentStatus.State.Working)

    internal fun rebuildTimelineEntries() {
        val all: List<TranscriptItem> = if (localItems.isEmpty()) itemList else itemList + localItems
        val (head, reused) = settledEntries(all)
        val tailStart = all.indexOfLast { it.role == TranscriptItem.Role.User }.coerceAtLeast(0)
        val tail = build(all.subList(tailStart, all.size), isTurnEffectivelyActive)
        // The same settled part as last time: only the turn's entries are exchanged, without copying all the others.
        val current = timelineEntries
        val next = ArrayList<TimelineEntry>(head.size + tail.size)
        if (reused && timelineEntriesHaveSettledHead && current.size >= head.size) next.addAll(current.subList(0, head.size)) else next.addAll(head)
        next.addAll(tail)
        timelineEntriesHaveSettledHead = true
        timelineEntries = next
        changed()
        if (style.timeline == ConversationStyle.Timeline.ActivityFeed) {
            taskSteps = ActivityFeedParser.extractCurrentTurnTaskProgress(itemList, isTurnEffectivelyActive)
        }
    }

    private fun build(items: List<TranscriptItem>, isTurnRunning: Boolean): List<TimelineEntry> = when (style.timeline) {
        ConversationStyle.Timeline.ActivityFeed -> TimelineEntry.buildActivityFeed(items.toList(), isTurnRunning)
        ConversationStyle.Timeline.ToolGroups -> TimelineEntry.build(items)
    }

    /**
     * The entries of everything before the last question. A question ends what came before it, so these do not change while
     * the agent answers: they are built once and kept, and only the turn being answered is built again on every event.
     * They are built again when anything before the question is different (earlier messages loaded, a rewind, a tool result
     * for an older call). Also tells whether they are the ones of the last time.
     */
    private fun settledEntries(all: List<TranscriptItem>): Pair<List<TimelineEntry>, Boolean> {
        val split = all.indexOfLast { it.role == TranscriptItem.Role.User }
        if (split <= 0) {
            val reused = settled == null
            settled = null
            return emptyList<TimelineEntry>() to reused
        }
        val cached = settled
        // With the question: it ends the work log before it, at its time.
        if (cached != null && cached.items.size == split + 1 &&
            (cached.revision == itemsRevision || cached.items == all.subList(0, split + 1))
        ) {
            cached.revision = itemsRevision
            return cached.entries to true
        }
        // Built with the question itself, which closes the last work log with its time; the question is in the turn instead.
        val upTo = all.subList(0, split + 1).toList()
        val entries = build(upTo, false).dropLast(1)
        settled = Settled(upTo, entries, itemsRevision)
        return entries to false
    }

    // While it is on screen

    fun startLive() {
        leaveStructuredIfTheTerminalDid()
        if (pollJob != null) return
        isStopped = false
        pollJob = scope.launch {
            while (isActive) {
                poll()
                delay((pollPause * 1000).toLong())
            }
        }
    }

    fun stopLive() {
        isStopped = true
        pollJob?.cancel()
        pollJob = null
        outputDebounce?.cancel()
        outputDebounce = null
        unsubscribe()
        // What happens from here on is not heard: read it again next time.
        attachedConnection = null
    }

    private suspend fun poll() {
        if (!session.isConnected) return
        followConnection()
        attachIfNeeded()
        if (session.liveConnection !== catalogConnection) {
            catalogConnection = session.liveConnection
            scope.launch {
                attaching?.await()
                refreshModelCatalog()
            }
        }
        if (!isStructuredAI) refresh()
    }

    /** Live events arrive by themselves, but none that were sent before this connection, and none count before the log was read. */
    private fun attachIfNeeded() {
        if (attaching != null || !(isStructuredAI || isHostInUIMode) || now() < attachNotBefore) return
        if (!session.isConnected || session.liveConnection === attachedConnection) return
        scope.launch { attachStructuredAI(forceModeSwitch = false) }
    }

    private val pollPause: Double
        get() {
            if (isStructuredAI) return 2.0                       // only looks whether the connection is another one
            if (now() < fastPollUntil) return style.afterSending
            return when (status?.state) {
                TerminalSession.AgentStatus.State.Working -> style.whileWorking
                TerminalSession.AgentStatus.State.Blocked -> style.whileBlocked
                else -> if (pending.isEmpty()) style.atRest else style.whileConfirming
            }
        }

    private fun unsubscribe() {
        subscriptions.forEach { it.cancel() }
        subscriptions = emptyList()
        subscribedConnection = null
    }

    /** Listens on the connection there is now. After a reconnect that is another one, and the old one says nothing any more. */
    internal fun followConnection() {
        val live = session.liveConnection
        if (isStopped || live == null || live === subscribedConnection) return
        unsubscribe()
        subscribedConnection = live
        attachFailures = 0
        attachNotBefore = Long.MIN_VALUE
        val subs = ArrayList<HostConnection.Subscription>()
        // The handlers run on the connection's wire thread: what they do happens on [scope].
        session.ai.subscribe { wire ->
            if (wire.sessionId == terminalId) scope.launch { receive(wire) }
        }?.let { subs.add(it) }
        session.ai.subscribeFavoritesUpdated { favs -> scope.launch { adoptFavorites(favs) } }?.let { subs.add(it) }
        session.ai.subscribeProvidersUpdated { provs -> scope.launch { adoptProviders(provs) } }?.let { subs.add(it) }
        if (style.followsTerminalOutput) {
            subs.add(live.on("output") { payload ->
                if (JsonMaps.mapOf(payload.firstOrNull())?.get("sessionId") != terminalId) return@on
                scope.launch {
                    if (isStructuredAI || pollJob == null) return@launch
                    outputDebounce?.cancel()
                    outputDebounce = scope.launch {
                        delay(280)
                        if (!isStructuredAI) refresh()
                    }
                }
            })
        }
        subscriptions = subs
    }

    /** The session goes to the agent's own screen in the terminal. Without this a stale [isStructuredAI] would keep the transcript from being read on the way back. */
    fun detachStructuredAIForTerminalMode() {
        stopLive()
        userLockedUIMode = false
        leaveStructured()
    }

    private fun leaveStructured() {
        attachGeneration += 1
        isStructuredAI = false
        isTurnAssumed = false
        isTurnRunning = false
        turnStartedAt = null
        activePermission = null
    }

    /** Back from the terminal: what was said there belongs here too. */
    suspend fun syncOnReturnFromTerminal() {
        if (!isHostInUIMode) leaveStructured()
        refresh()
    }

    private fun leaveStructuredIfTheTerminalDid() {
        if (!isStructuredAI || summary?.agent == null || isHostInUIMode || userLockedUIMode || activeEngineOverride != null) return
        leaveStructured()
    }

    // Reading

    /** The Retry button of the error screen: shows the loading screen again, which a poll does not. */
    suspend fun retry() {
        val failed = load as? Load.Failed
        if (failed == null) { refresh(); return }
        load = Load.Loading
        refresh()
        // Nothing could be read (no connection), and no read is running that will tell.
        if (load is Load.Loading && !fetching) load = failed
    }

    suspend fun refresh() {
        if (fetching || switchingProvider || !session.isConnected) return
        leaveStructuredIfTheTerminalDid()
        if (isStructuredAI) {
            attachStructuredAI(forceModeSwitch = false)
            return
        }
        fetching = true
        try {
            // Only the first read shows the loading screen: this also runs as a poll, and a conversation without messages stays empty.
            if (load is Load.Idle) load = Load.Loading
            try {
                readTranscript()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (load is Load.Loading) load = Load.Failed(describe(e))
            }
        } finally {
            fetching = false
        }
    }

    /** The refresh button: connects if need be, and reads everything again even while a poll is running. */
    suspend fun forceRefresh() {
        if (isRefreshing) return
        isRefreshing = true
        val startedAt = now()
        try {
            if (!session.isConnected) {
                session.retry()
                if (!session.isConnected) return
            }
            olderExhausted = false
            if (isStructuredAI) {
                attachStructuredAI(forceModeSwitch = false)
            } else {
                fetching = true
                try {
                    readTranscript(replacing = true)
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    if (itemList.isEmpty()) load = Load.Failed(describe(e))
                } finally {
                    fetching = false
                }
            }
            refreshModelCatalog(force = true)
        } finally {
            // Long enough to be seen.
            val rest = maxOf(0L, 320 - (now() - startedAt))
            scope.launch {
                delay(rest)
                isRefreshing = false
            }
        }
    }

    internal fun describe(e: Throwable): String = e.message ?: e.toString()

    /** [replacing] drops the older pages that were loaded before. */
    private suspend fun readTranscript(replacing: Boolean = false) {
        val t = session.transcript(terminalId, itemLimit, null)
        // A structured session or another provider may have taken over meanwhile; this answer is older than that.
        if (isStructuredAI || switchingProvider) return
        load = Load.Loaded
        lastUpdated = now()
        if (keepsVisibleHistory(t)) return

        var next: List<TranscriptItem> = t.items
        var start = t.startIndex
        if (replacing || t.startIndex == 0) hasPaginatedTranscript = false
        val firstId = itemList.firstOrNull()?.id
        if (hasPaginatedTranscript && t.source == TerminalSession.SessionTranscript.Source.Transcript && firstId != null && firstId < t.startIndex) {
            val older = itemList.filter { it.id < t.startIndex }
            next = older + next
            start = minOf(transcriptStartIndex, older.firstOrNull()?.id ?: start)
        }
        // With the same items the last work log can still have ended.
        val last = timelineEntries.lastOrNull()
        val showsWork = last is TimelineEntry.WorkLog && last.group.isRunning
        if (next != itemList || showsWork != isTurnEffectivelyActive) {
            setItems(next)
            itemsRevision += 1
            rebuildTimelineEntries()
        }
        if (!hasExplicitModelSelection) {
            t.model?.takeIf { it.isNotEmpty() }?.let { activeModel = it }
            t.effort?.takeIf { it.isNotEmpty() }?.let { activeEffort = it }
        }
        source = t.source
        if (activeEngineOverride == null && !t.agent.isNullOrEmpty()) transcriptAgent = t.agent
        if (t.agentsUsed.isNotEmpty()) agentsUsed = t.agentsUsed
        totalCount = t.totalCount
        transcriptStartIndex = start
        transcriptSupportsCursor = t.hasExplicitStartIndex
        truncated = start > 0 || (t.truncated && !hasPaginatedTranscript)
        historyLoadError = null
        confirmPending()
    }

    /**
     * While a session changes hands the host can answer with the bare terminal, or with nothing. That is not the conversation
     * being emptied: `conversation_reset` says so when it is.
     */
    private fun keepsVisibleHistory(transcript: TerminalSession.SessionTranscript): Boolean {
        if (transcript.source == TerminalSession.SessionTranscript.Source.Pty) {
            return isHostInUIMode || userLockedUIMode || activeEngineOverride != null || hasChat
        }
        return transcript.items.isEmpty() && hasChat
    }

    // Earlier messages

    val hasMoreHistory: Boolean
        get() {
            if (isStructuredAI) return structuredHasMore && oldestLoadedSeq > 1
            if (olderExhausted) return false
            if (hasPaginatedTranscript || transcriptStartIndex > 0) return transcriptStartIndex > 0
            return truncated && itemLimit < MAX_ITEM_LIMIT
        }

    suspend fun loadEarlierHistory() {
        if (!hasMoreHistory || isLoadingEarlier || !session.isConnected) return
        isLoadingEarlier = true
        historyLoadError = null
        try {
            if (isStructuredAI) {
                if (pullStructuredHistory(chunks = 4, maxBytes = 192 * 1024)) {
                    rebuildFromStructuredEvents()
                    lastUpdated = now()
                }
            } else if (!loadTranscriptPage()) {
                loadLargerTranscript()
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            historyLoadError = describe(e)
        } finally {
            isLoadingEarlier = false
        }
    }

    /** @return false when the host cannot page or had nothing new */
    private suspend fun loadTranscriptPage(): Boolean {
        if (source != TerminalSession.SessionTranscript.Source.Transcript || !transcriptSupportsCursor || transcriptStartIndex <= 0) return false
        val start = transcriptStartIndex
        val page = session.transcript(terminalId, PAGE_SIZE, start)
        val first = itemList.firstOrNull()?.id ?: start
        val older = page.items.filter { it.id < first }
        if (isStructuredAI || page.startIndex >= start || older.isEmpty()) return false
        itemList.addAll(0, older)
        itemsRevision += 1
        hasPaginatedTranscript = true
        transcriptStartIndex = page.startIndex
        totalCount = maxOf(totalCount, page.totalCount)
        truncated = page.startIndex > 0
        rebuildTimelineEntries()
        lastUpdated = now()
        return true
    }

    /** An older host, or the output of a terminal: everything again, with a larger window. */
    private suspend fun loadLargerTranscript() {
        var waited = 0
        while (fetching && waited < 200) { delay(50); waited += 1 }
        if (fetching || isStructuredAI) return
        fetching = true
        try {
            val before = itemList.size
            val limit = itemLimit
            itemLimit = nextItemLimit(limit)
            try {
                readTranscript()
            } catch (e: Throwable) {
                itemLimit = limit
                throw e
            }
            // The host's own ceiling was reached first.
            if (itemList.size <= before) olderExhausted = true
        } finally {
            fetching = false
        }
    }

    /** @return whether anything was added to [structuredEvents] */
    private suspend fun pullStructuredHistory(chunks: Int, maxBytes: Int, untilUserTurns: Int = Int.MAX_VALUE): Boolean {
        var added = false
        for (i in 0 until chunks) {
            if (!structuredHasMore || oldestLoadedSeq <= 1 || structuredEvents.count { it.event == "user_message" } >= untilUserTurns) break
            val before = oldestLoadedSeq
            val chunk = session.ai.history(terminalId, before, maxBytes)
            // Reset or read again meanwhile: this belongs in front of something that is gone.
            if (oldestLoadedSeq != before) return added
            val older = chunk.events.filter { (it.seq ?: Int.MAX_VALUE) < before }
            if (older.isEmpty()) {
                structuredHasMore = false
                break
            }
            structuredEvents.addAll(0, EventCompaction.compact(older))
            oldestLoadedSeq = older.first().seq ?: maxOf(1, before - older.size)
            structuredHasMore = chunk.hasMore && oldestLoadedSeq > 1
            added = true
        }
        return added
    }

    /** One turn with much tool output can fill the host's first window; then there is hardly any conversation to see. */
    internal suspend fun fillStructuredHistory(userTurns: Int, chunks: Int) {
        try {
            pullStructuredHistory(chunks, 256 * 1024, userTurns)
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
        }
    }

    // The structured session

    /**
     * Reads the host's structured session of this terminal and goes on with its live events.
     * [forceModeSwitch]: make a structured session of a terminal that runs the agent's own screen.
     * [allowEmpty]: an answer without messages is right, not a session that is still being made.
     */
    suspend fun attachStructuredAI(forceModeSwitch: Boolean = true, allowEmpty: Boolean = false): Boolean {
        while (true) {
            val running = attaching ?: break
            val attached = running.await()
            // Good enough, unless this one wants more than that one did.
            if (if (attached) !allowEmpty else !forceModeSwitch) return attached
        }
        val task = scope.async { readStructuredSession(forceModeSwitch, allowEmpty) }
        attaching = task
        return task.await()
    }

    private suspend fun readStructuredSession(forceModeSwitch: Boolean, allowEmpty: Boolean): Boolean {
        try {
            val engine = engineId
            if (!session.isConnected || engine == null || switchingProvider) return false
            val genAttach = attachGeneration
            val genSwitch = switchGeneration
            val wasLocked = userLockedUIMode
            try {
                if (forceModeSwitch) {
                    userLockedUIMode = true
                    try {
                        if (!isHostInUIMode) session.setSessionMode(terminalId, "ui")
                    } catch (e: Throwable) {
                        userLockedUIMode = wasLocked
                        throw e
                    }
                }
                followConnection()
                val connection = session.liveConnection
                val options = LinkedHashMap<String, Any?>()
                if (activeModel.isNotEmpty()) options["model"] = activeModel
                if (activeEffort.isNotEmpty()) options["effort"] = activeEffort
                permissionMode?.takeIf { it.isNotEmpty() }?.let { options["mode"] = it }
                val result = session.ai.create(terminalId, engine, workingDirectory, options)
                // Another provider was chosen, or the terminal is the agent's own screen again: this answer is older than that.
                if (genAttach != attachGeneration || genSwitch != switchGeneration) return false
                if (!isStopped) attachedConnection = connection
                attachFailures = 0
                isStructuredAI = true
                source = TerminalSession.SessionTranscript.Source.Transcript
                if (activeEngineOverride == null && result.engine.isNotEmpty()) transcriptAgent = result.engine
                // A message that is on its way starts a turn the host did not know of yet.
                isTurnAssumed = !result.isTurnRunning && messagesOnTheirWay > 0
                if (!isTurnAssumed) {
                    isTurnRunning = result.isTurnRunning
                    turnStartedAt = if (result.isTurnRunning) now() - maxOf(0.0, result.elapsedMs).toLong() else null
                }
                // Nothing waits behind a turn when there is none.
                if (!result.isTurnRunning) pending = pending.filter { !it.isAccepted }
                result.lastTurnMs?.let { if (it > 0) lastTurnDurationSeconds = it / 1000 }
                if (result.modelOptions.isNotEmpty()) modelOptions = result.modelOptions
                if (result.agentsUsed.isNotEmpty()) agentsUsed = result.agentsUsed
                if (result.model.isNotEmpty() && (!hasExplicitModelSelection || activeModel.isEmpty())) activeModel = result.model
                if (result.effort.isNotEmpty() && (!hasExplicitModelSelection || activeEffort.isEmpty())) activeEffort = result.effort
                permissionMode = result.permissionMode
                activePermission = result.activePermission

                adoptStructuredWindow(result, keepingOlder = !allowEmpty)
                fillStructuredHistory(userTurns = 12, chunks = 4)
                if (genAttach != attachGeneration || genSwitch != switchGeneration) return false
                rebuildFromStructuredEvents(keepingVisibleIfEmpty = !allowEmpty)

                confirmPending()
                load = Load.Loaded
                lastUpdated = now()
                lastError = null
                scope.launch { refreshRewindSupport() }
                return true
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                lastError = describe(e)
                // Each try can start the agent on the computer.
                attachFailures += 1
                attachNotBefore = now() + (minOf(60.0, 2 * Math.pow(2.0, attachFailures.toDouble())) * 1000).toLong()
                return false
            }
        } finally {
            attaching = null
            releaseHeldEvents()
        }
    }

    /** The host sends the newest part of its log. Older parts that were loaded before stay when the two meet without a gap. */
    internal fun adoptStructuredWindow(result: RemoteAI.CreateResult, keepingOlder: Boolean) {
        val first = if (result.fromSeq > 0) result.fromSeq else (result.events.firstOrNull()?.seq ?: 0)
        val older = structuredEvents.filter { (it.seq ?: Int.MAX_VALUE) < first }
        val isSameLog = result.epoch == null || logEpoch == null || result.epoch == logEpoch
        // An event put together from pieces on both sides of `first` would show those pieces twice: then not kept.
        if (keepingOlder && first > 1 && isSameLog && older.lastOrNull()?.let { EventCompaction.throughSeq(it) } == first - 1) {
            structuredEvents = ArrayList(older + EventCompaction.compactFinished(result.events))
            oldestLoadedSeq = older.first().seq ?: first
            // Also when only live events had been heard so far: the log began before them.
            structuredHasMore = result.hasMore && oldestLoadedSeq > 1
        } else {
            structuredEvents = ArrayList(EventCompaction.compactFinished(result.events))
            oldestLoadedSeq = first
            structuredHasMore = result.hasMore && first > 1
        }
        logEpoch = result.epoch ?: logEpoch
    }

    /** The host makes the structured session with the next message: nothing to read first, but live events to follow. */
    internal fun assumeStructuredAI() {
        followConnection()
        // A session that exists already has a log to read.
        if (!isStopped && (isStructuredAI || !isHostInUIMode)) attachedConnection = session.liveConnection
        isStructuredAI = true
        source = TerminalSession.SessionTranscript.Source.Transcript
    }

    // Live events

    private fun receive(wire: RemoteAI.WireEvent) {
        if (attaching != null || switchingProvider) {
            heldEvents = heldEvents + wire
        } else if (isStructuredAI) {
            applyStructuredEvent(wire)
        } else {
            // Another device talks to it, or it was opened before there was a connection: its log comes first.
            attachIfNeeded()
        }
    }

    /** Applies what came after the answer. What the answer contains, and what belongs to a log before it, is dropped. */
    internal fun releaseHeldEvents() {
        if (attaching != null || switchingProvider) return
        val held = heldEvents
        heldEvents = emptyList()
        if (!isStructuredAI) return
        for (wire in held) {
            val epoch = wire.epoch
            val log = logEpoch
            if (epoch != null && log != null) {
                if (if (wire.event == "conversation_reset") epoch <= log else epoch < log) continue
            } else if (wire.event == "conversation_reset") {
                continue
            }
            val seq = wire.seq
            if (seq != null && seq <= (structuredEvents.lastOrNull()?.let { EventCompaction.throughSeq(it) } ?: 0)) continue
            applyStructuredEvent(wire)
        }
    }

    // Items of this device

    internal fun appendLocalItem(title: String, text: String): Int {
        nextLocalItemID += 1
        localItems.add(TranscriptItem(nextLocalItemID, TranscriptItem.Role.Terminal, title = title, text = text, timestamp = now().toDouble()))
        rebuildTimelineEntries()
        lastUpdated = now()
        return nextLocalItemID
    }

    internal fun removeLocalItem(id: Int) {
        localItems.removeAll { it.id == id }
        rebuildTimelineEntries()
    }

    internal fun confirmPending() {
        if (pending.isEmpty()) return
        pending = pending.filter { unconfirmed(listOf(it.sent), itemList).isNotEmpty() }
    }

    companion object {
        const val BASE_ITEM_LIMIT = 600
        const val MAX_ITEM_LIMIT = 20_000
        private const val PAGE_SIZE = 600
        internal const val FIRST_UNNUMBERED_ID = 2_000_000

        /** The favourites cached on the device (the app sets one that survives a restart). */
        @Volatile var favoritesStore: FavoritesStore = FavoritesStore.Memory()

        fun nextItemLimit(current: Int): Int = listOf(1000, 3500, 10_000).firstOrNull { it > current } ?: MAX_ITEM_LIMIT

        /** Keeps only prompts the conversation does not contain yet (compared with its last user messages). */
        internal fun unconfirmed(pending: List<String>, items: List<TranscriptItem>): List<String> {
            if (pending.isEmpty()) return emptyList()
            val recentUser = items.takeLast(40).filter { it.role == TranscriptItem.Role.User }.map { normalize(it.text) }
            return pending.filter { prompt ->
                val p = normalize(prompt)
                !recentUser.any { it == p || it.startsWith(p) || (p.startsWith(it) && it.isNotEmpty()) }
            }
        }

        internal fun normalize(s: String): String = s.split(Regex("\\s+")).filter { it.isNotEmpty() }.joinToString(" ")
    }
}
