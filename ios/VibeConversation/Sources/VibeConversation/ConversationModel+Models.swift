import Foundation
import VibeTransport

// Which models there are, which one is chosen, and the change to another model or provider.
extension ConversationModel {
    /// Fetches the live multi-provider CLI model catalog (`ai:allModels`) plus single-engine fallback (`ai:models`)
    /// so any session can seamlessly switch across all locally configured AI vendors without spawning a turn.
    public func refreshModelCatalog(force: Bool = false) async {
        guard let session, session.isConnected else { return }
        if refreshingCatalog && !force { return }
        refreshingCatalog = true
        defer { refreshingCatalog = false }
        followConnection()
        let cwd = workingDirectory
        do {
            let allCat = try await session.ai.allModels(sessionId: terminalID, cwd: cwd, force: force)
            if !allCat.providers.isEmpty {
                availableProviders = allCat.providers
            }
            if !allCat.favoriteModels.isEmpty || !favoriteModels.isEmpty {
                adoptFavorites(allCat.favoriteModels)
            }
            agentsUsed = allCat.agentsUsed
            if !hasExplicitModelSelection, activeEngineOverride == nil, !allCat.activeEngine.isEmpty {
                activeEngineOverride = allCat.activeEngine
                transcriptAgent = allCat.activeEngine
            }
            let targetEng = engineId ?? (allCat.activeEngine.isEmpty ? nil : allCat.activeEngine)
            if let targetEng,
               let activeProv = allCat.providers.first(where: { $0.engine.caseInsensitiveCompare(targetEng) == .orderedSame }),
               !activeProv.modelOptions.isEmpty {
                modelOptions = activeProv.modelOptions
            }
            if !hasExplicitModelSelection {
                let normPair = RemoteAI.normalizeLegacyModelSelection(
                    engine: targetEng ?? "",
                    model: allCat.activeModel,
                    effort: allCat.activeEffort
                )
                if !normPair.model.isEmpty {
                    activeModel = normPair.model
                } else if activeModel.isEmpty,
                          let targetEng,
                          let activeProv = allCat.providers.first(where: { $0.engine.caseInsensitiveCompare(targetEng) == .orderedSame }),
                          !activeProv.defaultModel.isEmpty {
                    activeModel = activeProv.defaultModel
                }
                if !normPair.effort.isEmpty {
                    activeEffort = normPair.effort
                } else if activeEffort.isEmpty,
                          let targetEng,
                          let activeProv = allCat.providers.first(where: { $0.engine.caseInsensitiveCompare(targetEng) == .orderedSame }),
                          !activeProv.defaultEffort.isEmpty {
                    activeEffort = activeProv.defaultEffort
                }
            }
            return
        } catch {
            // Host may be an older version without `ai:allModels`; fall through to `ai:models`.
        }

        guard let eng = engineId else { return }
        do {
            let cat = try await session.ai.models(engine: eng, sessionId: terminalID, cwd: cwd, force: force)
            if !cat.modelOptions.isEmpty {
                modelOptions = cat.modelOptions
            }
            if !hasExplicitModelSelection {
                if !cat.sessionModel.isEmpty {
                    activeModel = cat.sessionModel
                } else if activeModel.isEmpty, !cat.defaultModel.isEmpty {
                    activeModel = cat.defaultModel
                }
                if !cat.sessionEffort.isEmpty {
                    activeEffort = cat.sessionEffort
                } else if activeEffort.isEmpty, !cat.defaultEffort.isEmpty {
                    activeEffort = cat.defaultEffort
                }
            }
        } catch {
            // Host may be an older version without `ai:models`; local discovery fallback stays active.
        }
    }

