package cc.ninevibe.conversation

import cc.ninevibe.transport.AppText
import cc.ninevibe.transport.RemoteAI
import cc.ninevibe.transport.TerminalSession.SessionTranscript.Source
import cc.ninevibe.transport.TerminalSession.TranscriptItem
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

// Which models there are, which one is chosen, and the change to another model or provider.

private fun List<RemoteAI.ProviderCatalog>.forEngine(engine: String) = firstOrNull { it.engine.equals(engine, ignoreCase = true) }

/**
 * Fetches the live multi-provider CLI model catalog (`ai:allModels`) plus the single-engine fallback (`ai:models`) so any session
 * can switch across all locally configured AI vendors without spawning a turn.
 */
suspend fun ConversationModel.refreshModelCatalog(force: Boolean = false) {
    if (!session.isConnected) return
    if (refreshingCatalog && !force) return
    refreshingCatalog = true
    try {
        followConnection()
        val cwd = workingDirectory
        try {
            val allCat = session.ai.allModels(terminalId, cwd, force)
            if (allCat.providers.isNotEmpty()) availableProviders = allCat.providers
            if (allCat.favoriteModels.isNotEmpty() || favoriteModels.isNotEmpty()) adoptFavorites(allCat.favoriteModels)
            agentsUsed = allCat.agentsUsed
            if (!hasExplicitModelSelection && activeEngineOverride == null && allCat.activeEngine.isNotEmpty()) {
                activeEngineOverride = allCat.activeEngine
                transcriptAgent = allCat.activeEngine
            }
            val targetEng = engineId ?: allCat.activeEngine.ifEmpty { null }
            val activeProv = targetEng?.let { allCat.providers.forEngine(it) }
            if (activeProv != null && activeProv.modelOptions.isNotEmpty()) modelOptions = activeProv.modelOptions
            if (!hasExplicitModelSelection) {
                val norm = RemoteAI.normalizeLegacyModelSelection(targetEng ?: "", allCat.activeModel, allCat.activeEffort)
                if (norm.first.isNotEmpty()) {
                    activeModel = norm.first
                } else if (activeModel.isEmpty() && activeProv != null && activeProv.defaultModel.isNotEmpty()) {
                    activeModel = activeProv.defaultModel
                }
                if (norm.second.isNotEmpty()) {
                    activeEffort = norm.second
                } else if (activeEffort.isEmpty() && activeProv != null && activeProv.defaultEffort.isNotEmpty()) {
                    activeEffort = activeProv.defaultEffort
                }
            }
            return
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            // Host may be an older version without `ai:allModels`; fall through to `ai:models`.
        }

        val eng = engineId ?: return
        try {
            val cat = session.ai.models(eng, terminalId, cwd, force)
            if (cat.modelOptions.isNotEmpty()) modelOptions = cat.modelOptions
            if (!hasExplicitModelSelection) {
                if (cat.sessionModel.isNotEmpty()) activeModel = cat.sessionModel
                else if (activeModel.isEmpty() && cat.defaultModel.isNotEmpty()) activeModel = cat.defaultModel
                if (cat.sessionEffort.isNotEmpty()) activeEffort = cat.sessionEffort
                else if (activeEffort.isEmpty() && cat.defaultEffort.isNotEmpty()) activeEffort = cat.defaultEffort
            }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            // Host may be an older version without `ai:models`; local discovery fallback stays active.
        }
    } finally {
        refreshingCatalog = false
    }
}

/**
 * Silent immediate model and effort switching: updates the session's selection at once and persists it to the host via
 * `ai:options`, without tearing down a running terminal and without ever sending `/model` as a chat prompt.
 */
