import AppKit
import SwiftUI
import WebKit

/// Imperative bridge forwarding mouse drags/clicks from the macOS welcome hero stage into the shared
/// pixel-art WebGL (`LoginHero.html`) scene without letting `WKWebView` intercept native SwiftUI controls.
@MainActor
final class MacLoginHeroController {
    weak var webView: WKWebView?
    var isReady = false
    private var lastMoveTime: CFTimeInterval = 0

    func sendPointer(phase: String, x: CGFloat, y: CGFloat) {
        guard isReady, let webView, x.isFinite, y.isFinite else { return }
        if phase == "move" {
            let now = CACurrentMediaTime()
            if now - lastMoveTime < (1.0 / 60.0) { return }
            lastMoveTime = now
        }
        let js = String(format: "window.vibeHero && window.vibeHero.pointer('%@', %.1f, %.1f)", phase, Double(x), Double(y))
        webView.evaluateJavaScript(js, completionHandler: nil)
    }
}

/// Full-bleed flat interactive pixel-art WebGL (Three.js) background for the macOS welcome / sign-in screen.
/// Loads the exact same bundled `LoginHero.html` as the iOS app (zero audio, zero network requests, seamless loop)
/// and falls back cleanly to static SwiftUI artwork if WebGL is unavailable.
struct MacLoginHeroView: NSViewRepresentable {
    let controller: MacLoginHeroController
    let isLight: Bool
    let isActive: Bool
    let reduceMotion: Bool
    let stageTop: CGFloat
    let stageBottom: CGFloat
    let onReady: @MainActor () -> Void
    let onFailed: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller, onReady: onReady, onFailed: onFailed)
    }

    func makeNSView(context: Context) -> WKWebView {
        let contentController = WKUserContentController()
        let proxy = WeakMacHeroScriptMessageProxy(target: context.coordinator)
        contentController.add(proxy, name: Self.handlerName)

        let initial = HeroState(
            isLight: isLight,
            isActive: isActive,
            reduceMotion: reduceMotion,
            stageTop: stageTop,
            stageBottom: stageBottom
        )
        context.coordinator.injectedState = initial
        context.coordinator.desiredState = initial

        let bootScript = WKUserScript(
            source: "window.__VIBE_HERO_CONFIG__ = \(initial.configJSON);",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        contentController.addUserScript(bootScript)

        let config = WKWebViewConfiguration()
        config.userContentController = contentController

        let webView = NonInteractiveHeroWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        context.coordinator.webView = webView
        controller.webView = webView

        if let url = Bundle.main.url(forResource: "LoginHero", withExtension: "html") {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            let fail = onFailed
            Task { @MainActor in fail() }
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        controller.webView = webView
        let next = HeroState(
            isLight: isLight,
            isActive: isActive,
            reduceMotion: reduceMotion,
            stageTop: stageTop,
            stageBottom: stageBottom
        )
        context.coordinator.apply(next, to: webView)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.evaluateJavaScript("window.vibeHero && window.vibeHero.destroy()", completionHandler: nil)
        webView.configuration.userContentController.removeScriptMessageHandler(forName: handlerName)
        webView.navigationDelegate = nil
        webView.stopLoading()
        coordinator.controller.isReady = false
        coordinator.controller.webView = nil
        coordinator.webView = nil
    }

    private static let handlerName = "vibeHero"

    struct HeroState: Equatable {
        let isLight: Bool
        let lang: String
        let isActive: Bool
        let reduceMotion: Bool
        let stageTop: Int
        let stageBottom: Int
        let hasStage: Bool

        init(
            isLight: Bool,
            isActive: Bool,
            reduceMotion: Bool,
            stageTop: CGFloat,
            stageBottom: CGFloat
        ) {
            self.isLight = isLight
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
            self.lang = preferred.hasPrefix("zh") ? "zh" : "en"
            self.isActive = isActive
            self.reduceMotion = reduceMotion
            let valid = stageTop.isFinite && stageBottom.isFinite && stageBottom - stageTop > 60
            self.hasStage = valid
            self.stageTop = valid ? Int(stageTop.rounded()) : 0
            self.stageBottom = valid ? Int(stageBottom.rounded()) : 0
        }

        var configJSON: String {
            let theme = isLight ? "light" : "dark"
            let bg = isLight ? "[250,250,249]" : "[15,16,21]"
            let stage = hasStage ? "{\"top\":\(stageTop),\"bottom\":\(stageBottom)}" : "null"
            return "{\"theme\":\"\(theme)\",\"lang\":\"\(lang)\",\"bg\":\(bg),\"active\":\(isActive),\"reduceMotion\":\(reduceMotion),\"lowPower\":false,\"platform\":\"mac\",\"stage\":\(stage)}"
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        let controller: MacLoginHeroController
        weak var webView: WKWebView?
        var injectedState: HeroState?
        var desiredState: HeroState?
        private var lastSentState: HeroState?
        private var isHeroReady = false
        private let onReady: @MainActor () -> Void
        private let onFailed: @MainActor () -> Void

        init(
            controller: MacLoginHeroController,
            onReady: @escaping @MainActor () -> Void,
            onFailed: @escaping @MainActor () -> Void
        ) {
            self.controller = controller
            self.onReady = onReady
            self.onFailed = onFailed
        }

        func apply(_ state: HeroState, to webView: WKWebView) {
            desiredState = state
            guard isHeroReady, lastSentState != state else { return }
            lastSentState = state
            webView.evaluateJavaScript("window.vibeHero && window.vibeHero.update(\(state.configJSON))", completionHandler: nil)
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let payload = message.body as? [String: Any],
                  let type = payload["type"] as? String else { return }
            switch type {
            case "ready":
                isHeroReady = true
                controller.isReady = true
                lastSentState = injectedState
                if let desired = desiredState, desired != lastSentState, let webView {
                    apply(desired, to: webView)
                }
                onReady()
            case "failed", "error":
                onFailed()
            default:
                break
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            onFailed()
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            onFailed()
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            onFailed()
        }
    }
}

/// Ensures the background `WKWebView` never intercepts mouse hits meant for SwiftUI titlebar drag or buttons.
private final class NonInteractiveHeroWebView: WKWebView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var acceptsFirstResponder: Bool { false }
}

private final class WeakMacHeroScriptMessageProxy: NSObject, WKScriptMessageHandler {
    private weak var target: WKScriptMessageHandler?
    init(target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}
