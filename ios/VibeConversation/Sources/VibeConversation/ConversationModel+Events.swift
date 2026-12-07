import Foundation
import VibeTransport

// The host's live `ai:event` stream, turned into timeline items.
extension ConversationModel {
    /// Makes the items again from all events there are. `keepingVisibleIfEmpty`: a session that is still being made answers
    /// with nothing, and the conversation on screen must not go blank for that.
    func rebuildFromStructuredEvents(keepingVisibleIfEmpty: Bool = false) {
        let visible = (items, toolItemIndexByCallID)
        items.removeAll(keepingCapacity: true)
        itemsRevision &+= 1
        toolItemIndexByCallID.removeAll(keepingCapacity: true)
        nextItemID = Self.firstUnnumberedID
        for event in structuredEvents { applyStructuredEvent(event, isReplay: true) }
        if keepingVisibleIfEmpty, items.isEmpty, !visible.0.isEmpty {
            (items, toolItemIndexByCallID) = visible
        } else {
            totalCount = items.count
            truncated = structuredHasMore
        }
        rebuildTimelineEntries()
    }

    /// Stable ID namespace for structured AI events (`1_000_000 + seq`), so prepending older `aiHistory` chunks
    /// never shifts IDs of already-rendered timeline rows and never collides with transcript IDs (`0 ..< totalCount`).
    private func allocateStructuredItemID(for wire: RemoteAI.WireEvent) -> Int {
        if let seq = wire.seq, seq > 0, seq < 900_000 {
            return 1_000_000 + seq
        }
        nextItemID += 1
        return nextItemID
    }

