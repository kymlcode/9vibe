import SwiftUI
import UIKit

// MARK: - Unified 9Vibe Custom Menu Sheet (matches LayoutPickerSheet & NewTerminalSheet design tokens)

struct VibeMenuItem: Identifiable {
    let id: String
    let title: String
    var subtitle: String? = nil
    let symbol: String
    var tint: Color? = nil
    var isSelected: Bool = false
    var isDestructive: Bool = false
    var isDisabled: Bool = false
    /// Set true when the action opens another sheet, file/photo picker, or alert so UIKit finishes dismissing
    /// this sheet cleanly before presenting the next one.
    var deferAction: Bool = false
    var accessibilityID: String? = nil
    let action: () -> Void

    init(
        id: String = UUID().uuidString,
        title: String,
        subtitle: String? = nil,
        symbol: String,
        tint: Color? = nil,
        isSelected: Bool = false,
        isDestructive: Bool = false,
        isDisabled: Bool = false,
        deferAction: Bool = false,
        accessibilityID: String? = nil,
        action: @escaping () -> Void
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.tint = tint
        self.isSelected = isSelected
        self.isDestructive = isDestructive
        self.isDisabled = isDisabled
        self.deferAction = deferAction
        self.accessibilityID = accessibilityID
        self.action = action
    }
}

struct VibeMenuSection: Identifiable {
    let id: String
    var title: String? = nil
    var infoLines: [String] = []
    var items: [VibeMenuItem]

    init(
        id: String = UUID().uuidString,
        title: String? = nil,
        infoLines: [String] = [],
        items: [VibeMenuItem] = []
    ) {
        self.id = id
        self.title = title
        self.infoLines = infoLines
        self.items = items
    }
}

struct VibeMenuSpec: Identifiable {
    let id = UUID()
    let title: String
    var subtitle: String? = nil
    let symbol: String
    var accessibilityID: String = "vibe-menu-sheet"
    let sections: [VibeMenuSection]
}

/// Custom themed action/picker sheet matching 9Vibe's `LayoutPickerSheet`, `NewTerminalSheet`, and `DirectoryPickerSheet`:
/// - `theme.swiftUISurface` header bar with accent SF Symbol, headline title, optional badge/subtitle, and circular close button
/// - `theme.swiftUIBackground` scrollable body with grouped `theme.swiftUISurfaceElevated` rounded-12 cards & `1pt theme.swiftUIBorder`
/// - Preserves every `accessibilityIdentifier` on rows so existing UI tests remain green.
struct VibeMenuSheet: View {
    let spec: VibeMenuSpec
    @Environment(\.dismiss) private var dismiss

    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    private var preferredDetents: Set<PresentationDetent> {
        let totalRows = spec.sections.reduce(0) { acc, sec in
            acc + sec.items.count + (sec.infoLines.isEmpty ? 0 : 1)
        }
        let headerAndPadding: CGFloat = 112
        let sectionHeaders: CGFloat = CGFloat(spec.sections.filter { $0.title != nil }.count) * 26
        let estimated = headerAndPadding + sectionHeaders + CGFloat(totalRows) * 52 + CGFloat(max(0, spec.sections.count - 1)) * 14
        if estimated <= 360 {
            return [.height(max(220, estimated)), .medium]
        } else if estimated <= 540 {
            return [.fraction(0.62), .large]
        } else {
            return [.medium, .large]
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Sheet header matching LayoutPickerSheet
            HStack(spacing: 9) {
                Image(systemName: spec.symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.swiftUIAccent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: spec.title)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(theme.swiftUIForeground)
                        .lineLimit(1)
                    if let subtitle = spec.subtitle, !subtitle.isEmpty {
                        Text(verbatim: subtitle)
                            .font(.caption2)
                            .foregroundStyle(theme.swiftUIMuted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 8)
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.swiftUIMuted)
                        .frame(width: 30, height: 30)
                        .background(theme.swiftUISurfaceElevated, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                .accessibilityIdentifier("vibe-menu-close")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .background(theme.swiftUISurface)
            .overlay(alignment: .bottom) { theme.swiftUIBorder.frame(height: 0.5) }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(spec.sections) { section in
                        VStack(alignment: .leading, spacing: 6) {
                            if let title = section.title, !title.isEmpty {
                                Text(verbatim: title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(theme.swiftUIMuted)
                                    .padding(.horizontal, 4)
                            }

                            if !section.infoLines.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(Array(section.infoLines.enumerated()), id: \.offset) { _, line in
                                        Text(verbatim: line)
                                            .font(.caption)
                                            .foregroundStyle(theme.swiftUIMuted)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
                            }

                            if !section.items.isEmpty {
                                VStack(spacing: 0) {
                                    ForEach(Array(section.items.enumerated()), id: \.element.id) { idx, item in
                                        menuRow(item)
                                        if idx < section.items.count - 1 {
                                            theme.swiftUIBorder.opacity(0.75)
                                                .frame(height: 0.5)
                                                .padding(.leading, 50)
                                        }
                                    }
                                }
                                .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
                            }
                        }
                    }
                }
                .padding(16)
            }
        }
        .background(theme.swiftUIBackground.ignoresSafeArea())
        .presentationDetents(preferredDetents)
        .presentationDragIndicator(.visible)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(spec.accessibilityID)
    }

    @ViewBuilder
    private func menuRow(_ item: VibeMenuItem) -> some View {
        let iconTint: Color = if item.isDestructive {
            .red
        } else if let custom = item.tint {
            custom
        } else if item.isSelected {
            theme.swiftUIAccent
        } else {
            theme.swiftUIAccent
        }

        let button = Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            dismiss()
            if item.deferAction {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 220_000_000)
                    item.action()
                }
            } else {
                item.action()
            }
        } label: {
            HStack(spacing: 11) {
                Image(systemName: item.symbol)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(iconTint)
                    .frame(width: 28, height: 28)
                    .background(iconTint.opacity(item.isDestructive ? 0.14 : 0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(verbatim: item.title)
                        .font(.subheadline.weight(item.isSelected ? .semibold : .medium))
                        .foregroundStyle(item.isDestructive ? Color.red : theme.swiftUIForeground)
                        .lineLimit(1)
                    if let subtitle = item.subtitle, !subtitle.isEmpty {
                        Text(verbatim: subtitle)
                            .font(.caption2)
                            .foregroundStyle(theme.swiftUIMuted)
                            .lineLimit(2)
                    }
                }

                Spacer(minLength: 6)

                if item.isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(theme.swiftUIAccent)
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(item.isSelected ? theme.swiftUIAccent.opacity(0.08) : Color.clear)
            .opacity(item.isDisabled ? 0.42 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(item.isDisabled)

        if let aid = item.accessibilityID, !aid.isEmpty {
            button.accessibilityIdentifier(aid)
        } else {
            button
        }
    }
}
