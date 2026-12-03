import SwiftUI
import UIKit
import VibeProtocol
import VibeTransport

/// Guided computer onboarding & pairing sheet modeled around a calm, zero-friction two-screen flow:
/// - **Pairing (`.code`, default)**: centered TAO brand lockup, primary 1-tap `Scan QR code` capsule,
///   inline 10-character pairing code / link / `9VSYNC` Cloud Sync key input with inline `Pair` pill,
///   plus clean secondary paths for **Install TAO on your computer** (`.installGuide`) and **Address and key** (`.manual`).
/// - **Install Computer Guide (`.installGuide`)**: copyable download link (`https://9vibe.cc/download`),
///   concise 1-2-3 setup steps, native iOS `ShareLink` to forward the link straight to the user's computer
///   (AirDrop / WeChat / Email), and a 1-tap transition back into pairing.
/// - **Address and key (`.manual`)**: LAN / self-hosted relay direct configuration with validation strictly above fields.
struct AddHostView: View {
    enum Mode: Hashable {
        case code
        case installGuide
        case manual
    }

    static let downloadURLString = "https://9vibe.cc/download"
    static let downloadURL = URL(string: downloadURLString)!

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    private let initialMode: Mode
    private let onPairFromGuide: (() -> Void)?

    @State private var mode: Mode
    @State private var draft = HostDraft()
    @State private var code = ""
    @State private var codeName = ""
    @State private var showOptionalName = false
    @State private var isPairing = false
    @State private var showScanner = false
    @State private var problem: LocalizedStringKey?

