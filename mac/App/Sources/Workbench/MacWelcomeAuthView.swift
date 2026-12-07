import AppKit
import SwiftUI
import VibeTransport

// MARK: - Editorial Welcome & Sign-In Screen (Consistent with iOS IOSWelcomeAuthView)

/// Full-window welcome and sign-in screen for TAO Mac, matching the iOS login experience:
/// - Identical bundled `LoginHero.html` pixel-art pocket-pull + typewriter/delete WebGL animation
/// - Top bar with centered TAO brand lockup + subtle Skip button (or Back/Dismiss when invoked as an auth gate)
/// - Full-width monochrome capsule provider pills (Google, Apple, GitHub) + inline Email + 6-digit OTP
/// - Reuses `MacAuthCoordinator` (loopback + `ninevibe://` URL scheme + server poll) cleanly.
struct MacWelcomeAuthView: View {
    enum Mode: Equatable {
        /// Default initial landing page shown when signed out.
        case initialLanding
        /// Shown when a user who skipped login clicks a gated feature button.
        case authGate(reason: String?)
    }

    private enum Step: Equatable {
        case landing
        case emailInput
        case otpVerify
    }

    @Bindable var model: WorkbenchModel
    let mode: Mode

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var emailFocused: Bool
    @FocusState private var otpFocused: Bool

    @State private var step: Step = .landing
    @State private var email = ""
    @State private var code = ""
    @State private var resendCountdown = 0
    @State private var busyProvider: AuthProviderKind?
    @State private var awaitingBrowserProvider: AuthProviderKind?
    @State private var errorMessage: String?
    @State private var infoMessage: String?
    @State private var heroController = MacLoginHeroController()
    @State private var heroReady = false
    @State private var heroFailed = false
    @State private var isDraggingHero = false
    @State private var heroStageTop: CGFloat = 56
    @State private var heroStageBottom: CGFloat = 440

    private var coordinator: MacAuthCoordinator { MacAuthCoordinator.shared }
    private var isWorking: Bool { busyProvider != nil }

    var body: some View {
        let palette = MacWelcomePalette.forScheme(colorScheme)

        ZStack {
            palette.background.ignoresSafeArea()

            if !heroFailed {
                MacLoginHeroView(
                    controller: heroController,
                    isLight: palette.isLight,
                    isActive: step == .landing,
                    reduceMotion: reduceMotion,
                    stageTop: heroStageTop,
                    stageBottom: heroStageBottom,
                    onReady: { heroReady = true },
                    onFailed: { heroFailed = true }
                )
                .ignoresSafeArea()
                .opacity(step == .landing && heroReady ? 1 : 0)
                .animation(.easeOut(duration: 0.14), value: heroReady)
                .animation(.easeInOut(duration: 0.22), value: step)
                .allowsHitTesting(false)
            }

            VStack(spacing: 0) {
                topBar(palette: palette)

                switch step {
                case .landing:
                    landingContent(palette: palette)
                        .transition(.opacity.combined(with: .move(edge: .leading)))
                case .emailInput:
                    emailStepContent(palette: palette)
                        .transition(.opacity.combined(with: .move(edge: .trailing)))
                case .otpVerify:
                    otpStepContent(palette: palette)
                        .transition(.opacity.combined(with: .move(edge: .trailing)))
                }
            }
            .animation(.spring(response: 0.32, dampingFraction: 0.88), value: step)
        }
        .coordinateSpace(name: "mac-welcome-hero-space")
        .task {
            await model.auth.loadProviders()
        }
        .task(id: resendCountdown) {
            guard resendCountdown > 0 else { return }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if resendCountdown > 0 { resendCountdown -= 1 }
        }
    }

    // MARK: - Top Bar