    func applyStructuredEvent(_ wire: RemoteAI.WireEvent, isReplay: Bool = false) {
        let data = wire.data
        let eventTs: Double? = wire.timestamp
            ?? (data["timestamp"] as? NSNumber)?.doubleValue
            ?? (isReplay ? nil : Date().timeIntervalSince1970 * 1000.0)
        if !isReplay && wire.event != "conversation_reset" {
            if let seq = wire.seq {
                // Told already (it is in the log that was read, or came twice): shown once, not added to the answer again.
                guard seq > structuredEvents.last?.throughSeq ?? 0 else { return }
                structuredEvents.append(wire)
                if oldestLoadedSeq == 0 { oldestLoadedSeq = seq }
            } else {
                structuredEvents.append(wire)
            }
        }
        // Told again by the host after it read its log anew. What runs, waits or failed now is said elsewhere, not by old events.
        let isHistory = isReplay || data["replay"] as? Bool == true
        var itemsChanged = false
        switch wire.event {
        case "conversation_reset":
            guard !isReplay else { break }
            items.removeAll()
            itemsRevision &+= 1
            structuredEvents.removeAll()
            toolItemIndexByCallID.removeAll()
            taskSteps.removeAll()
            logEpoch = (data["epoch"] as? NSNumber)?.intValue ?? wire.epoch ?? logEpoch
            if let queue = data["queue"] as? [Any] {
                // The host read its log anew, for any device, also during a turn. What waits goes on waiting.
                if queue.isEmpty, data["isTurnRunning"] as? Bool != true { pending.removeAll(where: \.isAccepted) }
            } else {
                // A new conversation.
                localItems.removeAll()
                pending.removeAll()
            }
            structuredHasMore = data["hasMore"] as? Bool == true
            oldestLoadedSeq = (data["fromSeq"] as? NSNumber)?.intValue ?? 0
            truncated = structuredHasMore
            isTurnAssumed = false
            isTurnRunning = data["isTurnRunning"] as? Bool == true
            let elapsedMs = (data["elapsedMs"] as? NSNumber)?.doubleValue ?? 0
            turnStartedAt = isTurnRunning ? Date().addingTimeInterval(-max(0, elapsedMs) / 1000) : nil
            activePermission = nil
            lastError = nil
            itemsChanged = true

        case "init":
            let initEngine = RemoteAI.normalizedEngine(from: data["engine"] as? String)
            if !isReplay,
               let override = RemoteAI.normalizedEngine(from: activeEngineOverride),
               let initEng = initEngine,
               initEng != override {
                return
            }
            if let opts = data["modelOptions"], !isHistory || modelOptions.isEmpty {
                let parsed = RemoteAI.parseModelOptions(opts)
                if !parsed.isEmpty { modelOptions = parsed }
            }
            if !(isHistory || hasExplicitModelSelection) || activeModel.isEmpty, let m = data["model"] as? String, !m.isEmpty {
                activeModel = m
            }
            if !(isHistory || hasExplicitModelSelection) || activeEffort.isEmpty, let e = data["effort"] as? String, !e.isEmpty {
                activeEffort = e
            }
            if !isHistory || permissionMode == nil, let pm = data["permissionMode"] as? String, !pm.isEmpty {
                permissionMode = pm
            }
            if !isHistory, activeEngineOverride == nil || !hasExplicitModelSelection, let eng = data["engine"] as? String, !eng.isEmpty {
                transcriptAgent = eng
                activeEngineOverride = eng
            }
            if !isHistory, let used = data["agentsUsed"] as? [String], !used.isEmpty {
                agentsUsed = used
            }

        case "provider_switched":
            guard !isHistory else { break }
            if let toEng = data["toEngine"] as? String, !toEng.isEmpty {
                transcriptAgent = toEng
                activeEngineOverride = toEng
            }
            if let m = data["model"] as? String, !m.isEmpty {
                activeModel = m
            }

        case "options_changed":
            guard !isHistory else { break }
            if let m = data["model"] as? String, !m.isEmpty {
                activeModel = m
            }
            if let e = data["effort"] as? String, !e.isEmpty {
                activeEffort = e
            }
            if let pm = data["mode"] as? String, !pm.isEmpty {
                permissionMode = pm
            }

        case "user_message":
            let text = (data["text"] as? String) ?? ""
            if !text.isEmpty {
                let itemID = allocateStructuredItemID(for: wire)
                items.append(TerminalSession.TranscriptItem(
                    id: itemID,
                    role: .user,
                    text: text,
                    timestamp: eventTs
                ))
                confirmPending()
                itemsChanged = true
            }
            if !isHistory {
                isTurnAssumed = false
                isTurnRunning = true
                turnStartedAt = Date()
            }

        case "thinking":
            let chunk = (data["text"] as? String) ?? ""
            guard !chunk.isEmpty else { return }
            if let last = items.last, last.role == .thinking {
                items[items.count - 1] = TerminalSession.TranscriptItem(
                    id: last.id,
                    role: .thinking,
                    title: last.title,
                    text: last.text + chunk,
                    timestamp: last.timestamp ?? eventTs
                )
            } else {
                let itemID = allocateStructuredItemID(for: wire)
                items.append(TerminalSession.TranscriptItem(
                    id: itemID,
                    role: .thinking,
                    text: chunk,
                    timestamp: eventTs
                ))
            }
            itemsChanged = true
            if !isHistory { noteActivity() }

        case "delta":
            let chunk = (data["text"] as? String) ?? ""
            guard !chunk.isEmpty else { return }
            if let last = items.last, last.role == .assistant {
                items[items.count - 1] = TerminalSession.TranscriptItem(
                    id: last.id,
                    role: .assistant,
                    title: last.title,
                    text: last.text + chunk,
                    timestamp: last.timestamp ?? eventTs
                )
            } else {
                let itemID = allocateStructuredItemID(for: wire)
                items.append(TerminalSession.TranscriptItem(
                    id: itemID,
                    role: .assistant,
                    text: chunk,
                    timestamp: eventTs
                ))
            }
            itemsChanged = true
            if !isHistory { noteActivity() }

        case "tool_start", "tool_use", "tool_child":
            let callId = (data["id"] as? String) ?? UUID().uuidString
            let name = (data["name"] as? String) ?? "tool"
            let summary = Self.summarizeToolInput(data["input"])
            let rawInputJSON = Self.encodeStructuredToolInput(name: name, raw: data["input"])
            let initialStatus = isHistory ? "done" : "running"
            if let existingIdx = toolItemIndexByCallID[callId], existingIdx < items.count {
                let prev = items[existingIdx]
                noteChange(at: existingIdx)
                items[existingIdx] = TerminalSession.TranscriptItem(
                    id: prev.id,
                    role: .tool,
                    title: name,
                    text: summary.isEmpty ? prev.text : summary,
                    detail: prev.detail,
                    timestamp: prev.timestamp ?? eventTs,
                    status: prev.status ?? initialStatus,
                    rawInput: rawInputJSON ?? prev.rawInput
                )
            } else {
                let itemID = allocateStructuredItemID(for: wire)
                toolItemIndexByCallID[callId] = items.count
                items.append(TerminalSession.TranscriptItem(
                    id: itemID,
                    role: .tool,
                    title: name,
                    text: summary,
                    timestamp: eventTs,
                    status: initialStatus,
                    rawInput: rawInputJSON
                ))
            }
            itemsChanged = true
            if !isHistory { noteActivity() }

        case "tool_result", "tool_result_child":
            let callId = (data["id"] as? String) ?? ""
            let errText = (data["error"] as? String) ?? ""
            let output = !errText.isEmpty ? errText : ((data["output"] as? String) ?? "")
            let statusStr: String = {
                if !errText.isEmpty || (data["status"] as? String) == "error" { return "error" }
                if let s = data["status"] as? String, !s.isEmpty { return s }
                return "done"
            }()
            if !callId.isEmpty, let idx = toolItemIndexByCallID[callId], idx < items.count {
                let prev = items[idx]
                noteChange(at: idx)
                let mergedDetail: String? = output.isEmpty ? prev.detail : output
                items[idx] = TerminalSession.TranscriptItem(
                    id: prev.id,
                    role: .tool,
                    title: prev.title,
                    text: prev.text,
                    detail: mergedDetail,
                    timestamp: prev.timestamp ?? eventTs,
                    status: statusStr,
                    rawInput: prev.rawInput
                )
                itemsChanged = true
            } else if !output.isEmpty {
                let itemID = allocateStructuredItemID(for: wire)
                let name = (data["name"] as? String) ?? "tool"
                items.append(TerminalSession.TranscriptItem(
                    id: itemID,
                    role: .tool,
                    title: name,
                    text: name,
                    detail: output,
                    timestamp: eventTs,
                    status: statusStr
                ))
                itemsChanged = true
            }

        case "diff":
            let patch = (data["patch"] as? String) ?? ""
            let content = (data["content"] as? String) ?? ""
            let diffBody = (!patch.isEmpty ? patch : content).trimmingCharacters(in: .whitespacesAndNewlines)
            if !diffBody.isEmpty {
                let file = (data["file"] as? String) ?? ""
                if let last = items.last, last.role == .tool {
                    let combined = (last.detail?.isEmpty == false) ? "\(last.detail!)\n\n\(diffBody)" : diffBody
                    items[items.count - 1] = TerminalSession.TranscriptItem(
                        id: last.id,
                        role: .tool,
                        title: last.title,
                        text: last.text,
                        detail: String(combined.prefix(4000)),
                        timestamp: last.timestamp ?? eventTs,
                        status: last.status ?? "done",
                        rawInput: last.rawInput
                    )
                } else {
                    let itemID = allocateStructuredItemID(for: wire)
                    items.append(TerminalSession.TranscriptItem(
                        id: itemID,
                        role: .tool,
                        title: AppText.string("Diff"),
                        text: file.isEmpty ? AppText.string("File change") : file,
                        detail: String(diffBody.prefix(4000)),
                        timestamp: eventTs,
                        status: "done"
                    ))
                }
                itemsChanged = true
            }

        case "permission_request":
            if !isHistory { activePermission = RemoteAI.parsePermission(data) }

        case "permission_resolved":
            if !isHistory { activePermission = nil }

        case "ansi":
            let chunk = (data["chunk"] as? String) ?? ""
            let cleaned = Self.stripAnsi(chunk).trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                if let last = items.last, last.role == .terminal, last.title == AppText.string("Output") {
                    items[items.count - 1] = TerminalSession.TranscriptItem(
                        id: last.id,
                        role: .terminal,
                        title: AppText.string("Output"),
                        text: last.text + "\n" + cleaned,
                        timestamp: last.timestamp ?? eventTs
                    )
                } else {
                    let itemID = allocateStructuredItemID(for: wire)
                    items.append(TerminalSession.TranscriptItem(
                        id: itemID,
                        role: .terminal,
                        title: AppText.string("Output"),
                        text: cleaned,
                        timestamp: eventTs
                    ))
                }
                itemsChanged = true
            }

        case "cli_event":
            if let text = Self.extractCliEventText(data), !text.isEmpty {
                let itemID = allocateStructuredItemID(for: wire)
                let title = (data["subtype"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "CLI"
                items.append(TerminalSession.TranscriptItem(
                    id: itemID,
                    role: .terminal,
                    title: title,
                    text: text,
                    timestamp: eventTs
                ))
                itemsChanged = true
            }

        case "error", "prompt_refused":
            let msg = (data["message"] as? String) ?? (data["reason"] as? String) ?? AppText.string("An error occurred.")
            if !msg.isEmpty {
                items.append(TerminalSession.TranscriptItem(
                    id: allocateStructuredItemID(for: wire), role: .terminal, title: AppText.string("Error"), text: msg, timestamp: eventTs
                ))
                itemsChanged = true
            }
            guard !isHistory else { break }
            if !msg.isEmpty { lastError = msg }
            if wire.event == "prompt_refused", let text = data["text"] as? String {
                let refused = Self.normalize(text)
                pending.removeAll { Self.normalize($0.sent) == refused }
            }
            isTurnAssumed = false
            isTurnRunning = false
            turnStartedAt = nil
            settleRunningToolItems()
            itemsChanged = true

        case "stopped", "turn_complete":
            if let turnMs = (data["turnMs"] as? NSNumber)?.doubleValue, turnMs > 0 {
                lastTurnDurationSeconds = turnMs / 1000
            } else if !isHistory, let turnStartedAt {
                lastTurnDurationSeconds = Date().timeIntervalSince(turnStartedAt)
            }
            guard !isHistory else { break }
            if isTurnRunning || !taskSteps.isEmpty { itemsChanged = true }
            isTurnAssumed = false
            isTurnRunning = false
            turnStartedAt = nil
            activePermission = nil
            pending.removeAll()
            if data["isError"] as? Bool == true, let result = data["result"] as? String, !result.isEmpty { lastError = result }
            settleRunningToolItems()
            compactFinishedTurn()

        default:
            break
        }
        if !isReplay && itemsChanged {
            rebuildTimelineEntries()
        }
        if itemsChanged {
            totalCount = items.count
            lastUpdated = Date()
        }
    }

    /// The pieces of the turn that just ended are put together (`EventCompaction`); turns before were, when they ended.
    private func compactFinishedTurn() {
        let end = structuredEvents.count
        var start = end - 1
        while start > 0, !["stopped", "turn_complete"].contains(structuredEvents[start - 1].event) { start -= 1 }
        guard start >= 0, end - start > 1 else { return }
        structuredEvents.replaceSubrange(start..<end, with: EventCompaction.compact(Array(structuredEvents[start..<end])))
    }

    /// An item is changed in place: the settled part of the timeline is looked at again when it is before the last question.
    private func noteChange(at index: Int) {
        if let question = items.lastIndex(where: { $0.role == .user }), index < question { itemsRevision &+= 1 }
    }

    private func noteActivity() {
        isTurnAssumed = false
        isTurnRunning = true
        if turnStartedAt == nil { turnStartedAt = Date() }
    }

    private nonisolated static let structuredProgressTools: Set<String> = [
        "todowrite", "todo_write", "todo_list", "todo",
        "taskcreate", "task_create", "taskupdate", "task_update",
        "update_plan", "update_steps", "exitplanmode", "write_plan"
    ]

    private nonisolated static func encodeStructuredToolInput(name: String, raw: Any?) -> String? {
        guard structuredProgressTools.contains(name.lowercased()),
              let dict = raw as? [String: Any],
              let json = try? JSONSerialization.data(withJSONObject: dict),
              json.count <= 16_384,
              let str = String(data: json, encoding: .utf8) else {
            return nil
        }
        return str
    }

    private nonisolated static func summarizeToolInput(_ raw: Any?) -> String {
        guard let dict = raw as? [String: Any] else { return "" }
        for key in ["command", "CommandLine", "file_path", "AbsolutePath", "TargetFile", "path", "Path", "query", "Query", "pattern"] {
            if let s = dict[key] as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
            }
        }
        if let json = try? JSONSerialization.data(withJSONObject: dict),
           let s = String(data: json, encoding: .utf8) {
            return String(s.prefix(180))
        }
        return ""
    }

