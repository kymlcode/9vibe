import SwiftUI
import UIKit
import VibeTransport

// MARK: - Editorial Welcome & Sign-In Screen (Default Initial Screen + Auth Gate Modal)

/// Full-screen welcome and authentication screen designed around calm editorial minimalism:
/// centered TAO brand lockup, subtle top-right Skip (in initial landing mode), single-line hero artwork
/// with a warm terracotta spark, tagline, full-width pill provider buttons (Google, Apple, GitHub),
/// outlined email capsule leading into inline Email + 6-digit OTP verification, and footer terms links.
struct IOSWelcomeAuthView: View {
    enum Mode: Equatable {
        /// Default initial screen shown on launch when the user is not signed in.
        case initialLanding
        /// Modal screen presented when a browsing user taps a feature that requires signing in first.
        case modalGate(reason: String?)
    }

    private enum Step: Equatable {
        case landing
        case emailInput
        case otpVerify
    }

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let mode: Mode

    @FocusState private var emailFocused: Bool
    @FocusState private var otpFocused: Bool
    @State private var step: Step = .landing
    @State private var email = ""
    @State private var code = ""
    @State private var resendCountdown = 0
    @State private var busyProvider: AuthProviderKind?
    @State private var errorMessage: String?
    @State private var infoMessage: String?
    @State private var legalDocument: LegalDocumentKind?
    @State private var heroController = LoginHeroController()
    @State private var heroReady = false
    @State private var heroFailed = false
    @State private var isDraggingHero = false
    @State private var safeTopInset: CGFloat = 0
    @State private var heroStageTop: CGFloat = 0
    @State private var heroStageBottom: CGFloat = 0

    private var coordinator: IOSAuthCoordinator { IOSAuthCoordinator.shared }
    private var theme: AppTheme { TerminalSettings.shared.appTheme }
    private var isWorking: Bool { busyProvider != nil }

    var body: some View {
        let palette = WelcomeAuthPalette.forTheme(theme)

        ZStack {
            palette.background.ignoresSafeArea()

            if !heroFailed {
                LoginHeroView(
                    controller: heroController,
                    isLight: palette.isLight,
                    isActive: step == .landing && scenePhase == .active,
                    reduceMotion: reduceMotion,
                    stageTop: heroStageTop + safeTopInset,
                    stageBottom: heroStageBottom + safeTopInset,
                    onReady: { heroReady = true },
                    onFailed: { heroFailed = true }
                )
                .ignoresSafeArea(edges: .vertical)
                .opacity(step == .landing && heroReady ? 1 : 0)
                .animation(.easeOut(duration: 0.14), value: heroReady)
                .animation(.easeInOut(duration: 0.22), value: step)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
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
            .animation(.spring(response: 0.34, dampingFraction: 0.88), value: step)
        }
        .coordinateSpace(name: "welcome-hero-space")
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { safeTopInset = geo.safeAreaInsets.top }
                    .onChange(of: geo.safeAreaInsets.top) { _, top in safeTopInset = top }
            }
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("welcome-auth-screen")
        .sheet(item: $legalDocument) { doc in
            LegalDocumentSheet(kind: doc)
        }
        .task {
            await app.auth.loadProviders()
        }
        .task(id: resendCountdown) {
            guard resendCountdown > 0 else { return }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if resendCountdown > 0 { resendCountdown -= 1 }
        }
        .onChange(of: app.auth.isSignedIn) { _, signedIn in
            if signedIn, case .modalGate = mode {
                dismiss()
            }
        }
    }

    // MARK: - Top Bar