    /// 1:1 T3 Code silent immediate model & effort switching:
    /// Updates session model selection immediately and persists it to the host via `ai:options`
    /// WITHOUT tearing down a running PTY TUI (no `already has an active writer` or disconnect!)
    /// and WITHOUT ever sending `/model` as a chat prompt.
    public func switchModel(_ modelID: String? = nil, effort: String? = nil, mode: String? = nil) async throws {
        let cleanModel = modelID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanEffort = effort?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanMode = mode?.trimmingCharacters(in: .whitespacesAndNewlines)

        // Immediately commit selection locally so UI reflects the chosen model right away (T3 Code ModelSelection).
        if let cleanModel, !cleanModel.isEmpty {
            let norm = RemoteAI.normalizeLegacyModelSelection(engine: engineId ?? "", model: cleanModel, effort: cleanEffort ?? "")
            activeModel = norm.model
            if cleanEffort == nil && !norm.effort.isEmpty {
                activeEffort = norm.effort
            }
            hasExplicitModelSelection = true
        }
        if let cleanEffort {
            activeEffort = cleanEffort
            hasExplicitModelSelection = true
        }
        if let cleanMode, !cleanMode.isEmpty {
            permissionMode = cleanMode
        }

        guard let session, session.isConnected, engineId != nil else {
            // Keep the local selection cleanly without surfacing a scary reconnect error; it will ride along on next turn.
            lastError = nil
            return
        }

        do {
            try await session.ai.setOptions(
                sessionId: terminalID,
                engine: engineId,
                model: cleanModel,
                effort: cleanEffort,
                mode: cleanMode
            )
            lastError = nil
        } catch RemoteAI.AIError.notConnected {
            // Transient reconnect window: local selection is already applied and will pass in ai:create / next prompt.
            lastError = nil
        }
    }

    /// Zero-latency cross-provider model switch (modeled on T3 Code's `useApplyThreadModelPick`).
    /// Validates real-time local provider availability, updates selection metadata in < 2ms without
    /// rebuilding the live timeline on lazy host replies, and defers process swap/handoff to `sendPrompt`.
    public func switchProvider(
        _ targetEngine: String,
        model: String? = nil,
        effort: String? = nil
    ) async throws {
        guard let normalized = RemoteAI.normalizedEngine(from: targetEngine) else {
            throw RemoteAI.AIError.hostRefused(AppText.string("Unsupported provider: \(targetEngine)"))
        }
        if let targetProv = availableProviders.first(where: { $0.engine.caseInsensitiveCompare(normalized) == .orderedSame }),
           !targetProv.available {
            let reason = targetProv.unavailableReason ?? AppText.string("\(targetProv.label) is currently unavailable.")
            lastError = reason
            throw RemoteAI.AIError.hostRefused(reason)
        }
        if normalized == engineId {
            try await switchModel(model, effort: effort)
            return
        }
        if isTurnRunning {
            throw RemoteAI.AIError.hostRefused(AppText.string("Stop the current turn before switching providers."))
        }
        guard let session, session.isConnected else {
            throw RemoteAI.AIError.notConnected
        }

        switchGeneration &+= 1
        let gen = switchGeneration

        let cleanModel = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanEffort = effort?.trimmingCharacters(in: .whitespacesAndNewlines)
        let previousEngine = activeEngineOverride
        let previousTranscriptAgent = transcriptAgent
        let previousModel = activeModel
        let previousEffort = activeEffort
        let previousModelOptions = modelOptions
        let previousAgentsUsed = agentsUsed
        let previousHasExplicitModelSelection = hasExplicitModelSelection
        let previousItems = items
        let previousTotalCount = totalCount
        let previousTruncated = truncated

        // Optimistically update the composer badge & provider catalog on frame 0 (0ms perceived switch).
        userLockedUIMode = true
        activeEngineOverride = normalized
        transcriptAgent = normalized
        hasExplicitModelSelection = true
        if let cleanModel, !cleanModel.isEmpty {
            activeModel = cleanModel
        } else if let prov = availableProviders.first(where: { $0.engine == normalized }) {
            activeModel = prov.defaultModel
        } else {
            activeModel = ""
        }
        if let cleanEffort, !cleanEffort.isEmpty {
            activeEffort = cleanEffort
        } else if let prov = availableProviders.first(where: { $0.engine == normalized }) {
            activeEffort = prov.defaultEffort
        } else {
            activeEffort = ""
        }
        if let prov = availableProviders.first(where: { $0.engine == normalized }), !prov.modelOptions.isEmpty {
            modelOptions = prov.modelOptions
        }
        // Do NOT optimistically append `normalized` to `agentsUsed` here — stacked logos must
        // only include providers that ACTUALLY sent conversation turns, not mere switches.

        switchingProvider = true
        defer {
            if gen == switchGeneration {
                switchingProvider = false
                releaseHeldEvents()
            }
        }

        do {
            followConnection()
            let cwd = workingDirectory
            let result = try await session.ai.switchProvider(
                sessionId: terminalID,
                engine: normalized,
                model: cleanModel,
                effort: cleanEffort,
                cwd: cwd
            )
            // Latest pick wins: ignore superseded switch responses.
            guard gen == switchGeneration else { return }

            activeEngineOverride = result.engine
            transcriptAgent = result.engine
            if !result.modelOptions.isEmpty { modelOptions = result.modelOptions }
            if !result.model.isEmpty { activeModel = result.model }
            if !result.effort.isEmpty { activeEffort = result.effort }
            agentsUsed = result.agentsUsed

            session.applyLocalAgentUpdate(
                sessionId: terminalID,
                agent: "\(result.engine)-ui",
                agentsUsed: agentsUsed
            )

            // Zero-latency lazy switch: keep existing chat turns 100% untouched (no reload, no scroll jump),
            // or hydrate the archived conversation returned by the host if the timeline had no chat turns yet.
            if result.lazy {
                let currentHasChat = items.contains { $0.role == .user || $0.role == .assistant }
                if !currentHasChat && !result.events.isEmpty {
                    source = .transcript
                    adoptStructuredWindow(result, keepingOlder: false)
                    rebuildFromStructuredEvents()
                    load = .loaded
                    lastUpdated = Date()
                }
                lastError = nil
                return
            }

            assumeStructuredAI()
            permissionMode = result.permissionMode
            activePermission = result.activePermission
            isTurnRunning = result.isTurnRunning
            turnStartedAt = nil

            adoptStructuredWindow(result, keepingOlder: false)
            await fillStructuredHistory(from: session, userTurns: max(20, previousItems.filter { $0.role == .user }.count), chunks: 8)
            guard gen == switchGeneration else { return }

            rebuildFromStructuredEvents()
            let hasWork = items.contains { $0.role != .terminal }
            if !hasWork, previousItems.contains(where: { $0.role != .terminal }) || items.isEmpty {
                items = previousItems
                itemsRevision &+= 1
                totalCount = previousTotalCount
                truncated = previousTruncated
                rebuildTimelineEntries()
            }

            layoutResetNonce += 1
            lastUpdated = Date()
            lastError = nil
            Task { [weak self] in
                await self?.refreshRewindSupport()
            }
        } catch {
            // Roll back ALL optimistic state only if no newer switch superseded this one.
            if gen == switchGeneration {
                activeEngineOverride = previousEngine
                transcriptAgent = previousTranscriptAgent
                activeModel = previousModel
                activeEffort = previousEffort
                modelOptions = previousModelOptions
                agentsUsed = previousAgentsUsed
                hasExplicitModelSelection = previousHasExplicitModelSelection
                lastError = error.localizedDescription
            }
            throw error
        }
    }