    init(initialMode: Mode = .code, onPairFromGuide: (() -> Void)? = nil) {
        self.initialMode = initialMode
        self.onPairFromGuide = onPairFromGuide
        _mode = State(initialValue: initialMode)
    }

    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    var body: some View {
        ZStack {
            theme.swiftUIBackground.ignoresSafeArea()

            if mode != .manual {
                OnboardingDotMatrixBackdrop(isLight: theme.isLight)
                    .ignoresSafeArea(edges: .vertical)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            VStack(spacing: 0) {
                topBar

                switch mode {
                case .code:
                    pairingContent
                        .transition(.opacity.combined(with: .move(edge: .leading)))
                case .installGuide:
                    installGuideContent
                        .transition(.opacity.combined(with: .move(edge: .trailing)))
                case .manual:
                    manualContent
                        .transition(.opacity.combined(with: .move(edge: .trailing)))
                }
            }
            .animation(.spring(response: 0.30, dampingFraction: 0.88), value: mode)
        }
        .presentationDragIndicator(.visible)
        .sheet(isPresented: $showScanner) {
            QRScannerView(prompt: "Point the camera at a pairing QR code or a Cloud Sync QR code.") { scanned in
                code = scanned
                pair(scanned)
            }
        }
        .onChange(of: mode) { _, _ in problem = nil }
    }

    // MARK: - Top Navigation Bar

    private var topBar: some View {
        let borderColor = theme.swiftUIBorder.opacity(theme.isLight ? 0.55 : 0.72)

        return HStack {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                if mode == .installGuide && initialMode != .installGuide {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                        mode = .code
                    }
                } else if mode == .manual {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                        mode = .code
                    }
                } else {
                    dismiss()
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 14, weight: .semibold))
                    Text("Back")
                        .font(.system(size: 15, weight: .medium))
                }
                .foregroundStyle(theme.swiftUIForeground.opacity(0.84))
                .padding(.vertical, 6)
                .padding(.trailing, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(mode == .code || (mode == .installGuide && initialMode == .installGuide) ? "Cancel" : "Back")

            Spacer()

            if mode == .manual {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(theme.swiftUIMuted)
                        .frame(width: 32, height: 32)
                        .background(theme.swiftUISurfaceElevated, in: Circle())
                        .overlay(Circle().strokeBorder(borderColor, lineWidth: 0.6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cancel")
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 6)
    }

    // MARK: - Problem Banner (Always Strictly Above Fields)

    @ViewBuilder
    private var problemBanner: some View {
        if let problem {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.red)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                Text(problem)
                    .font(.footnote)
                    .foregroundStyle(theme.swiftUIForeground)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("form-problem")
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(Color.red.opacity(theme.isLight ? 0.08 : 0.14), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.red.opacity(0.32), lineWidth: 0.8))
        }
    }

    // MARK: - Screen 1: Pair Computer (Default)

    private var pairingContent: some View {
        let cardFill = theme.swiftUISurfaceElevated
        let borderColor = theme.swiftUIBorder.opacity(theme.isLight ? 0.55 : 0.72)
        let separatorColor = theme.swiftUIBorder.opacity(theme.isLight ? 0.5 : 0.45)
        let codeEmpty = code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return GeometryReader { geo in
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    if problem != nil {
                        problemBanner
                            .padding(.bottom, 16)
                    }

                    Spacer(minLength: problem == nil ? max(24, geo.size.height * 0.08) : 8)

                    // Centered TAO vertical brand lockup + concise pairing instruction
                    VStack(spacing: 12) {
                        Image(theme.isLight ? "TaoVerticalLightBg" : "TaoVerticalDarkBg")
                            .renderingMode(.original)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 80, height: 80)
                            .accessibilityLabel("TAO")

                        Text("Open TAO on your computer and click the menu bar icon to show a QR code or 10-character pairing code.")
                            .font(.subheadline)
                            .foregroundStyle(theme.swiftUIMuted)
                            .multilineTextAlignment(.center)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 300)
                    }
                    .padding(.bottom, 26)

                    // Centered dual-zone elevated pairing card
                    VStack(spacing: 0) {
                        // Primary 1-tap Scan QR capsule
                        VStack(spacing: 0) {
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                showScanner = true
                            } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: "qrcode.viewfinder")
                                        .font(.system(size: 16, weight: .semibold))
                                    Text("Scan QR code")
                                        .font(.system(size: 16, weight: .semibold))
                                }
                                .foregroundStyle(theme.swiftUIBackground)
                                .frame(maxWidth: .infinity)
                                .frame(height: 52)
                                .background(theme.swiftUIForeground, in: Capsule())
                                .shadow(color: theme.isLight ? Color.black.opacity(0.08) : .clear, radius: 10, y: 4)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("scan-qr")
                        }
                        .padding(18)

                        Rectangle()
                            .fill(separatorColor)
                            .frame(height: 0.6)

                        // Inline pairing code / link / Cloud Sync key input
                        VStack(alignment: .leading, spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Or enter pairing code")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(theme.swiftUIForeground)
                                Text("10-character code, pairing link, or Cloud Sync key")
                                    .font(.caption)
                                    .foregroundStyle(theme.swiftUIMuted)
                            }

                            HStack(spacing: 8) {
                                HStack(spacing: 6) {
                                    TextField("XXXX-XXXXXX", text: $code)
                                        .textInputAutocapitalization(.characters)
                                        .autocorrectionDisabled()
                                        .keyboardType(.asciiCapable)
                                        .font(.system(size: 15, weight: .medium, design: .monospaced))
                                        .tracking(0.8)
                                        .foregroundStyle(theme.swiftUIForeground)
                                        .accessibilityIdentifier("pair-code")
                                        .onSubmit { if !codeEmpty { pair(code) } }

                                    Button {
                                        if let pasted = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                                           !pasted.isEmpty {
                                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                            code = pasted
                                        }
                                    } label: {
                                        Image(systemName: "doc.on.clipboard")
                                            .font(.system(size: 13.5, weight: .medium))
                                            .foregroundStyle(theme.swiftUIMuted)
                                            .frame(width: 28, height: 28)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Paste")
                                }
                                .padding(.leading, 14)
                                .padding(.trailing, 8)
                                .frame(height: 46)
                                .background(theme.swiftUIBackground, in: Capsule())
                                .overlay(Capsule().strokeBorder(borderColor, lineWidth: 0.8))

                                Button { pair(code) } label: {
                                    HStack(spacing: 6) {
                                        if isPairing {
                                            TaoGeometricLoader(
                                                size: .small,
                                                color: codeEmpty ? theme.swiftUIForeground : theme.swiftUIBackground
                                            )
                                            .accessibilityIdentifier("pairing-progress")
                                        } else {
                                            Image(systemName: "keyboard")
                                                .font(.system(size: 13, weight: .medium))
                                            Text("Pair")
                                                .font(.subheadline.weight(.semibold))
                                        }
                                    }
                                    .foregroundStyle(
                                        (codeEmpty || isPairing)
                                        ? theme.swiftUIForeground.opacity(0.65)
                                        : theme.swiftUIBackground
                                    )
                                    .padding(.horizontal, 16)
                                    .frame(height: 46)
                                    .background(
                                        (codeEmpty || isPairing)
                                        ? theme.swiftUISurface
                                        : theme.swiftUIForeground,
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule().strokeBorder(
                                            (codeEmpty || isPairing) ? borderColor : Color.clear,
                                            lineWidth: 0.8
                                        )
                                    )
                                }
                                .buttonStyle(.plain)
                                .disabled(codeEmpty || isPairing)
                                .accessibilityIdentifier("pair-confirm")
                            }

                            if showOptionalName {
                                TextField("Name (optional)", text: $codeName)
                                    .font(.subheadline)
                                    .foregroundStyle(theme.swiftUIForeground)
                                    .padding(.horizontal, 14)
                                    .frame(height: 42)
                                    .background(theme.swiftUIBackground, in: Capsule())
                                    .overlay(Capsule().strokeBorder(borderColor, lineWidth: 0.8))
                                    .accessibilityIdentifier("pair-name")
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                            } else {
                                Button {
                                    withAnimation(.easeOut(duration: 0.18)) {
                                        showOptionalName = true
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "plus")
                                            .font(.system(size: 10.5, weight: .semibold))
                                        Text("Name (optional)")
                                            .font(.caption.weight(.medium))
                                    }
                                    .foregroundStyle(theme.swiftUIMuted)
                                    .padding(.top, 2)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(18)
                    }
                    .background(cardFill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(borderColor, lineWidth: 0.7))
                    .shadow(color: theme.isLight ? Color.black.opacity(0.05) : Color.black.opacity(0.28), radius: 22, y: 10)

                    // Secondary onboarding links below card
                    VStack(spacing: 14) {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                                mode = .installGuide
                            }
                        } label: {
                            Text("Haven't installed the computer app yet?")
                                .font(.subheadline.weight(.medium))
                                .underline()
                                .foregroundStyle(theme.swiftUIForeground.opacity(0.78))
                                .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("open-install-guide")

                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                                mode = .manual
                            }
                        } label: {
                            Text("Address and key")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(theme.swiftUIMuted)
                                .padding(.vertical, 2)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 22)

                    Spacer(minLength: 28)
                }
                .padding(.horizontal, 22)
                .frame(minHeight: geo.size.height)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    // MARK: - Screen 2: Install TAO on Computer Guide

    private var installGuideContent: some View {
        GeometryReader { geo in
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    Spacer(minLength: max(20, geo.size.height * 0.08))

                    InstallTAOGuideCard {
                        if let onPairFromGuide, !app.canUseConnectedFeatures {
                            onPairFromGuide()
                        } else {
                            withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                                mode = .code
                            }
                        }
                    }

                    Spacer(minLength: 28)
                }
                .padding(.horizontal, 22)
                .frame(minHeight: geo.size.height)
            }
        }
    }

    // MARK: - Screen 3: Manual Address & Key (LAN / Self-Hosted Relay)

    private var manualContent: some View {
        let borderColor = theme.swiftUIBorder.opacity(theme.isLight ? 0.55 : 0.72)
        let empty = draft.address.isEmpty || draft.key.isEmpty

        return VStack(spacing: 0) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    problemBanner

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Address and key")
                            .font(.system(size: 20, weight: .semibold))
                            .tracking(-0.3)
                            .foregroundStyle(theme.swiftUIForeground)
                        Text("Connect directly over LAN or a custom relay server.")
                            .font(.footnote)
                            .foregroundStyle(theme.swiftUIMuted)
                    }
                    .padding(.top, 2)

                    VStack(alignment: .leading, spacing: 14) {
                        labeledField(label: "Name", placeholder: "Name", text: $draft.name, id: "host-name")
                        labeledField(
                            label: "Address",
                            placeholder: "192.168.1.5:2308",
                            text: $draft.address,
                            id: "host-address",
                            keyboard: .URL,
                            autocap: .never,
                            disableAutocorrect: true,
                            monospaced: true
                        )
                        Text("The address of your computer, or of the relay in front of it.")
                            .font(.caption)
                            .foregroundStyle(theme.swiftUIMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(16)
                    .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(borderColor, lineWidth: 0.6))
                    .shadow(color: theme.isLight ? Color.black.opacity(0.035) : .clear, radius: 14, y: 4)

                    VStack(alignment: .leading, spacing: 14) {
                        // Deliberately NOT a SecureField (see docs/ios-app.md): prevents iOS from offering "Save Password?"
                        // to iCloud Keychain for a device-bound secret.
                        labeledField(
                            label: "Key",
                            placeholder: "sk-…",
                            text: $draft.key,
                            id: "host-key",
                            keyboard: .asciiCapable,
                            autocap: .never,
                            disableAutocorrect: true,
                            monospaced: true
                        )
                        labeledField(
                            label: "Host key (recommended)",
                            placeholder: "Host key (recommended)",
                            text: $draft.hostKey,
                            id: "host-pinned-key",
                            keyboard: .asciiCapable,
                            autocap: .never,
                            disableAutocorrect: true,
                            monospaced: true
                        )
                        Text("Enter the full key shown by TAO on your computer. With the host key the key is encrypted so only your computer can read it; without it, it is sent as it is. Use that only on a network you trust.")
                            .font(.caption)
                            .foregroundStyle(theme.swiftUIMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(16)
                    .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(borderColor, lineWidth: 0.6))
                    .shadow(color: theme.isLight ? Color.black.opacity(0.035) : .clear, radius: 14, y: 4)
                }
                .padding(.horizontal, 20)
                .padding(.top, 6)
                .padding(.bottom, 20)
            }
            .scrollDismissesKeyboard(.interactively)

            VStack(spacing: 0) {
                theme.swiftUIBorder.opacity(0.45).frame(height: 0.5)
                Button(action: add) {
                    Text("Add")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(theme.swiftUIBackground)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(
                            empty ? theme.swiftUIForeground.opacity(0.30) : theme.swiftUIForeground,
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .disabled(empty)
                .accessibilityIdentifier("add-confirm")
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .background(theme.swiftUIBackground)
            }
        }
    }

    private func labeledField(
        label: LocalizedStringKey,
        placeholder: LocalizedStringKey,
        text: Binding<String>,
        id: String,
        keyboard: UIKeyboardType = .default,
        autocap: TextInputAutocapitalization = .sentences,
        disableAutocorrect: Bool = false,
        monospaced: Bool = false
    ) -> some View {
        let borderColor = theme.swiftUIBorder.opacity(theme.isLight ? 0.55 : 0.72)
        return VStack(alignment: .leading, spacing: 7) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(theme.swiftUIMuted)
            TextField(placeholder, text: text)
                .font(monospaced ? .system(size: 14, design: .monospaced) : .body)
                .foregroundStyle(theme.swiftUIForeground)
                .keyboardType(keyboard)
                .textInputAutocapitalization(autocap)
                .autocorrectionDisabled(disableAutocorrect)
                .padding(.horizontal, 14)
                .frame(height: 46)
                .background(theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(borderColor, lineWidth: 0.8))
                .accessibilityIdentifier(id)
        }
    }

    // MARK: - Actions & Error Mapping

    private func pair(_ text: String) {
        guard !isPairing else { return }
        problem = nil
        // Smart auto-routing: if the user scanned or pasted a 9VSYNC Cloud Sync key (from another iPhone/iPad)
        // here in "Add computer", seamlessly join the Cloud Sync Vault, import computers/workspaces, and land cleanly!
        if SyncVaultKey.parse(text) != nil {
            isPairing = true
            let hadNoProfiles = app.profiles.isEmpty
            Task {
                defer { isPairing = false }
                do {
                    _ = try app.joinCloudSync(keyText: text)
                    await app.syncCloudNow()
                    if hadNoProfiles && !app.profiles.isEmpty {
                        if let first = app.profiles.first {
                            app.activate(first, connect: true)
                        }
                        app.activeTab = .sessions
                    } else {
                        app.openCloudSyncSettings()
                    }
                    dismiss()
                } catch {
                    problem = "Could not save the sync key to this device's Keychain."
                }
            }
            return
        }
        if Self.looksLikeSyncKeyAttempt(text) {
            problem = "Invalid sync key. Check for typos or scan the QR code again."
            return
        }
        isPairing = true
        Task {
            defer { isPairing = false }
            do {
                let profile = try await app.pair(code: text, name: codeName)
                dismiss()
                app.open(profile, connect: true)
            } catch let e as PairingError {
                problem = Self.message(for: e)
            } catch {
                problem = "Could not save the key on this device."
            }
        }
    }

    private static func looksLikeSyncKeyAttempt(_ raw: String) -> Bool {
        let upper = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return upper.hasPrefix("9VSYNC") || upper.contains("VIBE9://SYNC") || upper.contains("/SYNC#")
    }

    private func add() {
        do {
            try app.add(draft)
            dismiss()
        } catch let p as HostDraft.Problem {
            problem = Self.message(for: p)
        } catch {
            problem = "Could not save the key on this device."
        }
    }

    static func message(for error: PairingError) -> LocalizedStringKey {
        switch error {
        case .notACode: "That is not a pairing code. It has 10 letters and digits, for example ABCDEFXYRP."
        case .missingFingerprint: "This code has no fingerprint, so the computer cannot be verified. Update TAO on your computer and show a new code."
        case .fingerprintMismatch: "The computer's keys do not match the code, so nothing was sent. Check that you typed the whole code, or that you are on a network you trust, then show a new code."
        case .hostKeysMissing: "The server did not give the computer's keys, so it cannot be verified."
        case .wrongComputer: "The server named a different computer than the code did."
        case .backend(.invalidCode): "The code was not found or was already used. Show a new code on your computer."
        case .backend(.expiredCode): "The code has expired. Show a new code on your computer."
        case .backend(.noSession): "The server does not know this computer. Open TAO on it and show a new code."
        case .backend(.hostOffline), .backend(.notReady): "The computer is not online. Open TAO on it and try again."
        case .backend(.tooManyAttempts): "Too many attempts. Wait a minute and try again."
        case .backend(.unreachable): "Could not reach the pairing server. Check your network."
        case .backend(.badReply): "The pairing server gave an answer this app cannot use."
        }
    }

    static func message(for problem: HostDraft.Problem) -> LocalizedStringKey {
        switch problem {
        case .badAddress: "The address is not valid."
        case .badKey: "The key is not valid."
        case .keyHasNoTail: "Enter the full key, not just its first part."
        case .badHostKey: "The host key is not valid."
        }
    }
}

