import AppKit
import ApplicationServices
import CoreGraphics

/// The two macOS permissions remote desktop needs. They are asked for in the name of THIS app: the host runs as its child, and
/// macOS attributes a child's screen capture and input to the app that started it, so the grant survives terminal changes.
enum Permissions {
    static var screenRecordingGranted: Bool { CGPreflightScreenCaptureAccess() }
    static var accessibilityGranted: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt the first time; afterwards macOS only lists the app in Settings, so open the pane as well.
    static func requestScreenRecording() {
        if !CGRequestScreenCaptureAccess() { open("Privacy_ScreenCapture") }
    }

    static func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options) { open("Privacy_Accessibility") }
    }

    static func open(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) }
    }
}