    public func isFavoriteModel(engine: String, model: String) -> Bool {
        let key = RemoteAI.FavoriteModel(engine: engine, model: model).compositeKey
        return favoriteModels.contains { $0.compositeKey == key }
    }

    public func toggleFavoriteModel(engine: String, model: String) {
        let target = RemoteAI.FavoriteModel(engine: engine, model: model)
        guard !target.engine.isEmpty, !target.model.isEmpty else { return }
        let currentlyFav = favoriteModels.contains { $0.compositeKey == target.compositeKey }
        let nextFav = !currentlyFav
        if nextFav {
            favoriteModels.append(target)
        } else {
            favoriteModels.removeAll { $0.compositeKey == target.compositeKey }
        }
        Self.saveCachedFavorites(favoriteModels)
        guard let session, session.isConnected else { return }
        Task { [weak self] in
            if let synced = try? await session.ai.setFavoriteModel(engine: target.engine, model: target.model, favorite: nextFav) {
                self?.adoptFavorites(synced)
            }
        }
    }

    private static let favoritesDefaultsKey = "tao.favoriteModels.v1"

    static func loadCachedFavorites() -> [RemoteAI.FavoriteModel] {
        guard let data = UserDefaults.standard.data(forKey: favoritesDefaultsKey),
              let decoded = try? JSONDecoder().decode([RemoteAI.FavoriteModel].self, from: data) else {
            return []
        }
        return decoded
    }

    private static func saveCachedFavorites(_ favorites: [RemoteAI.FavoriteModel]) {
        if let data = try? JSONEncoder().encode(favorites) {
            UserDefaults.standard.set(data, forKey: favoritesDefaultsKey)
        }
    }

    func adoptFavorites(_ favorites: [RemoteAI.FavoriteModel]) {
        favoriteModels = favorites
        Self.saveCachedFavorites(favorites)
    }

    func adoptProviders(_ providers: [RemoteAI.ProviderCatalog]) {
        guard !providers.isEmpty else { return }
        availableProviders = providers
        if let engineId, let active = providers.first(where: { $0.engine.caseInsensitiveCompare(engineId) == .orderedSame }),
           !active.modelOptions.isEmpty {
            modelOptions = active.modelOptions
        }
    }
}