// MARK: - Shared "Install TAO on Your Computer" Guided Card

/// Reusable elevated card guiding first-time users to install TAO on their computer, share/copy the link,
/// and tap "I'm ready, let's TAO!" to open QR pairing. Used both as the Workspace start screen (`HomeHubView`)
/// and inside `AddHostView` (`.installGuide`).
struct InstallTAOGuideCard: View {
    let onReadyToPair: () -> Void
    @State private var copiedDownloadLink = false
    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    var body: some View {
        let cardFill = theme.swiftUISurfaceElevated
        let borderColor = theme.swiftUIBorder.opacity(theme.isLight ? 0.55 : 0.72)
        let separatorColor = theme.swiftUIBorder.opacity(theme.isLight ? 0.5 : 0.45)

        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 15) {
                HStack(spacing: 11) {
                    Image(theme.isLight ? "TaoMarkLightBg" : "TaoMarkDarkBg")
                        .renderingMode(.original)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 28, height: 28)
                        .accessibilityHidden(true)

                    Text("Install TAO on your computer first")
                        .font(.system(size: 19, weight: .semibold))
                        .tracking(-0.3)
                        .foregroundStyle(theme.swiftUIForeground)
                }

                Text("The download link is ready. Once installed on your computer, come back here to scan and pair.")
                    .font(.footnote)
                    .foregroundStyle(theme.swiftUIMuted)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)

                // Copyable download link capsule
                HStack(spacing: 10) {
                    Text(verbatim: AddHostView.downloadURLString)
                        .font(.system(size: 14, weight: .medium, design: .monospaced))
                        .foregroundStyle(theme.swiftUIForeground)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)

                    Spacer(minLength: 4)

                    Button {
                        UIPasteboard.general.string = AddHostView.downloadURLString
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        withAnimation(.easeOut(duration: 0.16)) {
                            copiedDownloadLink = true
                        }
                        Task {
                            try? await Task.sleep(nanoseconds: 2_000_000_000)
                            await MainActor.run {
                                withAnimation(.easeOut(duration: 0.2)) {
                                    copiedDownloadLink = false
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: copiedDownloadLink ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 13.5, weight: .medium))
                            if copiedDownloadLink {
                                Text("Copied")
                                    .font(.caption.weight(.semibold))
                            }
                        }
                        .foregroundStyle(copiedDownloadLink ? Color.green : theme.swiftUIMuted)
                        .padding(.horizontal, 6)
                        .frame(height: 30)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Copy install link")
                    .accessibilityIdentifier("copy-install-link")
                }
                .padding(.leading, 14)
                .padding(.trailing, 10)
                .frame(height: 46)
                .background(theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(borderColor, lineWidth: 0.8))

                // Clean numbered 1-2-3 steps tailored to TAO
                VStack(alignment: .leading, spacing: 10) {
                    stepRow(number: "1", text: "Install and open TAO on the computer you want to control (macOS / Windows)")
                    stepRow(number: "2", text: "Click the TAO menu bar icon to show the QR code or 10-character pairing code")
                    stepRow(number: "3", text: "Come back to this app to scan or enter the code, then tap Allow on your computer")
                }
                .padding(.top, 2)

                // Concise Remote Desktop permission note
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "checkmark.shield")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(theme.swiftUIMuted)
                        .padding(.top, 1.5)
                        .accessibilityHidden(true)
                    Text("For Remote Desktop, follow the computer prompt to allow Screen Recording & Accessibility.")
                        .font(.caption)
                        .foregroundStyle(theme.swiftUIMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 2)
            }
            .padding(20)

            Rectangle()
                .fill(separatorColor)
                .frame(height: 0.6)

            // Bottom action well: native ShareLink + open QR pairing
            VStack(spacing: 10) {
                ShareLink(
                    item: AddHostView.downloadURL,
                    subject: Text("TAO Computer Installer"),
                    message: Text("Install TAO on your computer to pair with your phone: \(AddHostView.downloadURLString)")
                ) {
                    HStack(spacing: 8) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 15, weight: .semibold))
                        Text("Send install link to computer")
                            .font(.system(size: 15.5, weight: .semibold))
                    }
                    .foregroundStyle(theme.swiftUIBackground)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(theme.swiftUIForeground, in: Capsule())
                    .shadow(color: theme.isLight ? Color.black.opacity(0.08) : .clear, radius: 10, y: 4)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("share-install-link")

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onReadyToPair()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.system(size: 15, weight: .medium))
                        Text("I'm ready, let's TAO!")
                            .font(.system(size: 15, weight: .medium))
                    }
                    .foregroundStyle(theme.swiftUIForeground)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(theme.swiftUISurface, in: Capsule())
                    .overlay(Capsule().strokeBorder(borderColor, lineWidth: 0.8))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("install-guide-go-pair")
            }
            .padding(18)
        }
        .background(cardFill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(borderColor, lineWidth: 0.7))
        .shadow(color: theme.isLight ? Color.black.opacity(0.05) : Color.black.opacity(0.28), radius: 22, y: 10)
    }

    private func stepRow(number: String, text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Text(verbatim: number)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(theme.swiftUIForeground.opacity(0.72))
                .frame(width: 14, alignment: .leading)
                .padding(.top, 1)
            Text(text)
                .font(.footnote)
                .foregroundStyle(theme.swiftUIForeground.opacity(0.86))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Subtle TAO Halftone Dot-Matrix Ambient Backdrop

/// Pure static GPU-rasterized halftone dot wave along the lower third of the onboarding canvas,
/// echoing TAO's violet-obsidian pixel identity with zero MainActor animation overhead.
struct OnboardingDotMatrixBackdrop: View {
    let isLight: Bool

    var body: some View {
        Canvas { ctx, size in
            let spacing: CGFloat = 7.5
            let startY = size.height * 0.56
            let spanY = max(1, size.height - startY)
            let cols = Int(ceil(size.width / spacing))
            let rows = Int(ceil(spanY / spacing))
            let baseColor = isLight
                ? Color(red: 139 / 255, green: 70 / 255, blue: 246 / 255)
                : Color(red: 161 / 255, green: 95 / 255, blue: 252 / 255)

            for r in 0...rows {
                let y = startY + CGFloat(r) * spacing
                let v = (y - startY) / spanY // 0 at horizon -> 1 at bottom edge
                for c in 0...cols {
                    let x = CGFloat(c) * spacing
                    let u = x / max(1, size.width)
                    // Gentle organic ridge curve peaking around lower-left & lower-right
                    let wave = 0.52
                        + 0.24 * sin(u * .pi * 2.15 + 0.55)
                        + 0.16 * cos(u * .pi * 4.2 - 0.8)
                    let dist = v - (1.0 - wave) * 0.72
                    guard dist > 0 else { continue }

                    let fadeTop = min(1.0, dist * 2.4)
                    let fadeBottom = max(0.0, 1.0 - max(0.0, (v - 0.82) / 0.22))
                    let intensity = fadeTop * (0.35 + 0.65 * fadeBottom)
                    let alpha = intensity * (isLight ? 0.15 : 0.24)
                    guard alpha > 0.012 else { continue }

                    let radius = 0.85 + intensity * 1.15
                    let rect = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
                    ctx.fill(Path(ellipseIn: rect), with: .color(baseColor.opacity(alpha)))
                }
            }
        }
        .drawingGroup()
    }
}