suspend fun ConversationModel.switchModel(modelId: String? = null, effort: String? = null, mode: String? = null) {
    val cleanModel = modelId?.trim()
    val cleanEffort = effort?.trim()
    val cleanMode = mode?.trim()

    // Immediately commit selection locally so the UI reflects the chosen model right away.
    if (!cleanModel.isNullOrEmpty()) {
        val norm = RemoteAI.normalizeLegacyModelSelection(engineId ?: "", cleanModel, cleanEffort ?: "")
        activeModel = norm.first
        if (cleanEffort == null && norm.second.isNotEmpty()) activeEffort = norm.second
        hasExplicitModelSelection = true
    }
    if (cleanEffort != null) {
        activeEffort = cleanEffort
        hasExplicitModelSelection = true
    }
    if (!cleanMode.isNullOrEmpty()) permissionMode = cleanMode

    if (!session.isConnected || engineId == null) {
        // Keep the local selection without surfacing a reconnect error; it will ride along on the next turn.
        lastError = null
        return
    }
    try {
        session.ai.setOptions(terminalId, engineId, cleanModel, cleanEffort, cleanMode)
        lastError = null
    } catch (e: RemoteAI.AIError.NotConnected) {
        // Transient reconnect window: the local selection is already applied and will pass in ai:create / the next prompt.
        lastError = null
    }
}

/**
 * Cross-provider model switch. Validates the provider is available, updates the selection at once, and lets the host swap the
 * process; a failed switch rolls everything back.
 */
suspend fun ConversationModel.switchProvider(targetEngine: String, model: String? = null, effort: String? = null) {
    val normalized = RemoteAI.normalizedEngine(targetEngine)
        ?: throw RemoteAI.AIError.HostRefused(AppText.string("Unsupported provider: %s", targetEngine))
    val targetProv = availableProviders.forEngine(normalized)
    if (targetProv != null && !targetProv.available) {
        val reason = targetProv.unavailableReason ?: AppText.string("%s is currently unavailable.", targetProv.label)
        lastError = reason
        throw RemoteAI.AIError.HostRefused(reason)
    }
    if (normalized == engineId) {
        switchModel(model, effort)
        return
    }
    if (isTurnRunning) throw RemoteAI.AIError.HostRefused(AppText.string("Stop the current turn before switching providers."))
    if (!session.isConnected) throw RemoteAI.AIError.NotConnected

    switchGeneration += 1
    val gen = switchGeneration

    val cleanModel = model?.trim()
    val cleanEffort = effort?.trim()
    val previousEngine = activeEngineOverride
    val previousTranscriptAgent = transcriptAgent
    val previousModel = activeModel
    val previousEffort = activeEffort
    val previousModelOptions = modelOptions
    val previousAgentsUsed = agentsUsed
    val previousHasExplicit = hasExplicitModelSelection
    val previousItems = itemList.toList()
    val previousTotalCount = totalCount
    val previousTruncated = truncated

    // Optimistically update the composer badge and provider catalog at once.
    userLockedUIMode = true
    activeEngineOverride = normalized
    transcriptAgent = normalized
    hasExplicitModelSelection = true
    val prov = availableProviders.firstOrNull { it.engine == normalized }
    activeModel = if (!cleanModel.isNullOrEmpty()) cleanModel else prov?.defaultModel ?: ""
    activeEffort = if (!cleanEffort.isNullOrEmpty()) cleanEffort else prov?.defaultEffort ?: ""
    if (prov != null && prov.modelOptions.isNotEmpty()) modelOptions = prov.modelOptions
    // Do NOT optimistically append the engine to agentsUsed: stacked logos must only include providers that ACTUALLY sent turns.

    switchingProvider = true
    try {
        try {
            followConnection()
            val cwd = workingDirectory
            val result = session.ai.switchProvider(terminalId, normalized, cleanModel, cleanEffort, cwd)
            // Latest pick wins: ignore superseded switch responses.
            if (gen != switchGeneration) return

            activeEngineOverride = result.engine
            transcriptAgent = result.engine
            if (result.modelOptions.isNotEmpty()) modelOptions = result.modelOptions
            if (result.model.isNotEmpty()) activeModel = result.model
            if (result.effort.isNotEmpty()) activeEffort = result.effort
            agentsUsed = result.agentsUsed

            session.applyLocalAgentUpdate(terminalId, "${result.engine}-ui", agentsUsed)

            // Lazy switch: keep existing chat turns untouched (no reload, no scroll jump), or hydrate the archived conversation
            // returned by the host if the timeline had no chat turns yet.
            if (result.lazy) {
                val currentHasChat = itemList.any { it.role == TranscriptItem.Role.User || it.role == TranscriptItem.Role.Assistant }
                if (!currentHasChat && result.events.isNotEmpty()) {
                    source = Source.Transcript
                    adoptStructuredWindow(result, keepingOlder = false)
                    rebuildFromStructuredEvents()
                    load = ConversationModel.Load.Loaded
                    lastUpdated = now()
                }
                lastError = null
                return
            }

            assumeStructuredAI()
            permissionMode = result.permissionMode
            activePermission = result.activePermission
            isTurnRunning = result.isTurnRunning
            turnStartedAt = null

            adoptStructuredWindow(result, keepingOlder = false)
            fillStructuredHistory(userTurns = maxOf(20, previousItems.count { it.role == TranscriptItem.Role.User }), chunks = 8)
            if (gen != switchGeneration) return

            rebuildFromStructuredEvents()
            val hasWork = itemList.any { it.role != TranscriptItem.Role.Terminal }
            if (!hasWork && (previousItems.any { it.role != TranscriptItem.Role.Terminal } || itemList.isEmpty())) {
                setItems(previousItems)
                itemsRevision += 1
                totalCount = previousTotalCount
                truncated = previousTruncated
                rebuildTimelineEntries()
            }

            layoutResetNonce += 1
            lastUpdated = now()
            lastError = null
            scope.launch { refreshRewindSupport() }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Throwable) {
            // Roll back all optimistic state only if no newer switch superseded this one.
            if (gen == switchGeneration) {
                activeEngineOverride = previousEngine
                transcriptAgent = previousTranscriptAgent
                activeModel = previousModel
                activeEffort = previousEffort
                modelOptions = previousModelOptions
                agentsUsed = previousAgentsUsed
                hasExplicitModelSelection = previousHasExplicit
                lastError = describe(e)
            }
            throw e
        }
    } finally {
        if (gen == switchGeneration) {
            switchingProvider = false
            releaseHeldEvents()
        }
    }
}

