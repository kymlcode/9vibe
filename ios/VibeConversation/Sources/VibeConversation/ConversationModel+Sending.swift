import Foundation
import VibeTransport

// Messages, commands, files, answers to permission prompts, and stopping.
extension ConversationModel {
    /// Sends what the composer holds.
    /// - `/status`, `/doctor`, `/plan` and `/model x` are answered here.
    /// - A supported agent gets it through its structured session (`ai:prompt`), which is made when there is none.
    /// - Everything else is typed into the terminal.
    /// - Parameter displayText: what the waiting message shows, when the agent gets more than was typed.
    public func sendPrompt(_ outgoingText: String, displayText: String? = nil, attachments: [RemoteAI.Attachment] = []) async throws {
        guard let session else { throw RemoteAI.AIError.notConnected }
        let text = outgoingText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty else { return }
        if attachments.isEmpty, try await runLocalCommand(text, on: session) { return }
        guard session.isConnected else { throw RemoteAI.AIError.notConnected }

        if let engine = engineId {
            let shown = (displayText ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
            if try await sendStructured(text, shown: shown, attachments: attachments, engine: engine, on: session) { return }
        }
        for file in attachments {
            try await session.attachFile(filename: file.filename, mimeType: file.mimeType, data: file.data, to: terminalID)
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
        if text.isEmpty { try sendKey("\r") } else { try send(text) }
        fastPollUntil = Date().addingTimeInterval(5)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            await self?.refresh()
        }
    }

    /// @returns whether it was one
    private func runLocalCommand(_ text: String, on session: any ConversationHost) async throws -> Bool {
        let command = text.lowercased()
        if command == "/status" {
            appendLocalItem(title: "/status", text: [
                AppText.string("Engine: \(engineId ?? agent?.displayName ?? "shell")"),
                AppText.string("Model: \(activeModel.isEmpty ? AppText.string("default") : activeModel)"),
                AppText.string("Effort: \(activeEffort.isEmpty ? AppText.string("default") : activeEffort)"),
                AppText.string("Mode: \(isStructuredAI ? AppText.string("Structured AI") : "Terminal PTY")"),
                AppText.string("Working directory: \(workingDirectory ?? "-")"),
                AppText.string("Session ID: \(terminalID)"),
            ].joined(separator: "\n"))
            return true
        }
        if command == "/doctor", let engine = engineId {
            let running = appendLocalItem(title: "/doctor", text: AppText.string("Running \(engine) diagnostics…"))
            defer { removeLocalItem(running) }
            let output = try await session.ai.doctor(engine: engine, cwd: workingDirectory)
            appendLocalItem(title: "/doctor", text: output.isEmpty ? AppText.string("Environment OK.") : output)
            return true
        }
        if command == "/plan", engineId != nil {
            try await switchModel(mode: "plan")
            appendLocalItem(title: "/plan", text: AppText.string("Switched session to Plan mode."))
            return true
        }
        if command.hasPrefix("/model ") {
            let model = text.dropFirst(7).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !model.isEmpty else { return false }
            try await switchModel(model)
            return true
        }
        return false
    }

    /// @returns false when the host does not run this terminal as a structured session; then it is for the terminal
    private func sendStructured(
        _ text: String, shown: String, attachments: [RemoteAI.Attachment], engine: String, on session: any ConversationHost
    ) async throws -> Bool {
        let isClear = text == "/clear"
        if !isClear, let provider = availableProviders.first(where: { $0.engine.caseInsensitiveCompare(engine) == .orderedSame }), !provider.available {
            let reason = provider.unavailableReason ?? AppText.string("\(provider.label) is currently unavailable.")
            lastError = reason
            throw RemoteAI.AIError.hostRefused(reason)
        }
        let prompt = PendingPrompt(shown: shown, sent: text)
        if !isClear { messagesOnTheirWay += 1 }
        defer { if !isClear { messagesOnTheirWay -= 1 } }
        func takeBack() {
            pending.removeAll { $0.id == prompt.id }
            // A turn that the host told of goes on: this was one more message during it.
            if isTurnAssumed {
                isTurnAssumed = false
                isTurnRunning = false
                turnStartedAt = nil
            }
            rebuildTimelineEntries()
        }
        if isClear {
            localItems.removeAll()
            pending.removeAll()
            taskSteps.removeAll()
        } else {
            // At once, not when the host says that it has it.
            if !shown.isEmpty { pending.append(prompt) }
            if !isTurnRunning {
                isTurnAssumed = true
                isTurnRunning = true
                turnStartedAt = Date()
            }
        }
        rebuildTimelineEntries()

        if isStructuredAI {
            followConnection()
        } else if isHostInUIMode || userLockedUIMode || activeEngineOverride != nil {
            // The host makes the session with this message, or has it already and it is still being read here. In such a terminal
            // there is a bare shell, which must never get a message meant for the agent.
            assumeStructuredAI()
        } else if await attachStructuredAI(forceModeSwitch: true) {
            // It got the log, and goes on below.
        } else if isHostInUIMode || userLockedUIMode {
            assumeStructuredAI()
        } else {
            takeBack()
            return false
        }
        do {
            try await session.ai.sendPrompt(
                sessionId: terminalID,
                message: text,
                cwd: workingDirectory,
                attachments: attachments,
                engine: engineId ?? engine,
                model: activeModel.isEmpty ? nil : activeModel,
                effort: activeEffort.isEmpty ? nil : activeEffort
            )
        } catch {
            takeBack()
            throw error
        }
        if let index = pending.firstIndex(where: { $0.id == prompt.id }) { pending[index].isAccepted = true }
        if !isClear, !agentsUsed.contains(engine) {
            agentsUsed.append(engine)
            session.applyLocalAgentUpdate(sessionId: terminalID, agent: "\(engine)-ui", agentsUsed: agentsUsed)
        }
        lastError = nil
        return true
    }

    /// Types a message and Enter into the terminal.
    public func send(_ text: String) throws {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let session else { return }
        try session.sendInput(text.contains("\n") ? "\u{1b}[200~\(text)\u{1b}[201~" : text, to: terminalID)
        fastPollUntil = Date().addingTimeInterval(4)
        // A separate Enter: some agents treat a CR inside the same write as part of the pasted text.
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard let self else { return }
            try? self.session?.sendInput("\r", to: self.terminalID)
        }
        pending.append(PendingPrompt(shown: text, sent: text))
    }

