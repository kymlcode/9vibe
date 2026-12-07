import AppKit
import ApplicationServices
import CoreGraphics
import SwiftUI

/// Granting Screen Recording or Accessibility without hunting (T3's permission helper): open the right System Settings pane
/// and pin a small floating panel to it that says what to do, with the app icon to drag into the list. The panel follows the
/// Settings window and closes itself once the permission is on (or after a few minutes).
@MainActor
enum PermissionGuide {
    enum Kind {
        case screenRecording
        case accessibility

        var pane: String { self == .screenRecording ? "Privacy_ScreenCapture" : "Privacy_Accessibility" }
        var granted: Bool { self == .screenRecording ? CGPreflightScreenCaptureAccess() : AXIsProcessTrusted() }
        var title: LocalizedStringKey { self == .screenRecording ? "Turn on Screen Recording for TAO" : "Turn on Accessibility for TAO" }
    }

    private static var panel: NSPanel?
    private static var timer: Timer?
    private static var startedAt = Date()

    static func show(_ kind: Kind) {
        if kind == .screenRecording { _ = CGRequestScreenCaptureAccess() } else {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: false] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        Permissions.open(kind.pane)
        close()
        let hosting = NSHostingView(rootView: GuideView(kind: kind, onClose: close).appLanguage())
        hosting.frame = NSRect(x: 0, y: 0, width: 380, height: 112)
        let p = NSPanel(contentRect: hosting.frame, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        p.contentView = hosting
        p.isFloatingPanel = true
        p.level = .floating
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.hidesOnDeactivate = false
        panel = p
        startedAt = Date()
        position()
        p.orderFrontRegardless()
        timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { _ in
            MainActor.assumeIsolated {
                if kind.granted || Date().timeIntervalSince(startedAt) > 300 {
                    close()
                    HostModel.shared.refreshPermissions()
                } else {
                    position()
                }
            }
        }
    }

    static func close() {
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
        panel = nil
    }

    /// Under the System Settings window when it is on screen, else bottom-centre of the main screen.
    private static func position() {
        guard let panel else { return }
        let size = panel.frame.size
        if let frame = settingsWindowFrame(), let screen = NSScreen.screens.first(where: { $0.frame.intersects(frame) }) ?? NSScreen.main {
            var x = frame.midX - size.width / 2
            var y = frame.minY - size.height - 8
            if y < screen.visibleFrame.minY { y = frame.minY + 12 }
            x = min(max(x, screen.visibleFrame.minX + 8), screen.visibleFrame.maxX - size.width - 8)
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        } else if let screen = NSScreen.main {
            panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.minY + 40))
        }
    }

    /// The Settings window's frame in AppKit coordinates (CGWindowList reports top-left origin).
    private static func settingsWindowFrame() -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for info in list {
            let owner = info[kCGWindowOwnerName as String] as? String
            guard owner == "System Settings" || owner == "系统设置" || owner == "System Preferences",
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let b = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = b["X"], let y = b["Y"], let w = b["Width"], let h = b["Height"], w > 200 else { continue }
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            return CGRect(x: x, y: primaryHeight - y - h, width: w, height: h)
        }
        return nil
    }

    private struct GuideView: View {
        let kind: Kind
        let onClose: () -> Void

        var body: some View {
            HStack(spacing: 12) {
                DraggableAppIcon()
                    .frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 4) {
                    Text(kind.title).font(.callout.weight(.semibold))
                    Text("If TAO is not in the list above, drag this icon into it. Then switch it on.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button(action: onClose) { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .t3Tooltip("Dismiss permission guide")
            }
            .padding(14)
            .frame(width: 380, height: 112)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    /// The app's icon as a drag source carrying the app bundle's file URL (what the privacy list accepts).
    private struct DraggableAppIcon: View {
        var body: some View {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .onDrag { NSItemProvider(contentsOf: Bundle.main.bundleURL) ?? NSItemProvider() }
                .t3Tooltip("Drag into the list")
        }
    }
}
