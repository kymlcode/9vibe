import SwiftUI
import UIKit

/// Workspace note block: editable title + scratchpad text stored with the workspace layout and
/// live-synced across connected devices of this computer (works immediately even offline).
/// Adapts cleanly to compact tiled panes so it never overflows its card frame.
struct NoteBlockView: View {
    let initialTitle: String
    let initialText: String
    var syncFooterText: String = String(appLocalized: "Saved locally with workspace")
    var compact: Bool = false
    let onChange: (_ title: String, _ text: String) -> Void

    @State private var titleText: String
    @State private var bodyText: String
    @State private var copied = false
    @FocusState private var editorFocused: Bool

    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    init(title: String, text: String,
         syncFooterText: String = String(appLocalized: "Saved locally with workspace"),
         compact: Bool = false,
         onChange: @escaping (_ title: String, _ text: String) -> Void) {
        self.initialTitle = title
        self.initialText = text
        self.syncFooterText = syncFooterText
        self.compact = compact
        self.onChange = onChange
        _titleText = State(initialValue: title)
        _bodyText = State(initialValue: text)
    }

    var body: some View {
        GeometryReader { geo in
            let isTight = compact || geo.size.height < 220 || geo.size.width < 240
            let showFooter = geo.size.height >= 112
            VStack(spacing: 0) {
                // Note title & actions bar
                HStack(spacing: isTight ? 6 : 8) {
                    TextField("Note title", text: $titleText)
                        .font(isTight ? .subheadline.weight(.semibold) : .headline)
                        .foregroundStyle(theme.swiftUIForeground)
                        .lineLimit(1)
                        .focused($editorFocused)
                        .accessibilityIdentifier("note-title-input")

                    if !bodyText.isEmpty {
                        Button {
                            UIPasteboard.general.string = bodyText
                            copied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                        } label: {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: isTight ? 12 : 13, weight: .medium))
                                .foregroundStyle(copied ? Color.green : theme.swiftUIMuted)
                                .frame(width: isTight ? 24 : 28, height: isTight ? 24 : 28)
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
                        .font(isTight ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                        .foregroundStyle(theme.swiftUIAccent)
                        .accessibilityIdentifier("note-done")
                    }
                }
                .padding(.horizontal, isTight ? 10 : 14)
                .padding(.vertical, isTight ? 6 : 10)
                .background(theme.swiftUISurface)
                .overlay(alignment: .bottom) { theme.swiftUIBorder.frame(height: 0.5) }

                // Distraction-free text editor: placeholder lives in an overlay so long placeholder copy
                // never inflates intrinsic height above the card's frame in compact tiled panes.
                TextEditor(text: $bodyText)
                    .font(isTight ? .callout : .body)
                    .foregroundStyle(theme.swiftUIForeground)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, isTight ? 8 : 14)
                    .padding(.vertical, isTight ? 4 : 10)
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    .background(theme.swiftUIBackground)
                    .overlay(alignment: .topLeading) {
                        if bodyText.isEmpty {
                            Text("Write commands, checklists, URLs, or scratch notes…")
                                .font(isTight ? .callout : .body)
                                .foregroundStyle(theme.swiftUIMuted.opacity(0.7))
                                .lineLimit(isTight ? 2 : 4)
                                .padding(.horizontal, isTight ? 13 : 19)
                                .padding(.vertical, isTight ? 12 : 18)
                                .allowsHitTesting(false)
                        }
                    }
                    .clipped()
                    .focused($editorFocused)
                    .accessibilityIdentifier("note-body-editor")

                // Subtle footer metadata (hidden only when severely compact so editor stays usable)
                if showFooter {
                    HStack(spacing: 6) {
                        Text(verbatim: syncFooterText)
                            .font(.caption2)
                            .foregroundStyle(theme.swiftUIMuted)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .accessibilityIdentifier("note-sync-footer")
                        Spacer(minLength: 4)
                        Text(verbatim: "\(bodyText.count)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(theme.swiftUIMuted)
                    }
                    .padding(.horizontal, isTight ? 10 : 14)
                    .padding(.vertical, isTight ? 4 : 6)
                    .background(theme.swiftUISurface)
                    .overlay(alignment: .top) { theme.swiftUIBorder.frame(height: 0.5) }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipped()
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
