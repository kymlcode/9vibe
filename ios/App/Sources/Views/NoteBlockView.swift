import SwiftUI
import UIKit

/// Workspace note block: editable title + scratchpad text stored with the workspace layout and
/// live-synced across connected devices of this computer (works immediately even offline).
struct NoteBlockView: View {
    let initialTitle: String
    let initialText: String
    var syncFooterText: String = String(localized: "Saved locally with workspace")
    let onChange: (_ title: String, _ text: String) -> Void

    @State private var titleText: String
    @State private var bodyText: String
    @State private var copied = false
    @FocusState private var editorFocused: Bool

    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    init(title: String, text: String, syncFooterText: String = String(localized: "Saved locally with workspace"),
         onChange: @escaping (_ title: String, _ text: String) -> Void) {
        self.initialTitle = title
        self.initialText = text
        self.syncFooterText = syncFooterText
        self.onChange = onChange
        _titleText = State(initialValue: title)
        _bodyText = State(initialValue: text)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Note title & actions bar
            HStack(spacing: 8) {
                TextField("Note title", text: $titleText)
                    .font(.headline)
                    .foregroundStyle(theme.swiftUIForeground)
                    .focused($editorFocused)
                    .accessibilityIdentifier("note-title-input")

                if !bodyText.isEmpty {
                    Button {
                        UIPasteboard.general.string = bodyText
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(copied ? Color.green : theme.swiftUIMuted)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Copy note")
                }

                if editorFocused {
                    Button("Done") {
                        editorFocused = false
                        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
                            for window in scene.windows { window.endEditing(true) }
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.swiftUIAccent)
                    .accessibilityIdentifier("note-done")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(theme.swiftUISurface)
            .overlay(alignment: .bottom) { theme.swiftUIBorder.frame(height: 0.5) }

            // Distraction-free text editor
            ZStack(alignment: .topLeading) {
                if bodyText.isEmpty {
                    Text("Write commands, checklists, URLs, or scratch notes…")
                        .font(.body)
                        .foregroundStyle(theme.swiftUIMuted.opacity(0.7))
                        .padding(.horizontal, 19)
                        .padding(.vertical, 18)
                        .allowsHitTesting(false)
                }

                TextEditor(text: $bodyText)
                    .font(.body)
                    .foregroundStyle(theme.swiftUIForeground)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .focused($editorFocused)
                    .accessibilityIdentifier("note-body-editor")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.swiftUIBackground)

            // Subtle footer metadata
            HStack {
                Text(verbatim: syncFooterText)
                    .font(.caption2)
                    .foregroundStyle(theme.swiftUIMuted)
                    .accessibilityIdentifier("note-sync-footer")
                Spacer()
                Text(verbatim: "\(bodyText.count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(theme.swiftUIMuted)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(theme.swiftUISurface)
            .overlay(alignment: .top) { theme.swiftUIBorder.frame(height: 0.5) }
        }
        // Reflect live edits synced in from other connected devices without triggering an echo loop.
        .onChange(of: initialTitle) { _, incoming in
            if titleText != incoming { titleText = incoming }
        }
        .onChange(of: initialText) { _, incoming in
            if bodyText != incoming { bodyText = incoming }
        }
        .onChange(of: titleText) { _, now in
            if now != initialTitle { onChange(now, bodyText) }
        }
        .onChange(of: bodyText) { _, now in
            if now != initialText { onChange(titleText, now) }
        }
    }
}