    private func topBar(palette: WelcomeAuthPalette) -> some View {
        ZStack {
            // Centered TAO brand lockup (vector dark/light adaptive, blends directly on canvas)
            Image(palette.isLight ? "TaoHorizontalLightBg" : "TaoHorizontalDarkBg")
                .renderingMode(.original)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(height: 30)
                .accessibilityLabel("TAO")

            HStack {
                if step != .landing {
                    Button {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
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
                        Image(systemName: "chevron.left")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(palette.foreground)
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Back")
                    .accessibilityIdentifier("welcome-back-button")
                } else if case .modalGate = mode {
                    Button {
                        coordinator.cancelActiveWebOAuth()
                        app.dismissAuthSheet()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(palette.muted)
                            .frame(width: 36, height: 36)
                            .background(palette.subtleSurface, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier("auth-sheet-close")
                }

                Spacer()

                if case .initialLanding = mode, step == .landing {
                    Button {
                        coordinator.cancelActiveWebOAuth()
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        app.skipAuthOnboarding()
                    } label: {
                        Text("Skip")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(palette.muted)
                            .padding(.horizontal, 12)
                            .frame(height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("welcome-skip-button")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    // MARK: - Step 1: Landing Hero & Provider Capsules

    private func landingContent(palette: WelcomeAuthPalette) -> some View {
        VStack(spacing: 0) {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .frame(minHeight: 200)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named("welcome-hero-space"))
                        .onChanged { value in
                            let x = value.location.x
                            let y = value.location.y + safeTopInset
                            if !isDraggingHero {
                                isDraggingHero = true
                                heroController.sendPointer(phase: "down", x: x, y: y)
                            } else {
                                heroController.sendPointer(phase: "move", x: x, y: y)
                            }
                        }
                        .onEnded { value in
                            isDraggingHero = false
                            heroController.sendPointer(phase: "up", x: value.location.x, y: value.location.y + safeTopInset)
                        }
                )
                .overlay {
                    if heroFailed {
                        WelcomeHeroArtwork(
                            inkColor: palette.foreground,
                            accentColor: palette.sparkAccent
                        )
                        .frame(width: 176, height: 150)
                        .transition(.opacity)
                    }
                }
                .background(
                    GeometryReader { geo in
                        let rect = geo.frame(in: .named("welcome-hero-space"))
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
                .accessibilityHidden(true)

            VStack(spacing: 10) {
                Text("AI workspace built for remote coding")
                    .font(.system(size: heroFailed ? 24 : 14.5, weight: heroFailed ? .regular : .medium))
                    .tracking(heroFailed ? -0.2 : 0.1)
                    .foregroundStyle(heroFailed ? palette.foreground : palette.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 24)

                if case .modalGate(let reason) = mode, let reason, !reason.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "lock.shield")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.sparkAccent)
                        Text(verbatim: reason)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(palette.muted)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(palette.subtleSurface, in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.outlineBorder, lineWidth: 0.8))
                    .padding(.horizontal, 24)
                }
            }
            .padding(.bottom, heroFailed ? 22 : 16)

            VStack(spacing: 11) {
                if let errorMessage {
                    statusBanner(text: errorMessage, isError: true, palette: palette) {
                        self.errorMessage = nil
                    }
                    .padding(.bottom, 4)
                }

                // 1. Continue with Google
                primaryProviderPill(
                    provider: .google,
                    title: "Continue with Google",
                    identifier: "auth-provider-google",
                    palette: palette
                ) {
                    Task { await runOAuth(.google) }
                }

                // 2. Continue with Apple
                primaryProviderPill(
                    provider: .apple,
                    title: "Continue with Apple",
                    identifier: "auth-provider-apple",
                    palette: palette
                ) {
                    Task { await runAppleSignIn() }
                }

                // 3. Continue with GitHub
                primaryProviderPill(
                    provider: .github,
                    title: "Continue with GitHub",
                    identifier: "auth-provider-github",
                    palette: palette
                ) {
                    Task { await runOAuth(.github) }
                }

                // 4. Outlined email capsule ("Personal or work email")
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    errorMessage = nil
                    infoMessage = nil
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) {
                        step = .emailInput
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        emailFocused = true
                    }
                } label: {
                    Text("Personal or work email")
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(palette.emailPlaceholder)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .background(palette.emailCapsuleFill, in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.outlineBorder, lineWidth: 1))
                        .contentShape(Capsule())
                }
                .buttonStyle(WelcomePillButtonStyle())
                .disabled(isWorking)
                .opacity(isWorking ? 0.55 : 1)
                .accessibilityIdentifier("auth-open-email-button")

                termsFooter(palette: palette)
                    .padding(.top, 8)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 14)
        }
    }

    private func primaryProviderPill(
        provider: AuthProviderKind,
        title: LocalizedStringKey,
        identifier: String,
        palette: WelcomeAuthPalette,
        action: @escaping () -> Void
    ) -> some View {
        let isThisBusy = busyProvider == provider
        return Button(action: action) {
            HStack(spacing: 10) {
                if isThisBusy {
                    TaoGeometricLoader(size: .small, color: palette.pillForeground)
                } else {
                    AuthProviderGlyph(
                        provider: provider,
                        size: 19,
                        tintOverride: palette.pillForeground
                    )
                }
                Text(title)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(palette.pillForeground)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(palette.pillFill, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(palette.pillBorder, lineWidth: palette.isLight ? 1 : 0)
            )
            .shadow(
                color: palette.isLight ? Color.black.opacity(0.05) : .clear,
                radius: 4,
                y: 1.5
            )
            .contentShape(Capsule())
        }
        .buttonStyle(WelcomePillButtonStyle())
        .disabled(isWorking)
        .opacity(isWorking && !isThisBusy ? 0.55 : 1)
        .accessibilityIdentifier(identifier)
    }

    private func termsFooter(palette: WelcomeAuthPalette) -> some View {
        VStack(spacing: 3) {
            HStack(spacing: 4) {
                Text("By continuing, you agree to TAO's")
                    .foregroundStyle(palette.muted)
                Button {
                    legalDocument = .terms
                } label: {
                    Text("Terms of Service")
                        .underline()
                        .foregroundStyle(palette.muted)
                }
                .buttonStyle(.plain)
                Text("and")
                    .foregroundStyle(palette.muted)
                Button {
                    legalDocument = .privacy
                } label: {
                    Text("Privacy Policy")
                        .underline()
                        .foregroundStyle(palette.muted)
                }
                .buttonStyle(.plain)
            }
            .font(.system(size: 11.5))
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 8)
    }

    // MARK: - Step 2: Inline Email Entry

    private func emailStepContent(palette: WelcomeAuthPalette) -> some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Sign in with email")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(palette.foreground)
                    Text("We'll send a 6-digit verification code to your inbox.")
                        .font(.subheadline)
                        .foregroundStyle(palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 24)

                if let errorMessage {
                    statusBanner(text: errorMessage, isError: true, palette: palette) {
                        self.errorMessage = nil
                    }
                }

                VStack(spacing: 14) {
                    TextField("Personal or work email", text: $email)
                        .keyboardType(.emailAddress)
                        .textContentType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($emailFocused)
                        .disabled(isWorking)
                        .font(.system(size: 16))
                        .foregroundStyle(palette.foreground)
                        .padding(.horizontal, 18)
                        .frame(height: 54)
                        .background(palette.emailCapsuleFill, in: Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    emailFocused ? palette.sparkAccent : palette.outlineBorder,
                                    lineWidth: emailFocused ? 1.5 : 1
                                )
                        )
                        .submitLabel(.continue)
                        .onSubmit {
                            if canSendEmail && !isWorking { Task { await sendOTP() } }
                        }
                        .accessibilityIdentifier("auth-email-field")

                    Button {
                        Task { await sendOTP() }
                    } label: {
                        HStack(spacing: 8) {
                            if busyProvider == .emailOTP {
                                TaoGeometricLoader(size: .small, color: palette.submitForeground)
                            }
                            Text("Continue with email")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(palette.submitForeground)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .background(
                            canSendEmail ? palette.submitFill : palette.submitFill.opacity(0.35),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(WelcomePillButtonStyle())
                    .disabled(!canSendEmail || isWorking)
                    .accessibilityIdentifier("auth-send-otp")
                }
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 32)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: - Step 3: 6-Digit OTP Verification

    private func otpStepContent(palette: WelcomeAuthPalette) -> some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Check your email")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(palette.foreground)
                    Text("Enter the 6-digit verification code sent to your inbox.")
                        .font(.subheadline)
                        .foregroundStyle(palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 24)

                if let errorMessage {
                    statusBanner(text: errorMessage, isError: true, palette: palette) {
                        self.errorMessage = nil
                    }
                }
                if let infoMessage {
                    statusBanner(text: infoMessage, isError: false, palette: palette) {
                        self.infoMessage = nil
                    }
                }

                HStack(spacing: 8) {
                    Text(verbatim: email.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(palette.foreground)
                        .lineLimit(1)
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.88)) {
                            step = .emailInput
                            code = ""
                            errorMessage = nil
                            infoMessage = nil
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { emailFocused = true }
                    } label: {
                        Image(systemName: "pencil")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.sparkAccent)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(palette.subtleSurface, in: Capsule())
                .overlay(Capsule().strokeBorder(palette.outlineBorder, lineWidth: 1))

                WelcomeSegmentedOTPField(
                    code: $code,
                    isFocused: $otpFocused,
                    disabled: isWorking,
                    palette: palette
                ) {
                    if code.count == 6 && !isWorking { Task { await verifyOTP() } }
                }

                HStack(spacing: 5) {
                    Text("Didn't receive a code?")
                        .font(.footnote)
                        .foregroundStyle(palette.muted)
                    if resendCountdown > 0 {
                        Text("Resend (\(resendCountdown)s)")
                            .font(.footnote.weight(.medium).monospacedDigit())
                            .foregroundStyle(palette.muted)
                    } else {
                        Button("Resend") {
                            Task { await sendOTP() }
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(palette.sparkAccent)
                        .disabled(isWorking)
                    }
                    Spacer()
                }

                Button {
                    Task { await verifyOTP() }
                } label: {
                    HStack(spacing: 8) {
                        if busyProvider == .emailOTP {
                            TaoGeometricLoader(size: .small, color: palette.submitForeground)
                        }
                        Text("Continue")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(palette.submitForeground)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(
                        code.count == 6 ? palette.submitFill : palette.submitFill.opacity(0.35),
                        in: Capsule()
                    )
                }
                .buttonStyle(WelcomePillButtonStyle())
                .disabled(code.count != 6 || isWorking)
                .accessibilityIdentifier("auth-verify-otp")
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 32)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: - Banners

    private func statusBanner(
        text: String,
        isError: Bool,
        palette: WelcomeAuthPalette,
        onDismiss: @escaping () -> Void
    ) -> some View {
        let tint = isError ? palette.danger : palette.success
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(tint)
                .padding(.top, 1)
            Text(verbatim: text)
                .font(.footnote)
                .foregroundStyle(palette.foreground)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.muted)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(tint.opacity(palette.isLight ? 0.09 : 0.15), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(tint.opacity(0.32), lineWidth: 1)
        )
    }

    // MARK: - Auth Actions

    private var canSendEmail: Bool {
        let t = email.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.contains("@") && t.contains(".") && t.count >= 5
    }

    private func sendOTP() async {
        busyProvider = .emailOTP
        errorMessage = nil
        infoMessage = nil
        defer { busyProvider = nil }
        do {
            let res = try await app.auth.startEmailOTP(email: email, linkToCurrentAccount: false)
            withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) {
                step = .otpVerify
            }
            resendCountdown = max(15, res.resendAfterSeconds)
            if let devCode = res.devCode {
                code = devCode
                infoMessage = String(localized: "Code sent to \(res.email)")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { otpFocused = true }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func verifyOTP() async {
        busyProvider = .emailOTP
        errorMessage = nil
        defer { busyProvider = nil }
        do {
            try await app.auth.verifyEmailOTP(email: email, code: code, linkToCurrentAccount: false)
            if case .modalGate = mode { dismiss() }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runAppleSignIn() async {
        busyProvider = .apple
        errorMessage = nil
        defer { busyProvider = nil }
        do {
            let nonce = AuthAppleNonce.generate()
            let cred = try await coordinator.performAppleSignIn(nonce: nonce)
            try await app.auth.completeAppleSignIn(
                identityToken: cred.identityToken,
                nonce: nonce.raw,
                displayName: cred.displayName,
                linkToCurrentAccount: false
            )
            if case .modalGate = mode { dismiss() }
        } catch AuthError.cancelled {
            // Cancelled cleanly.
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runOAuth(_ provider: AuthProviderKind) async {
        busyProvider = provider
        errorMessage = nil
        defer { busyProvider = nil }
        do {
            let (url, pkce) = try await app.auth.prepareOAuthLoginAsync(provider: provider)
            let callbackURL = try await coordinator.performWebOAuthWithPolling(url: url, pkce: pkce, authManager: app.auth)
            try await app.auth.completeOAuthCallback(url: callbackURL, pkce: pkce, linkToCurrentAccount: false)
            if case .modalGate = mode { dismiss() }
        } catch AuthError.cancelled {
            // Cancelled cleanly.
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Welcome Editorial Palette

private struct WelcomeAuthPalette {
    let isLight: Bool
    let background: Color
    let foreground: Color
    let muted: Color
    let sparkAccent: Color
    let pillFill: Color
    let pillForeground: Color
    let pillBorder: Color
    let emailCapsuleFill: Color
    let emailPlaceholder: Color
    let outlineBorder: Color
    let subtleSurface: Color
    let submitFill: Color
    let submitForeground: Color
    let danger: Color
    let success: Color

    static func forTheme(_ theme: AppTheme) -> WelcomeAuthPalette {
        if theme.isLight {
            return WelcomeAuthPalette(
                isLight: true,
                background: Color(red: 250 / 255, green: 249 / 255, blue: 245 / 255),
                foreground: Color(red: 24 / 255, green: 24 / 255, blue: 23 / 255),
                muted: Color(red: 115 / 255, green: 114 / 255, blue: 108 / 255),
                sparkAccent: Color(red: 217 / 255, green: 119 / 255, blue: 87 / 255),
                pillFill: .white,
                pillForeground: Color(red: 20 / 255, green: 20 / 255, blue: 19 / 255),
                pillBorder: Color(red: 227 / 255, green: 225 / 255, blue: 218 / 255),
                emailCapsuleFill: Color(red: 241 / 255, green: 239 / 255, blue: 233 / 255),
                emailPlaceholder: Color(red: 110 / 255, green: 109 / 255, blue: 103 / 255),
                outlineBorder: Color(red: 216 / 255, green: 213 / 255, blue: 204 / 255),
                subtleSurface: Color(red: 241 / 255, green: 239 / 255, blue: 233 / 255),
                submitFill: Color(red: 24 / 255, green: 24 / 255, blue: 23 / 255),
                submitForeground: .white,
                danger: Color(red: 193 / 255, green: 0, blue: 7 / 255),
                success: Color(red: 5 / 255, green: 150 / 255, blue: 105 / 255)
            )
        }
        return WelcomeAuthPalette(
            isLight: false,
            background: Color(red: 20 / 255, green: 20 / 255, blue: 19 / 255),
            foreground: Color(red: 245 / 255, green: 244 / 255, blue: 240 / 255),
            muted: Color(red: 142 / 255, green: 141 / 255, blue: 137 / 255),
            sparkAccent: Color(red: 217 / 255, green: 119 / 255, blue: 87 / 255),
            pillFill: .white,
            pillForeground: Color(red: 20 / 255, green: 20 / 255, blue: 19 / 255),
            pillBorder: .clear,
            emailCapsuleFill: Color(red: 28 / 255, green: 28 / 255, blue: 26 / 255),
            emailPlaceholder: Color(red: 142 / 255, green: 141 / 255, blue: 137 / 255),
            outlineBorder: Color.white.opacity(0.15),
            subtleSurface: Color.white.opacity(0.06),
            submitFill: .white,
            submitForeground: Color(red: 20 / 255, green: 20 / 255, blue: 19 / 255),
            danger: Color(red: 1.0, green: 100 / 255, blue: 103 / 255),
            success: Color(red: 52 / 255, green: 211 / 255, blue: 153 / 255)
        )
    }
}

// MARK: - Fallback Continuous-Line Hero Illustration

/// Original minimalist continuous-line editorial artwork for fallback when WebView hero is unavailable.
/// a fluid ink stroke tracing a mobile-to-terminal prompt wave curving smoothly into a floating warm terracotta node.
private struct WelcomeHeroArtwork: View {
    let inkColor: Color
    let accentColor: Color

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let stroke = StrokeStyle(lineWidth: 4.4, lineCap: .round, lineJoin: .round)

            // Continuous fluid ribbon: terminal chevron -> signal wave -> gentle sweeping cradle -> upward stem
            var line = Path()
            line.move(to: CGPoint(x: w * 0.14, y: h * 0.42))
            line.addCurve(
                to: CGPoint(x: w * 0.36, y: h * 0.50),
                control1: CGPoint(x: w * 0.24, y: h * 0.34),
                control2: CGPoint(x: w * 0.34, y: h * 0.43)
            )
            line.addCurve(
                to: CGPoint(x: w * 0.17, y: h * 0.65),
                control1: CGPoint(x: w * 0.38, y: h * 0.56),
                control2: CGPoint(x: w * 0.25, y: h * 0.60)
            )
            line.addCurve(
                to: CGPoint(x: w * 0.55, y: h * 0.84),
                control1: CGPoint(x: w * 0.10, y: h * 0.72),
                control2: CGPoint(x: w * 0.32, y: h * 0.90)
            )
            line.addCurve(
                to: CGPoint(x: w * 0.84, y: h * 0.46),
                control1: CGPoint(x: w * 0.78, y: h * 0.78),
                control2: CGPoint(x: w * 0.89, y: h * 0.60)
            )
            line.addCurve(
                to: CGPoint(x: w * 0.54, y: h * 0.38),
                control1: CGPoint(x: w * 0.80, y: h * 0.34),
                control2: CGPoint(x: w * 0.62, y: h * 0.48)
            )
            line.addCurve(
                to: CGPoint(x: w * 0.54, y: h * 0.24),
                control1: CGPoint(x: w * 0.49, y: h * 0.33),
                control2: CGPoint(x: w * 0.51, y: h * 0.28)
            )

            ctx.stroke(line, with: .color(inkColor), style: stroke)

            // Secondary quiet signal arc echoing remote link
            var arc = Path()
            arc.move(to: CGPoint(x: w * 0.69, y: h * 0.14))
            arc.addCurve(
                to: CGPoint(x: w * 0.85, y: h * 0.28),
                control1: CGPoint(x: w * 0.76, y: h * 0.15),
                control2: CGPoint(x: w * 0.82, y: h * 0.20)
            )
            ctx.stroke(arc, with: .color(inkColor.opacity(0.9)), style: stroke)

            // Signature warm terracotta focal orb
            let orbDiameter = min(w, h) * 0.145
            let orbCenter = CGPoint(x: w * 0.54, y: h * 0.20)
            let orbRect = CGRect(
                x: orbCenter.x - orbDiameter / 2,
                y: orbCenter.y - orbDiameter / 2,
                width: orbDiameter,
                height: orbDiameter
            )
            ctx.fill(Path(ellipseIn: orbRect), with: .color(accentColor))
        }
    }
}

// MARK: - Editorial 6-Box Segmented OTP Field

private struct WelcomeSegmentedOTPField: View {
    @Binding var code: String
    var isFocused: FocusState<Bool>.Binding
    let disabled: Bool
    let palette: WelcomeAuthPalette
    let onComplete: () -> Void

    var body: some View {
        let digits = Array(code.prefix(6))
        ZStack {
            TextField("", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .focused(isFocused)
                .disabled(disabled)
                .opacity(0.015)
                .frame(maxWidth: .infinity, maxHeight: 54)
                .onChange(of: code) { _, next in
                    let cleaned = String(next.filter(\.isNumber).prefix(6))
                    if cleaned != next { code = cleaned }
                    if cleaned.count == 6 { onComplete() }
                }
                .accessibilityIdentifier("auth-otp-field")

            HStack(spacing: 8) {
                ForEach(0..<6, id: \.self) { idx in
                    let isActive = isFocused.wrappedValue && (idx == digits.count || (digits.count == 6 && idx == 5))
                    let char = idx < digits.count ? String(digits[idx]) : ""
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(palette.emailCapsuleFill)
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(
                                isActive ? palette.sparkAccent : palette.outlineBorder,
                                lineWidth: isActive ? 1.5 : 1
                            )
                        Text(verbatim: char)
                            .font(.title3.weight(.semibold).monospaced())
                            .foregroundStyle(palette.foreground)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 54)
                }
            }
            .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if !disabled { isFocused.wrappedValue = true }
        }
    }
}

private struct WelcomePillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .opacity(configuration.isPressed ? 0.90 : 1.0)
            .animation(.spring(response: 0.2, dampingFraction: 0.78), value: configuration.isPressed)
    }
}

// MARK: - Legal Document Sheet (Terms of Service & Privacy Policy)

enum LegalDocumentKind: String, Identifiable {
    case terms
    case privacy
    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .terms: "Terms of Service"
        case .privacy: "Privacy Policy"
        }
    }
}

struct LegalDocumentSheet: View {
    let kind: LegalDocumentKind
    @Environment(\.dismiss) private var dismiss
    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if kind == .terms {
                        legalSection(
                            heading: "Service Overview",
                            body: "TAO connects your mobile device to computers you explicitly authorize so you can view terminals, project files, and remote desktops remotely."
                        )
                        legalSection(
                            heading: "Account & Device Responsibility",
                            body: "You are responsible for safeguarding your TAO account credentials, pairing codes, and computers linked to your account. You may unlink devices or delete your account at any time in Settings."
                        )
                        legalSection(
                            heading: "Acceptable Use",
                            body: "Only pair and access computers that you own or have explicit permission to control."
                        )
                    } else {
                        legalSection(
                            heading: "Account Data",
                            body: "TAO stores only the minimum profile details needed to authenticate your account (email, display name, avatar, and linked sign-in providers). You can permanently delete your account and sessions at any time from Settings -> Account."
                        )
                        legalSection(
                            heading: "End-to-End Device Pairing",
                            body: "Host pairing secrets stay in your device Keychain and are sealed to your computer's public key. Cloud Sync vaults are encrypted client-side with AES-256-GCM before upload."
                        )
                        legalSection(
                            heading: "No Code Harvesting",
                            body: "Terminal output, source code, and remote desktop frames stream directly between your paired computer and your device and are never used to train models."
                        )
                    }
                }
                .padding(20)
            }
            .background(theme.swiftUIBackground.ignoresSafeArea())
            .navigationTitle(kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func legalSection(heading: LocalizedStringKey, body: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(heading)
                .font(.headline.weight(.semibold))
                .foregroundStyle(theme.swiftUIForeground)
            Text(body)
                .font(.subheadline)
                .foregroundStyle(theme.swiftUIMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}