    public func sendKey(_ bytes: String) throws {
        try session?.sendInput(bytes, to: terminalID)
    }

    // MARK: Permission prompts

    /// A structured session asks for this one use only; in a terminal it depends on the agent's menu.
    public var canAllowAlways: Bool {
        activePermission == nil && ApprovalKeys.keys(for: .allowAlways, agent: agent) != nil
    }

    public func answer(_ decision: ApprovalDecision) throws {
        guard let session else { return }
        if let permission = activePermission {
            activePermission = nil
            Task { [terminalID] in
                try? await session.ai.resolvePermission(
                    sessionId: terminalID, requestId: permission.requestId, behavior: decision == .deny ? "deny" : "allow"
                )
            }
            return
        }
        // There the terminal is a bare shell. The question will come with the log.
        if isStructuredAI || isHostInUIMode {
            Task { [weak self] in await self?.attachStructuredAI(forceModeSwitch: false) }
            return
        }
        guard let keys = ApprovalKeys.keys(for: decision, agent: agent) else { return }
        try session.sendInput(keys, to: terminalID)
    }

    // MARK: Stopping

    /// Stops the turn and tells when the host did not take it.
    public func stopTurn() async throws {
        guard let session else { throw RemoteAI.AIError.notConnected }
        guard isStructuredAI || isHostInUIMode else { return try interrupt() }
        showAsStopped()
        try await session.ai.stop(sessionId: terminalID)
    }

    public func interrupt() throws {
        guard let session else { return }
        if isStructuredAI || isHostInUIMode {
            showAsStopped()
            Task { [terminalID] in try? await session.ai.stop(sessionId: terminalID) }
            return
        }
        pending.removeAll()
        let key = ApprovalKeys.interrupt(agent: agent)
        try session.sendInput(key, to: terminalID)
        guard key == "\u{1b}" else { return }
        // Some agents only clear their input with a single Esc.
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 160_000_000)
            guard let self, self.status?.state == .working else { return }
            try? self.session?.sendInput("\u{03}", to: self.terminalID)
        }
    }

    private func showAsStopped() {
        pending.removeAll()
        isTurnAssumed = false
        isTurnRunning = false
        turnStartedAt = nil
        activePermission = nil
        settleRunningToolItems()
        rebuildTimelineEntries()
    }
}