fun ConversationModel.isFavoriteModel(engine: String, model: String): Boolean {
    val key = RemoteAI.FavoriteModel(engine, model).compositeKey
    return favoriteModels.any { it.compositeKey == key }
}

fun ConversationModel.toggleFavoriteModel(engine: String, model: String) {
    val target = RemoteAI.FavoriteModel(engine, model)
    if (target.engine.isEmpty() || target.model.isEmpty()) return
    val currentlyFav = favoriteModels.any { it.compositeKey == target.compositeKey }
    val nextFav = !currentlyFav
    favoriteModels = if (nextFav) favoriteModels + target else favoriteModels.filter { it.compositeKey != target.compositeKey }
    ConversationModel.favoritesStore.save(favoriteModels)
    if (!session.isConnected) return
    scope.launch {
        try {
            adoptFavorites(session.ai.setFavoriteModel(target.engine, target.model, nextFav))
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
        }
    }
}

internal fun ConversationModel.adoptFavorites(favorites: List<RemoteAI.FavoriteModel>) {
    favoriteModels = favorites
    ConversationModel.favoritesStore.save(favorites)
}

internal fun ConversationModel.adoptProviders(providers: List<RemoteAI.ProviderCatalog>) {
    if (providers.isEmpty()) return
    availableProviders = providers
    val eng = engineId ?: return
    val active = providers.forEngine(eng)
    if (active != null && active.modelOptions.isNotEmpty()) modelOptions = active.modelOptions
}