    private nonisolated static func extractCliEventText(_ data: [String: Any]) -> String? {
        if let rec = data["record"] as? [String: Any] {
            if let msg = rec["message"] as? String, !msg.isEmpty { return msg }
            if let out = rec["stdout"] as? String, !out.isEmpty { return stripAnsi(out) }
            if let content = rec["content"] as? String, !content.isEmpty {
                // Claude Code wraps local command outputs like /cost or /context in <local-command-stdout>
                if content.contains("<local-command-stdout>") {
                    let stripped = content
                        .replacingOccurrences(of: "<local-command-stdout>", with: "")
                        .replacingOccurrences(of: "</local-command-stdout>", with: "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return stripped.isEmpty ? nil : stripAnsi(stripped)
                }
            }
        }
        return nil
    }

    private nonisolated static func stripAnsi(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"\u{001B}\[[0-9;]*[A-Za-z]"#, with: "", options: .regularExpression)
    }

    func settleRunningToolItems() {
        for idx in items.indices where items[idx].role == .tool && items[idx].status == "running" {
            let prev = items[idx]
            noteChange(at: idx)
            items[idx] = TerminalSession.TranscriptItem(
                id: prev.id,
                role: .tool,
                title: prev.title,
                text: prev.text,
                detail: prev.detail,
                timestamp: prev.timestamp,
                status: "done",
                rawInput: prev.rawInput
            )
        }
    }
}