    private func topBar(palette: MacWelcomePalette) -> some View {
        ZStack {
            Image("TaoHorizontal")
                .renderingMode(.original)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(height: 28)
                .allowsHitTesting(false)
                .accessibilityLabel("TAO")

            HStack {
                // Leave room for macOS window traffic lights.
                Spacer().frame(width: 76)

                if step != .landing {
                    Button {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                            errorMessage = nil
                            infoMessage = nil
                            if step == .otpVerify {
                                step = .emailInput
                                code = ""
                            } else {
                                emailFocused = false
                                step = .landing
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 12, weight: .semibold))
                            Text("Back")
                                .font(.system(size: 13, weight: .medium))
                        }
                        .foregroundStyle(palette.foreground)
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(palette.subtleSurface, in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.outlineBorder, lineWidth: 0.8))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .t3Cursor(.pointingHand)
                }

                Spacer()

                if step == .landing {
                    if case .authGate = mode {
                        Button {
                            coordinator.cancelActiveOAuth()
                            model.dismissWelcomeGate()
                        } label: {
                            Text("Continue Browsing")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(palette.muted)
                                .padding(.horizontal, 12)
                                .frame(height: 30)
                                .background(palette.subtleSurface, in: Capsule())
                                .overlay(Capsule().strokeBorder(palette.outlineBorder, lineWidth: 0.8))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.cancelAction)
                        .t3Cursor(.pointingHand)
                    } else {
                        Button {
                            coordinator.cancelActiveOAuth()
                            model.skipAuthOnboarding()
                        } label: {
                            Text("Skip")
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(palette.muted)
                                .padding(.horizontal, 14)
                                .frame(height: 30)
                                .background(palette.subtleSurface, in: Capsule())
                                .overlay(Capsule().strokeBorder(palette.outlineBorder, lineWidth: 0.8))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .t3Tooltip("Skip sign in and explore the TAO workspace")
                        .t3Cursor(.pointingHand)
                    }
                }
            }
            .padding(.trailing, 18)
        }
        .frame(height: 52)
        .background(WindowDragArea())
    }

    // MARK: - Step 1: Hero Stage + Provider Capsules

    private func landingContent(palette: MacWelcomePalette) -> some View {
        VStack(spacing: 0) {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .frame(minHeight: 240)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named("mac-welcome-hero-space"))
                        .onChanged { value in
                            let x = value.location.x
                            let y = value.location.y
                            if !isDraggingHero {
                                isDraggingHero = true
                                heroController.sendPointer(phase: "down", x: x, y: y)
                            } else {
                                heroController.sendPointer(phase: "move", x: x, y: y)
                            }
                        }
                        .onEnded { value in
                            isDraggingHero = false
                            heroController.sendPointer(phase: "up", x: value.location.x, y: value.location.y)
                        }
                )
                .overlay {
                    if heroFailed {
                        Image("TaoVertical")
                            .renderingMode(.original)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 112, height: 112)
                    }
                }
                .background(
                    GeometryReader { geo in
                        let rect = geo.frame(in: .named("mac-welcome-hero-space"))
                        Color.clear
                            .onAppear {
                                heroStageTop = rect.minY
                                heroStageBottom = rect.maxY
                            }
                            .onChange(of: rect) { _, next in
                                heroStageTop = next.minY
                                heroStageBottom = next.maxY
                            }
                    }
                )

            VStack(spacing: 10) {
                Text("AI workspace built for remote coding")
                    .font(.system(size: heroFailed ? 22 : 14, weight: heroFailed ? .semibold : .medium))
                    .foregroundStyle(heroFailed ? palette.foreground : palette.muted)
                    .multilineTextAlignment(.center)

                if case .authGate(let reason) = mode, let reason, !reason.isEmpty {
                    HStack(spacing: 7) {
                        Image(systemName: "lock.shield")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.taoViolet)
                        Text(verbatim: reason)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(palette.foreground.opacity(0.88))
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(palette.subtleSurface, in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.outlineBorder, lineWidth: 0.8))
                }
            }
            .padding(.bottom, 16)

            VStack(spacing: 10) {
                if let errorMessage {
                    welcomeBanner(text: errorMessage, isError: true, palette: palette) {
                        self.errorMessage = nil
                    }
                }
                if let waiting = awaitingBrowserProvider {
                    browserWaitingBanner(provider: waiting, palette: palette)
                }

                primaryProviderPill(
                    provider: .google,
                    title: "Continue with Google",
                    palette: palette
                ) {
                    Task { await runOAuth(.google) }
                }

                primaryProviderPill(
                    provider: .apple,
                    title: "Continue with Apple",
                    palette: palette
                ) {
                    Task { await runAppleSignIn() }
                }

                primaryProviderPill(
                    provider: .github,
                    title: "Continue with GitHub",
                    palette: palette
                ) {
                    Task { await runOAuth(.github) }
                }

                Button {
                    errorMessage = nil
                    infoMessage = nil
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                        step = .emailInput
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        emailFocused = true
                    }
                } label: {
                    Text("Personal or work email")
                        .font(.system(size: 14.5, weight: .regular))
                        .foregroundStyle(palette.emailPlaceholder)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(palette.emailCapsuleFill, in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.outlineBorder, lineWidth: 1))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isWorking)
                .opacity(isWorking ? 0.55 : 1)
                .t3Cursor(.pointingHand)

                Text("Sign in to pair your phone with QR code and unlock remote agents & desktop.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.muted)
                    .multilineTextAlignment(.center)
                    .padding(.top, 6)
            }
            .frame(maxWidth: 368)
            .padding(.horizontal, 24)
            .padding(.bottom, 30)
        }
    }

    // MARK: - Step 2: Inline Email Entry

    private func emailStepContent(palette: MacWelcomePalette) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)

            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Sign in with email")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(palette.foreground)
                    Text("We'll send a 6-digit verification code to your inbox.")
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.muted)
                }

                if let errorMessage {
                    welcomeBanner(text: errorMessage, isError: true, palette: palette) {
                        self.errorMessage = nil
                    }
                }

                VStack(spacing: 12) {
                    TextField("", text: $email, prompt: Text("Personal or work email").foregroundStyle(palette.emailPlaceholder))
                        .textFieldStyle(.plain)
                        .focused($emailFocused)
                        .disabled(isWorking)
                        .font(.system(size: 14.5))
                        .foregroundStyle(palette.foreground)
                        .padding(.horizontal, 18)
                        .frame(height: 46)
                        .background(palette.emailCapsuleFill, in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(
                                emailFocused ? palette.taoViolet : palette.outlineBorder,
                                lineWidth: emailFocused ? 1.4 : 1
                            )
                        )
                        .t3IBeamCursor()
                        .onSubmit {
                            if canSendEmail && !isWorking { Task { await sendOTP() } }
                        }

                    Button {
                        Task { await sendOTP() }
                    } label: {
                        HStack(spacing: 8) {
                            if busyProvider == .emailOTP {
                                TaoGeometricLoader(size: .small)
                            }
                            Text("Continue")
                                .font(.system(size: 14.5, weight: .semibold))
                        }
                        .foregroundStyle(canSendEmail ? palette.pillForeground : palette.muted)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(canSendEmail ? palette.pillFill : palette.subtleSurface, in: Capsule())
                        .overlay(Capsule().strokeBorder(canSendEmail ? Color.clear : palette.outlineBorder, lineWidth: 1))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSendEmail || isWorking)
                    .t3Cursor(.pointingHand)
                }
            }
            .frame(maxWidth: 380)
            .padding(28)
            .background(palette.cardFill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(palette.outlineBorder, lineWidth: 0.7))
            .shadow(color: palette.isLight ? Color.black.opacity(0.05) : .clear, radius: 20, y: 8)

            Spacer(minLength: 48)
        }
        .padding(.horizontal, 24)
    }

    // MARK: - Step 3: 6-Digit OTP Verify

    private func otpStepContent(palette: MacWelcomePalette) -> some View {
        let t3Palette = T3AuthPalette.forScheme(colorScheme)

        return VStack(spacing: 0) {
            Spacer(minLength: 24)

            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Check your inbox")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(palette.foreground)
                    Text("Enter the 6-digit verification code sent to \(email.trimmingCharacters(in: .whitespacesAndNewlines)).")
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let errorMessage {
                    welcomeBanner(text: errorMessage, isError: true, palette: palette) {
                        self.errorMessage = nil
                    }
                }
                if let infoMessage {
                    welcomeBanner(text: infoMessage, isError: false, palette: palette) {
                        self.infoMessage = nil
                    }
                }

                MacSegmentedOTPField(
                    code: $code,
                    isFocused: $otpFocused,
                    disabled: isWorking,
                    palette: t3Palette
                ) {
                    if code.count == 6 && !isWorking {
                        Task { await verifyOTP() }
                    }
                }

                Button {
                    Task { await verifyOTP() }
                } label: {
                    HStack(spacing: 8) {
                        if busyProvider == .emailOTP {
                            TaoGeometricLoader(size: .small)
                        }
                        Text("Verify & Continue")
                            .font(.system(size: 14.5, weight: .semibold))
                    }
                    .foregroundStyle(code.count == 6 ? palette.pillForeground : palette.muted)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(code.count == 6 ? palette.pillFill : palette.subtleSurface, in: Capsule())
                    .overlay(Capsule().strokeBorder(code.count == 6 ? Color.clear : palette.outlineBorder, lineWidth: 1))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(code.count < 6 || isWorking)
                .t3Cursor(.pointingHand)

                HStack {
                    Button {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                            step = .emailInput
                            code = ""
                            errorMessage = nil
                        }
                    } label: {
                        Text("Change email")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(palette.muted)
                    }
                    .buttonStyle(.plain)
                    .t3Cursor(.pointingHand)

                    Spacer()

                    Button {
                        Task { await sendOTP() }
                    } label: {
                        Text(resendCountdown > 0 ? "Resend (\(resendCountdown)s)" : "Resend code")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(resendCountdown > 0 ? palette.muted : palette.foreground)
                    }
                    .buttonStyle(.plain)
                    .disabled(resendCountdown > 0 || isWorking)
                    .t3Cursor(.pointingHand)
                }
            }
            .frame(maxWidth: 380)
            .padding(28)
            .background(palette.cardFill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(palette.outlineBorder, lineWidth: 0.7))
            .shadow(color: palette.isLight ? Color.black.opacity(0.05) : .clear, radius: 20, y: 8)

            Spacer(minLength: 48)
        }
        .padding(.horizontal, 24)
    }

    // MARK: - Components

    private func primaryProviderPill(
        provider: AuthProviderKind,
        title: LocalizedStringKey,
        palette: MacWelcomePalette,
        action: @escaping () -> Void
    ) -> some View {
        let isThisBusy = busyProvider == provider
        return Button(action: action) {
            HStack(spacing: 10) {
                if isThisBusy {
                    TaoGeometricLoader(size: .small)
                } else {
                    MacAuthProviderGlyph(
                        provider: provider,
                        size: 17,
                        tintOverride: palette.pillForeground
                    )
                }
                Text(title)
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(palette.pillForeground)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(palette.pillFill, in: Capsule())
            .overlay(Capsule().strokeBorder(palette.pillBorder, lineWidth: palette.isLight ? 1 : 0))
            .shadow(color: palette.isLight ? Color.black.opacity(0.06) : .clear, radius: 6, y: 2)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isWorking)
        .opacity(isWorking && !isThisBusy ? 0.55 : 1)
        .t3Cursor(.pointingHand)
    }

    private func browserWaitingBanner(provider: AuthProviderKind, palette: MacWelcomePalette) -> some View {
        HStack(spacing: 10) {
            TaoGeometricLoader(size: .small)
            Text("Continue in your browser tab…")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(palette.foreground)
            Spacer()
            Button("Cancel") {
                coordinator.cancelActiveOAuth()
                awaitingBrowserProvider = nil
                busyProvider = nil
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(palette.taoViolet)
            .t3Cursor(.pointingHand)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(palette.subtleSurface, in: Capsule())
        .overlay(Capsule().strokeBorder(palette.outlineBorder, lineWidth: 0.8))
    }

    private func welcomeBanner(text: String, isError: Bool, palette: MacWelcomePalette, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(isError ? palette.danger : palette.success)
            Text(verbatim: text)
                .font(.system(size: 12.5))
                .foregroundStyle(palette.foreground)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.muted)
            }
            .buttonStyle(.plain)
            .t3Cursor(.pointingHand)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isError ? palette.danger.opacity(0.10) : palette.success.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder((isError ? palette.danger : palette.success).opacity(0.32), lineWidth: 0.8)
        )
    }

    // MARK: - Auth Actions

    private var canSendEmail: Bool {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.contains("@") && trimmed.contains(".")
    }

    private func sendOTP() async {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        busyProvider = .emailOTP
        errorMessage = nil
        infoMessage = nil
        defer { busyProvider = nil }
        do {
            let res = try await model.auth.startEmailOTP(email: trimmed, linkToCurrentAccount: false)
            resendCountdown = max(15, res.resendAfterSeconds)
            if let devCode = res.devCode {
                code = devCode
            }
            infoMessage = String(appLocalized: "Verification code sent to \(res.email).")
            withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                step = .otpVerify
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                otpFocused = true
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func verifyOTP() async {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanedCode.count == 6 else { return }
        busyProvider = .emailOTP
        errorMessage = nil
        defer { busyProvider = nil }
        do {
            try await model.auth.verifyEmailOTP(email: trimmedEmail, code: cleanedCode, linkToCurrentAccount: false)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runAppleSignIn() async {
        busyProvider = .apple
        errorMessage = nil
        infoMessage = nil
        defer { busyProvider = nil }
        do {
            let nonce = AuthAppleNonce.generate()
            let cred = try await coordinator.performAppleSignIn(nonce: nonce)
            try await model.auth.completeAppleSignIn(
                identityToken: cred.identityToken,
                nonce: nonce.raw,
                displayName: cred.displayName,
                linkToCurrentAccount: false
            )
        } catch AuthError.cancelled {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runOAuth(_ provider: AuthProviderKind) async {
        busyProvider = provider
        awaitingBrowserProvider = provider
        errorMessage = nil
        infoMessage = nil
        defer {
            busyProvider = nil
            awaitingBrowserProvider = nil
        }
        do {
            let (cb, pkce) = try await coordinator.performBrowserOAuth(authManager: model.auth) { redirectURI in
                try await model.auth.prepareOAuthLoginAsync(provider: provider, redirectURI: redirectURI)
            }
            try await model.auth.completeOAuthCallback(url: cb, pkce: pkce, linkToCurrentAccount: false)
        } catch AuthError.cancelled {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Welcome Palette (Matches iOS WelcomeAuthPalette & LoginHero.html RGB Canvas)

struct MacWelcomePalette {
    let isLight: Bool
    let background: Color
    let cardFill: Color
    let foreground: Color
    let muted: Color
    let pillFill: Color
    let pillForeground: Color
    let pillBorder: Color
    let emailCapsuleFill: Color
    let emailPlaceholder: Color
    let outlineBorder: Color
    let subtleSurface: Color
    let taoViolet: Color
    let danger: Color
    let success: Color

    static func forScheme(_ scheme: ColorScheme) -> MacWelcomePalette {
        if scheme == .light {
            return MacWelcomePalette(
                isLight: true,
                background: Color(red: 250 / 255, green: 250 / 255, blue: 249 / 255),
                cardFill: Color.white,
                foreground: Color(red: 20 / 255, green: 21 / 255, blue: 27 / 255),
                muted: Color(red: 113 / 255, green: 113 / 255, blue: 122 / 255),
                pillFill: Color(red: 20 / 255, green: 21 / 255, blue: 27 / 255),
                pillForeground: Color.white,
                pillBorder: Color.black.opacity(0.08),
                emailCapsuleFill: Color.white,
                emailPlaceholder: Color(red: 113 / 255, green: 113 / 255, blue: 122 / 255),
                outlineBorder: Color.black.opacity(0.12),
                subtleSurface: Color.black.opacity(0.045),
                taoViolet: Color(red: 139 / 255, green: 70 / 255, blue: 246 / 255),
                danger: Color(red: 193 / 255, green: 0, blue: 7 / 255),
                success: Color(red: 5 / 255, green: 150 / 255, blue: 105 / 255)
            )
        }
        return MacWelcomePalette(
            isLight: false,
            background: Color(red: 15 / 255, green: 16 / 255, blue: 21 / 255),
            cardFill: Color(red: 22 / 255, green: 23 / 255, blue: 29 / 255),
            foreground: Color(red: 245 / 255, green: 245 / 255, blue: 247 / 255),
            muted: Color(red: 156 / 255, green: 163 / 255, blue: 175 / 255),
            pillFill: Color.white,
            pillForeground: Color(red: 15 / 255, green: 16 / 255, blue: 21 / 255),
            pillBorder: Color.clear,
            emailCapsuleFill: Color.white.opacity(0.05),
            emailPlaceholder: Color(red: 156 / 255, green: 163 / 255, blue: 175 / 255),
            outlineBorder: Color.white.opacity(0.12),
            subtleSurface: Color.white.opacity(0.06),
            taoViolet: Color(red: 161 / 255, green: 95 / 255, blue: 252 / 255),
            danger: Color(red: 1, green: 107 / 255, blue: 107 / 255),
            success: Color(red: 52 / 255, green: 211 / 255, blue: 153 / 255)
        )
    }
}
