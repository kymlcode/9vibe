import SwiftUI
import UIKit
import VibeTransport

// MARK: - T3 Code Mobile / Clerk Theme Palette (exact hex tokens from reference/t3code/apps/mobile/clerk-theme.json)

private struct T3MobileAuthPalette {
    let isLight: Bool
    let background: Color
    let card: Color
    let input: Color
    let tile: Color
    let border: Color
    let inputBorder: Color
    let foreground: Color
    let mutedForeground: Color
    let primary: Color
    let danger: Color
    let dangerSurface: Color
    let success: Color
    let successSurface: Color

    static func forTheme(_ theme: AppTheme) -> T3MobileAuthPalette {
        if theme.isLight {
            return T3MobileAuthPalette(
                isLight: true,
                background: Color(t3Hex: 0xFCFCFC),
                card: Color(t3Hex: 0xFFFFFF),
                input: Color(t3Hex: 0xFFFFFF),
                tile: Color(t3Hex: 0xFAFAFA),
                border: Color(t3Hex: 0xE4E4E7),
                inputBorder: Color(t3Hex: 0xD4D4D8),
                foreground: Color(t3Hex: 0x27272A),
                mutedForeground: Color(t3Hex: 0x71717B),
                primary: Color(t3Hex: 0x1B4ED8),
                danger: Color(t3Hex: 0xC10007),
                dangerSurface: Color(t3Hex: 0xC10007, alpha: 0.08),
                success: Color(t3Hex: 0x059669),
                successSurface: Color(t3Hex: 0x059669, alpha: 0.11)
            )
        }
        return T3MobileAuthPalette(
            isLight: false,
            background: Color(t3Hex: 0x0A0A0A),
            card: Color(t3Hex: 0x111111),
            input: Color(t3Hex: 0x111111),
            tile: Color(t3Hex: 0x161618),
            border: Color(t3Hex: 0x1F1F23),
            inputBorder: Color(t3Hex: 0x27272A),
            foreground: Color(t3Hex: 0xF5F5F5),
            mutedForeground: Color(t3Hex: 0x818181),
            primary: Color(t3Hex: 0x346BF1),
            danger: Color(t3Hex: 0xFF6467),
            dangerSurface: Color(t3Hex: 0xFF6467, alpha: 0.14),
            success: Color(t3Hex: 0x34D399),
            successSurface: Color(t3Hex: 0x34D399, alpha: 0.14)
        )
    }
}

private extension Color {
    init(t3Hex: UInt32, alpha: Double = 1.0) {
        self.init(
            .sRGB,
            red: Double((t3Hex >> 16) & 0xFF) / 255.0,
            green: Double((t3Hex >> 8) & 0xFF) / 255.0,
            blue: Double(t3Hex & 0xFF) / 255.0,
            opacity: alpha
        )
    }
}

// MARK: - Cached User Avatar View (iOS)

struct IOSUserAvatarView: View {
    let user: AuthUser
    var size: CGFloat = 32

    @State private var image: UIImage?
    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    var body: some View {
        let palette = T3MobileAuthPalette.forTheme(theme)
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            } else {
                Circle()
                    .fill(palette.primary.opacity(palette.isLight ? 0.12 : 0.22))
                Text(verbatim: user.initials)
                    .font(.system(size: max(10, size * 0.38), weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.isLight ? palette.primary : Color(t3Hex: 0x93C5FD))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(
            Circle().strokeBorder(palette.border, lineWidth: 0.8)
        )
        .task(id: user.avatarUrl) {
            guard let urlStr = user.avatarUrl, !urlStr.isEmpty else {
                image = nil
                return
            }
            if let data = await AuthAvatarCache.shared.data(for: urlStr),
               let decoded = UIImage(data: data) {
                image = decoded
            }
        }
    }
}

// MARK: - Sign In / Link Email Sheet (1:1 T3 Code / Clerk Mobile Appearance)

struct IOSAuthSheetView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    /// When true, links an Email OTP method to the currently signed-in account instead of starting a new login.
    var linkEmailOnly: Bool = false
    var onSuccess: (() -> Void)? = nil

    @FocusState private var emailFocused: Bool
    @FocusState private var otpFocused: Bool
    @State private var email = ""
    @State private var code = ""
    @State private var otpSent = false
    @State private var resendCountdown = 0
    @State private var working = false
    @State private var errorMessage: String?
    @State private var infoMessage: String?

    private var coordinator: IOSAuthCoordinator { IOSAuthCoordinator.shared }
    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    var body: some View {
        let palette = T3MobileAuthPalette.forTheme(theme)

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    headerSection(palette: palette)

                    if let errorMessage {
                        messageBanner(text: errorMessage, style: .error, palette: palette) {
                            self.errorMessage = nil
                        }
                    }
                    if let infoMessage {
                        messageBanner(text: infoMessage, style: .success, palette: palette) {
                            self.infoMessage = nil
                        }
                    }

                    if !otpSent {
                        if !linkEmailOnly {
                            thirdPartyButtons(palette: palette)
                            orDivider(palette: palette)
                        }
                        emailEntrySection(palette: palette)
                    } else {
                        otpVerifySection(palette: palette)
                    }

                    // Quiet Clerk-style footer
                    HStack(spacing: 6) {
                        Image(systemName: "lock.shield")
                            .font(.system(size: 11, weight: .medium))
                        Text("Secured by TAO")
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(palette.mutedForeground.opacity(0.8))
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
                }
                .padding(.horizontal, 22)
                .padding(.top, 14)
                .padding(.bottom, 32)
            }
            .background(palette.background.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(linkEmailOnly ? String(appLocalized: "Cancel") : String(appLocalized: "Not now")) {
                        coordinator.cancelActiveWebOAuth()
                        dismiss()
                    }
                    .foregroundStyle(palette.mutedForeground)
                    .accessibilityIdentifier("auth-sheet-close")
                }
            }
            .task {
                await app.auth.loadProviders()
                if linkEmailOnly { emailFocused = true }
            }
            .task(id: resendCountdown) {
                guard resendCountdown > 0 else { return }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if resendCountdown > 0 { resendCountdown -= 1 }
            }
        }
    }

    private func headerSection(palette: T3MobileAuthPalette) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(palette.isLight ? "TaoHorizontalLightBg" : "TaoHorizontalDarkBg")
                .renderingMode(.original)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(height: 26)
                .accessibilityLabel("TAO")

            VStack(alignment: .leading, spacing: 5) {
                Text(headerTitle)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(palette.foreground)
                Text(headerSubtitle)
                    .font(.subheadline)
                    .foregroundStyle(palette.mutedForeground)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var headerTitle: LocalizedStringKey {
        if otpSent { return "Check your email" }
        return linkEmailOnly ? "Add email address" : "Sign in to TAO"
    }

    private var headerSubtitle: LocalizedStringKey {
        if otpSent { return "Enter the 6-digit verification code sent to your inbox." }
        return linkEmailOnly
            ? "Verify a 6-digit code to link email sign-in to your account."
            : "Welcome back! Please sign in to continue"
    }

    private func thirdPartyButtons(palette: T3MobileAuthPalette) -> some View {
        VStack(spacing: 10) {
            // Unified Clerk / T3 Code outline social buttons with exact official platform logos
            socialButton(
                provider: .apple,
                title: "Continue with Apple",
                identifier: "auth-provider-apple",
                palette: palette
            ) {
                Task { await runAppleSignIn() }
            }

            socialButton(
                provider: .google,
                title: "Continue with Google",
                identifier: "auth-provider-google",
                palette: palette
            ) {
                Task { await runOAuth(.google) }
            }

            socialButton(
                provider: .github,
                title: "Continue with GitHub",
                identifier: "auth-provider-github",
                palette: palette
            ) {
                Task { await runOAuth(.github) }
            }
        }
    }

    private func socialButton(
        provider: AuthProviderKind,
        title: LocalizedStringKey,
        identifier: String,
        palette: T3MobileAuthPalette,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                AuthProviderGlyph(provider: provider, size: 18)
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(palette.foreground)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background(palette.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(palette.border, lineWidth: 1)
            )
            .shadow(color: palette.isLight ? Color.black.opacity(0.03) : .clear, radius: 2, y: 1)
        }
        .buttonStyle(.plain)
        .disabled(working)
        .opacity(working ? 0.55 : 1)
        .accessibilityIdentifier(identifier)
    }

    private func orDivider(palette: T3MobileAuthPalette) -> some View {
        HStack(spacing: 12) {
            Rectangle().fill(palette.border).frame(height: 1)
            Text("or")
                .font(.caption.weight(.medium))
                .foregroundStyle(palette.mutedForeground)
            Rectangle().fill(palette.border).frame(height: 1)
        }
    }

    private func emailEntrySection(palette: T3MobileAuthPalette) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 7) {
                Text("Email address")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(palette.foreground)

                TextField("Enter your email address", text: $email)
                    .keyboardType(.emailAddress)
                    .textContentType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($emailFocused)
                    .disabled(working)
                    .padding(.horizontal, 14)
                    .frame(height: 46)
                    .background(palette.input, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(emailFocused ? palette.primary : palette.inputBorder, lineWidth: emailFocused ? 1.5 : 1)
                    )
                    .foregroundStyle(palette.foreground)
                    .submitLabel(.continue)
                    .onSubmit {
                        if canSendEmail && !working { Task { await sendOTP() } }
                    }
                    .accessibilityIdentifier("auth-email-field")
            }

            Button {
                Task { await sendOTP() }
            } label: {
                HStack(spacing: 8) {
                    if working { TaoGeometricLoader(size: .small, color: .white) }
                    Text("Continue")
                        .font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(
                    canSendEmail ? palette.primary : palette.primary.opacity(0.45),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(!canSendEmail || working)
            .accessibilityIdentifier("auth-send-otp")
        }
    }

    private func otpVerifySection(palette: T3MobileAuthPalette) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 8) {
                Text(verbatim: email.trimmingCharacters(in: .whitespacesAndNewlines))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(palette.foreground)
                    .lineLimit(1)
                Button {
                    otpSent = false
                    code = ""
                    errorMessage = nil
                    infoMessage = nil
                } label: {
                    Image(systemName: "pencil")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.primary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(palette.tile, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.border, lineWidth: 1))

            // 6 segmented OTP boxes with native `.oneTimeCode` autofill
            IOSSegmentedOTPField(
                code: $code,
                isFocused: $otpFocused,
                disabled: working,
                palette: palette
            ) {
                if code.count == 6 && !working { Task { await verifyOTP() } }
            }

            HStack(spacing: 5) {
                Text("Didn't receive a code?")
                    .font(.footnote)
                    .foregroundStyle(palette.mutedForeground)
                if resendCountdown > 0 {
                    Text("Resend (\(resendCountdown)s)")
                        .font(.footnote.weight(.medium).monospacedDigit())
                        .foregroundStyle(palette.mutedForeground)
                } else {
                    Button("Resend") {
                        Task { await sendOTP() }
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(palette.primary)
                    .disabled(working)
                }
                Spacer()
            }

            Button {
                Task { await verifyOTP() }
            } label: {
                HStack(spacing: 8) {
                    if working { TaoGeometricLoader(size: .small, color: .white) }
                    Text(linkEmailOnly ? "Verify & Link" : "Continue")
                        .font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(
                    code.count == 6 ? palette.primary : palette.primary.opacity(0.45),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(code.count != 6 || working)
            .accessibilityIdentifier("auth-verify-otp")
        }
    }

    private enum BannerStyle { case error, success }

    private func messageBanner(
        text: String,
        style: BannerStyle,
        palette: T3MobileAuthPalette,
        onDismiss: @escaping () -> Void
    ) -> some View {
        let tint = style == .error ? palette.danger : palette.success
        let bg = style == .error ? palette.dangerSurface : palette.successSurface
        let symbol = style == .error ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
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
                    .foregroundStyle(palette.mutedForeground)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(bg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(tint.opacity(0.32), lineWidth: 1))
    }

    private var canSendEmail: Bool {
        let t = email.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.contains("@") && t.contains(".") && t.count >= 5
    }

    private func sendOTP() async {
        working = true
        errorMessage = nil
        infoMessage = nil
        defer { working = false }
        do {
            let res = try await app.auth.startEmailOTP(email: email, linkToCurrentAccount: linkEmailOnly)
            otpSent = true
            resendCountdown = max(15, res.resendAfterSeconds)
            if let devCode = res.devCode {
                code = devCode
                infoMessage = String(appLocalized: "Code sent to \(res.email)")
            }
            DispatchQueue.main.async { otpFocused = true }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func verifyOTP() async {
        working = true
        errorMessage = nil
        defer { working = false }
        do {
            try await app.auth.verifyEmailOTP(email: email, code: code, linkToCurrentAccount: linkEmailOnly)
            onSuccess?()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runAppleSignIn() async {
        working = true
        errorMessage = nil
        defer { working = false }
        do {
            let nonce = AuthAppleNonce.generate()
            let cred = try await coordinator.performAppleSignIn(nonce: nonce)
            try await app.auth.completeAppleSignIn(
                identityToken: cred.identityToken,
                nonce: nonce.raw,
                displayName: cred.displayName,
                linkToCurrentAccount: false
            )
            onSuccess?()
            dismiss()
        } catch AuthError.cancelled {
            // User dismissed system sheet cleanly.
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runOAuth(_ provider: AuthProviderKind) async {
        working = true
        errorMessage = nil
        defer { working = false }
        do {
            // Pre-mint direct Google/GitHub authorizeUrl over fast JSON API, then race ASWebAuthenticationSession + onOpenURL + status poll.
            let (url, pkce) = try await app.auth.prepareOAuthLoginAsync(provider: provider)
            let callbackURL = try await coordinator.performWebOAuthWithPolling(url: url, pkce: pkce, authManager: app.auth)
            try await app.auth.completeOAuthCallback(url: callbackURL, pkce: pkce, linkToCurrentAccount: false)
            onSuccess?()
            dismiss()
        } catch AuthError.cancelled {
            // User dismissed browser auth sheet cleanly.
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - 6-Box Segmented OTP Input (iOS)

private struct IOSSegmentedOTPField: View {
    @Binding var code: String
    var isFocused: FocusState<Bool>.Binding
    let disabled: Bool
    let palette: T3MobileAuthPalette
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
                .frame(maxWidth: .infinity, maxHeight: 50)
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
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(palette.input)
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(isActive ? palette.primary : palette.inputBorder, lineWidth: isActive ? 1.5 : 1)
                        Text(verbatim: char)
                            .font(.title3.weight(.semibold).monospaced())
                            .foregroundStyle(palette.foreground)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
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

// MARK: - Settings -> Account Pane (1:1 T3 Code Clerk Mobile UserProfile / T3ConnectProfilePage)

struct IOSAccountSettingsPane: View {
    @Environment(AppModel.self) private var app
    @State private var linkingEmail = false
    private var coordinator: IOSAuthCoordinator { IOSAuthCoordinator.shared }
    @State private var confirmingSignOut = false
    @State private var confirmingDelete = false
    @State private var deleteConfirmInput = ""
    @State private var statusError: String?
    @State private var statusSuccess: String?
    @State private var busyProvider: AuthProviderKind?
    @State private var copiedId = false

    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    private var cardFill: Color { theme.swiftUISurfaceElevated }
    private var cardBorder: Color { theme.swiftUIBorder.opacity(theme.isLight ? 0.55 : 0.72) }
    private var dividerColor: Color { theme.swiftUIBorder.opacity(theme.isLight ? 0.5 : 0.45) }
    private var dangerColor: Color { theme.isLight ? Color(t3Hex: 0xC10007) : Color(t3Hex: 0xFF6B6B) }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 20) {
                // Always-visible top feedback banner
                if statusError != nil || statusSuccess != nil {
                    VStack(spacing: 8) {
                        if let statusError {
                            topBanner(text: statusError, isError: true) {
                                self.statusError = nil
                            }
                        }
                        if let statusSuccess {
                            topBanner(text: statusSuccess, isError: false) {
                                self.statusSuccess = nil
                            }
                        }
                    }
                }

                if app.auth.isSignedIn, let user = app.auth.user {
                    profileCard(user: user)
                    connectedAccountsSection
                    subscriptionSection
                    activeDevicesSection
                    accountActionsSection
                } else {
                    signedOutHeroCard
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 108)
        }
        .background(theme.swiftUIBackground.ignoresSafeArea())
        .refreshable {
            await app.auth.loadProviders()
            if app.auth.isSignedIn {
                try? await app.auth.refreshProfile()
                try? await app.auth.refreshSessions()
            }
        }
        .task {
            await app.auth.loadProviders()
            if app.auth.isSignedIn {
                try? await app.auth.refreshProfile()
                try? await app.auth.refreshSessions()
            }
        }
        .sheet(isPresented: $linkingEmail) {
            IOSAuthSheetView(linkEmailOnly: true) {
                statusError = nil
                statusSuccess = String(appLocalized: "Email linked successfully.")
            }
            .environment(app)
        }
        .confirmationDialog("Sign out of TAO?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) {
                Task { await app.signOutAndResetSession() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your locally paired computers stay on this device.")
        }
        .alert("Delete account permanently?", isPresented: $confirmingDelete) {
            TextField("Type DELETE to confirm", text: $deleteConfirmInput)
                .textInputAutocapitalization(.characters)
            Button("Delete Account", role: .destructive) {
                guard deleteConfirmInput.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "DELETE" else {
                    statusError = String(appLocalized: "Type DELETE to confirm account deletion.")
                    return
                }
                Task {
                    do {
                        try await app.deleteAccountAndResetSession()
                        deleteConfirmInput = ""
                    } catch {
                        statusError = error.localizedDescription
                    }
                }
            }
            Button("Cancel", role: .cancel) { deleteConfirmInput = "" }
        } message: {
            Text("This permanently deletes your TAO account, linked sign-in methods, and active sessions. This cannot be undone.")
        }
    }

    private func topBanner(text: String, isError: Bool, onDismiss: @escaping () -> Void) -> some View {
        let tint: Color = isError ? dangerColor : Color.green
        return HStack(alignment: .top, spacing: 9) {
            Image(systemName: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(tint)
                .padding(.top, 1)
            Text(verbatim: text)
                .font(.footnote)
                .foregroundStyle(theme.swiftUIForeground)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(theme.swiftUIMuted)
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .background(tint.opacity(theme.isLight ? 0.08 : 0.14), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(tint.opacity(0.28), lineWidth: 0.8))
    }

    private func accountSectionLabel(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.footnote.weight(.medium))
            .foregroundStyle(theme.swiftUIMuted)
            .padding(.horizontal, 8)
    }

    private var signedOutHeroCard: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image(theme.isLight ? "TaoHorizontalLightBg" : "TaoHorizontalDarkBg")
                .renderingMode(.original)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(height: 24)
                .accessibilityLabel("TAO")

            VStack(alignment: .leading, spacing: 5) {
                Text("TAO Account")
                    .font(.system(size: 19, weight: .semibold))
                    .tracking(-0.3)
                    .foregroundStyle(theme.swiftUIForeground)
                Text("Sign in to sync your profile across iOS and Mac, manage active sessions, and share your upcoming 3-day free trial & Pro subscription.")
                    .font(.footnote)
                    .foregroundStyle(theme.swiftUIMuted)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                ForEach(AuthProviderKind.allCases) { p in
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(theme.swiftUIBackground)
                            .frame(width: 36, height: 36)
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(cardBorder, lineWidth: 0.7))
                        AuthProviderGlyph(provider: p, size: 16)
                    }
                }
                Spacer()
            }

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                app.showingAuthSheet = true
            } label: {
                Text("Sign In / Sign Up")
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(theme.swiftUIBackground)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(theme.swiftUIForeground, in: Capsule())
                    .shadow(color: theme.isLight ? Color.black.opacity(0.08) : .clear, radius: 10, y: 4)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("account-open-signin")
        }
        .padding(20)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(cardBorder, lineWidth: 0.6))
        .shadow(color: theme.isLight ? Color.black.opacity(0.035) : .clear, radius: 14, y: 4)
    }

    private func profileCard(user: AuthUser) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            accountSectionLabel("Profile")

            HStack(spacing: 14) {
                IOSUserAvatarView(user: user, size: 54)

                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: user.primaryLabel)
                        .font(.system(size: 17, weight: .semibold))
                        .tracking(-0.2)
                        .foregroundStyle(theme.swiftUIForeground)
                        .lineLimit(1)

                    if let email = user.email, email != user.primaryLabel {
                        Text(verbatim: email)
                            .font(.footnote)
                            .foregroundStyle(theme.swiftUIMuted)
                            .lineLimit(1)
                    }

                    Button {
                        UIPasteboard.general.string = user.id
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        withAnimation(.easeOut(duration: 0.16)) { copiedId = true }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                            withAnimation(.easeOut(duration: 0.2)) { copiedId = false }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(verbatim: "ID \(user.id.prefix(10))…")
                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(theme.swiftUIMuted)
                            Image(systemName: copiedId ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(copiedId ? Color.green : theme.swiftUIMuted.opacity(0.75))
                        }
                        .padding(.top, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 0)
            }
            .padding(18)
            .background(cardFill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(cardBorder, lineWidth: 0.6))
            .shadow(color: theme.isLight ? Color.black.opacity(0.035) : .clear, radius: 14, y: 4)
        }
    }

    private var connectedAccountsSection: some View {
        let linked = Dictionary(app.auth.identities.map { ($0.provider, $0) }, uniquingKeysWith: { first, _ in first })
        let canUnlink = app.auth.identities.count > 1

        return VStack(alignment: .leading, spacing: 8) {
            accountSectionLabel("Connected accounts")

            VStack(spacing: 0) {
                ForEach(Array(AuthProviderKind.allCases.enumerated()), id: \.element.id) { idx, provider in
                    let identity = linked[provider]
                    if idx > 0 {
                        Rectangle()
                            .fill(dividerColor)
                            .frame(height: 0.5)
                            .padding(.leading, 62)
                    }
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(theme.swiftUIBackground)
                                .frame(width: 34, height: 34)
                                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(cardBorder, lineWidth: 0.6))
                            AuthProviderGlyph(provider: provider, size: 16)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(providerDisplayName(provider))
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(theme.swiftUIForeground)
                                if identity != nil {
                                    Circle()
                                        .fill(theme.isLight ? Color(t3Hex: 0x16A34A) : Color(t3Hex: 0x34D399))
                                        .frame(width: 5.5, height: 5.5)
                                }
                            }
                            Text(verbatim: identity?.email ?? identity?.displayName ?? (identity != nil ? String(appLocalized: "Linked") : String(appLocalized: "Not linked")))
                                .font(.caption)
                                .foregroundStyle(theme.swiftUIMuted)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 8)

                        if busyProvider == provider {
                            TaoGeometricLoader(size: .small)
                        } else if identity != nil {
                            if canUnlink {
                                Button {
                                    Task { await unlink(provider) }
                                } label: {
                                    Text("Unlink")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(theme.swiftUIMuted)
                                        .padding(.horizontal, 12)
                                        .frame(height: 30)
                                        .background(theme.swiftUIBackground, in: Capsule())
                                        .overlay(Capsule().strokeBorder(cardBorder, lineWidth: 0.7))
                                }
                                .buttonStyle(.plain)
                            } else {
                                Text("Primary")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(theme.swiftUIMuted)
                                    .padding(.horizontal, 10)
                                    .frame(height: 26)
                                    .background(theme.swiftUIForeground.opacity(theme.isLight ? 0.05 : 0.06), in: Capsule())
                            }
                        } else {
                            Button {
                                Task { await link(provider) }
                            } label: {
                                Text("Connect")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(theme.swiftUIForeground)
                                    .padding(.horizontal, 13)
                                    .frame(height: 30)
                                    .background(theme.swiftUIBackground, in: Capsule())
                                    .overlay(Capsule().strokeBorder(cardBorder, lineWidth: 0.8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 13)
                }
            }
            .background(cardFill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(cardBorder, lineWidth: 0.6))
            .shadow(color: theme.isLight ? Color.black.opacity(0.035) : .clear, radius: 14, y: 4)
        }
    }

    private var subscriptionSection: some View {
        let ent = app.auth.entitlement
        let statusTitle: LocalizedStringKey = {
            switch ent?.status {
            case "trialing": return "Pro (3-Day Free Trial)"
            case "active": return "TAO Pro"
            case "grace_period": return "Pro (Grace Period)"
            case "expired": return "Subscription Expired"
            default: return "Free Preview"
            }
        }()

        return VStack(alignment: .leading, spacing: 8) {
            accountSectionLabel("Plan & subscription")

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(statusTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.swiftUIForeground)
                    Spacer()
                    HStack(spacing: 5) {
                        Circle()
                            .fill(ent?.isEntitled == true
                                  ? (theme.isLight ? Color(t3Hex: 0x16A34A) : Color(t3Hex: 0x34D399))
                                  : (theme.isLight ? Color(red: 139 / 255, green: 70 / 255, blue: 246 / 255) : Color(red: 161 / 255, green: 95 / 255, blue: 252 / 255)))
                            .frame(width: 5.5, height: 5.5)
                        Text(ent?.isEntitled == true ? "Active" : "Preview")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(theme.swiftUIForeground.opacity(0.84))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(theme.swiftUIBackground, in: Capsule())
                    .overlay(Capsule().strokeBorder(cardBorder, lineWidth: 0.7))
                }

                if let exp = ent?.effectiveExpirationDate {
                    Text("Valid until \(exp.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(theme.swiftUIMuted)
                } else if ent?.trialEligible == true {
                    Text("3-day free trial eligible. Subscription checkout (Apple IAP / Creem / Alipay) will be enabled in the billing release.")
                        .font(.caption)
                        .foregroundStyle(theme.swiftUIMuted)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)
            .background(cardFill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(cardBorder, lineWidth: 0.6))
            .shadow(color: theme.isLight ? Color.black.opacity(0.035) : .clear, radius: 14, y: 4)
        }
    }

    private var activeDevicesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                accountSectionLabel("Active devices")
                Spacer()
                if app.auth.sessions.count > 1 {
                    Button("Sign out others") {
                        Task {
                            statusError = nil
                            do {
                                try await app.auth.logoutAll(keepCurrent: true)
                                statusSuccess = String(appLocalized: "Signed out all other devices.")
                            } catch {
                                statusError = error.localizedDescription
                            }
                        }
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(theme.swiftUIMuted)
                    .padding(.horizontal, 8)
                }
            }

            VStack(spacing: 0) {
                if app.auth.sessions.isEmpty {
                    Text("No active sessions loaded.")
                        .font(.footnote)
                        .foregroundStyle(theme.swiftUIMuted)
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ForEach(Array(app.auth.sessions.enumerated()), id: \.element.id) { idx, s in
                        if idx > 0 {
                            Rectangle()
                                .fill(dividerColor)
                                .frame(height: 0.5)
                                .padding(.leading, 62)
                        }
                        HStack(spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(theme.swiftUIBackground)
                                    .frame(width: 34, height: 34)
                                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(cardBorder, lineWidth: 0.6))
                                Image(systemName: platformSymbol(s.platform))
                                    .font(.system(size: 14, weight: .regular))
                                    .foregroundStyle(theme.swiftUIForeground.opacity(0.78))
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(verbatim: s.deviceName ?? s.platform.uppercased())
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(theme.swiftUIForeground)
                                        .lineLimit(1)
                                    if s.current {
                                        Text("This device")
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(theme.swiftUIMuted)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(theme.swiftUIForeground.opacity(theme.isLight ? 0.055 : 0.075), in: Capsule())
                                    }
                                }
                                Text(verbatim: s.lastUsedDate.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption)
                                    .foregroundStyle(theme.swiftUIMuted)
                            }

                            Spacer(minLength: 8)

                            if !s.current {
                                Button {
                                    Task {
                                        statusError = nil
                                        do { try await app.auth.revokeSession(s.id) }
                                        catch { statusError = error.localizedDescription }
                                    }
                                } label: {
                                    Text("Revoke")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(dangerColor)
                                        .padding(.horizontal, 12)
                                        .frame(height: 28)
                                        .background(theme.swiftUIBackground, in: Capsule())
                                        .overlay(Capsule().strokeBorder(dangerColor.opacity(0.28), lineWidth: 0.7))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)
                    }
                }
            }
            .background(cardFill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(cardBorder, lineWidth: 0.6))
            .shadow(color: theme.isLight ? Color.black.opacity(0.035) : .clear, radius: 14, y: 4)
        }
    }

    private var accountActionsSection: some View {
        VStack(spacing: 12) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                confirmingSignOut = true
            } label: {
                Text("Sign Out")
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(theme.swiftUIForeground)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(cardFill, in: Capsule())
                    .overlay(Capsule().strokeBorder(cardBorder, lineWidth: 0.8))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("account-signout")

            Button {
                deleteConfirmInput = ""
                confirmingDelete = true
            } label: {
                Text("Delete Account")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(dangerColor.opacity(0.86))
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("account-delete")
        }
        .padding(.top, 6)
    }

    // MARK: Link / Unlink Actions

    private func link(_ provider: AuthProviderKind) async {
        statusError = nil
        statusSuccess = nil
        if provider == .emailOTP {
            linkingEmail = true
            return
        }
        busyProvider = provider
        defer { busyProvider = nil }
        do {
            if provider == .apple {
                let nonce = AuthAppleNonce.generate()
                let cred = try await coordinator.performAppleSignIn(nonce: nonce)
                try await app.auth.completeAppleSignIn(
                    identityToken: cred.identityToken,
                    nonce: nonce.raw,
                    displayName: cred.displayName,
                    linkToCurrentAccount: true
                )
            } else {
                let (url, pkce) = try await app.auth.prepareOAuthLink(provider: provider)
                let callbackURL = try await coordinator.performWebOAuthWithPolling(url: url, pkce: pkce, authManager: app.auth)
                try await app.auth.completeOAuthCallback(url: callbackURL, pkce: pkce, linkToCurrentAccount: true)
            }
            try? await app.auth.refreshProfile()
            statusSuccess = String(appLocalized: "\(providerPlainName(provider)) linked successfully.")
        } catch AuthError.cancelled {
            // Cancelled cleanly.
        } catch {
            statusError = error.localizedDescription
        }
    }

    private func unlink(_ provider: AuthProviderKind) async {
        busyProvider = provider
        statusError = nil
        statusSuccess = nil
        defer { busyProvider = nil }
        do {
            try await app.auth.unlinkIdentity(provider)
            statusSuccess = String(appLocalized: "\(providerPlainName(provider)) unlinked.")
        } catch {
            statusError = error.localizedDescription
        }
    }

    private func providerDisplayName(_ provider: AuthProviderKind) -> LocalizedStringKey {
        switch provider {
        case .emailOTP: "Email"
        case .apple: "Apple"
        case .google: "Google"
        case .github: "GitHub"
        }
    }

    private func providerPlainName(_ provider: AuthProviderKind) -> String {
        switch provider {
        case .emailOTP: String(appLocalized: "Email")
        case .apple: "Apple"
        case .google: "Google"
        case .github: "GitHub"
        }
    }

    private func platformSymbol(_ platform: String) -> String {
        switch platform.lowercased() {
        case "ios": "iphone"
        case "mac": "laptopcomputer"
        case "host": "server.rack"
        default: "globe"
        }
    }
}

// MARK: - Exact Official Platform Logos (1:1 with T3 Code / Clerk: Apple Icons.tsx, 4-color Google G, GitHub Octocat)

struct AuthProviderGlyph: View {
    let provider: AuthProviderKind
    var size: CGFloat = 17
    var tintOverride: Color? = nil
    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    var body: some View {
        let fg = tintOverride ?? (theme.isLight ? Color(t3Hex: 0x27272A) : Color(t3Hex: 0xF5F5F5))
        Group {
            switch provider {
            case .emailOTP:
                Image(systemName: "envelope")
                    .font(.system(size: size * 0.88, weight: .medium))
                    .foregroundStyle(fg)
            case .apple:
                IOSAuthVectorShape(path: IOSOfficialLogoPaths.apple, viewBox: CGRect(x: 0, y: 0, width: 24, height: 24))
                    .fill(fg)
            case .google:
                ZStack {
                    IOSAuthVectorShape(path: IOSOfficialLogoPaths.googleRed, viewBox: CGRect(x: 0, y: 0, width: 24, height: 24))
                        .fill(Color(t3Hex: 0xEA4335))
                    IOSAuthVectorShape(path: IOSOfficialLogoPaths.googleBlue, viewBox: CGRect(x: 0, y: 0, width: 24, height: 24))
                        .fill(Color(t3Hex: 0x4285F4))
                    IOSAuthVectorShape(path: IOSOfficialLogoPaths.googleYellow, viewBox: CGRect(x: 0, y: 0, width: 24, height: 24))
                        .fill(Color(t3Hex: 0xFBBC05))
                    IOSAuthVectorShape(path: IOSOfficialLogoPaths.googleGreen, viewBox: CGRect(x: 0, y: 0, width: 24, height: 24))
                        .fill(Color(t3Hex: 0x34A853))
                }
            case .github:
                IOSAuthVectorShape(path: IOSOfficialLogoPaths.github, viewBox: CGRect(x: 0, y: 0, width: 24, height: 24))
                    .fill(fg)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        // A logo is never mirrored in a right-to-left language (SwiftUI mirrors drawn paths).
        .keepsLeftToRight()
    }
}

private enum IOSOfficialLogoPaths {
    // Exact Simple Icons CC0 Apple mark copied verbatim from reference/t3code/apps/web/src/components/Icons.tsx:43.
    static let apple = "M12.152 6.896c-.948 0-2.415-1.078-3.96-1.04-2.04.027-3.91 1.183-4.961 3.014-2.117 3.675-.546 9.103 1.519 12.09 1.013 1.454 2.208 3.09 3.792 3.039 1.52-.065 2.09-.987 3.935-.987 1.831 0 2.35.987 3.96.948 1.637-.026 2.676-1.48 3.676-2.948 1.156-1.688 1.636-3.325 1.662-3.415-.039-.013-3.182-1.221-3.22-4.857-.026-3.04 2.48-4.494 2.597-4.559-1.429-2.09-3.623-2.324-4.39-2.376-2-.156-3.675 1.09-4.61 1.09zM15.53 3.83c.843-1.012 1.4-2.427 1.245-3.83-1.207.052-2.662.805-3.532 1.818-.78.896-1.454 2.338-1.273 3.714 1.338.104 2.715-.688 3.559-1.701z"

    // Exact official 4-color Google "G" mark (identical to Clerk's Google social button icon, viewBox 0 0 24 24).
    static let googleRed = "M12 4.75c1.77 0 3.35.61 4.6 1.8l3.42-3.42C17.95 1.19 15.24 0 12 0 7.31 0 3.26 2.69 1.28 6.61l3.99 3.1C6.22 6.86 8.87 4.75 12 4.75z"
    static let googleBlue = "M23.49 12.27c0-.79-.07-1.54-.19-2.27H12v4.51h6.47c-.29 1.48-1.14 2.73-2.4 3.58v3h3.86c2.26-2.09 3.56-5.17 3.56-8.82z"
    static let googleYellow = "M5.27 14.29c-.25-.72-.38-1.49-.38-2.29s.14-1.57.38-2.29V6.61H1.28C.47 8.24 0 10.06 0 12s.47 3.76 1.28 5.39l3.99-3.1z"
    static let googleGreen = "M12 24c3.24 0 5.95-1.08 7.93-2.91l-3.86-3c-1.08.72-2.45 1.16-4.07 1.16-3.13 0-5.78-2.11-6.73-4.96H1.28v3.1C3.26 21.31 7.31 24 12 24z"

    // Exact official GitHub Invertocat mark (identical to Clerk's GitHub social button icon, viewBox 0 0 24 24).
    static let github = "M12 .297c-6.63 0-12 5.373-12 12 0 5.303 3.438 9.8 8.205 11.385.6.113.82-.258.82-.577 0-.285-.01-1.04-.015-2.04-3.338.724-4.042-1.61-4.042-1.61C4.422 18.07 3.633 17.7 3.633 17.7c-1.087-.744.084-.729.084-.729 1.205.084 1.838 1.236 1.838 1.236 1.07 1.835 2.809 1.305 3.495.998.108-.776.417-1.305.76-1.605-2.665-.3-5.466-1.332-5.466-5.93 0-1.31.465-2.38 1.235-3.22-.135-.303-.54-1.523.105-3.176 0 0 1.005-.322 3.3 1.23.96-.267 1.98-.399 3-.405 1.02.006 2.04.138 3 .405 2.28-1.552 3.285-1.23 3.285-1.23.645 1.653.24 2.873.12 3.176.765.84 1.23 1.91 1.23 3.22 0 4.61-2.805 5.625-5.475 5.92.42.36.81 1.096.81 2.22 0 1.606-.015 2.896-.015 3.286 0 .315.21.69.825.57C20.565 22.092 24 17.592 24 12.297c0-6.627-5.373-12-12-12z"
}

private struct IOSAuthVectorShape: Shape {
    let path: String
    let viewBox: CGRect

    func path(in rect: CGRect) -> Path {
        let raw = IOSAuthSVGParser.parse(path)
        let scale = min(rect.width / viewBox.width, rect.height / viewBox.height)
        let rw = viewBox.width * scale
        let rh = viewBox.height * scale
        let tx = rect.minX + (rect.width - rw) / 2 - viewBox.minX * scale
        let ty = rect.minY + (rect.height - rh) / 2 - viewBox.minY * scale
        var t = CGAffineTransform(translationX: tx, y: ty)
        t = t.scaledBy(x: scale, y: scale)
        return raw.applying(t)
    }
}

private enum IOSAuthSVGParser {
    private static let cache = NSCache<NSString, Box>()
    private final class Box: NSObject {
        let cgPath: CGPath
        init(_ p: CGPath) { cgPath = p }
    }

    static func parse(_ d: String) -> Path {
        let key = d as NSString
        if let hit = cache.object(forKey: key) { return Path(hit.cgPath) }
        let cg = CGMutablePath()
        let bytes = Array(d.utf8)
        let n = bytes.count
        var i = 0

        func skipSep() {
            while i < n && (bytes[i] == 32 || bytes[i] == 9 || bytes[i] == 10 || bytes[i] == 13 || bytes[i] == 44) {
                i += 1
            }
        }
        func isCmd(_ b: UInt8) -> Bool { (b >= 65 && b <= 90) || (b >= 97 && b <= 122) }
        func readNum() -> CGFloat? {
            skipSep()
            guard i < n else { return nil }
            let start = i
            if bytes[i] == 43 || bytes[i] == 45 { i += 1 }
            var hasDot = false
            var hasDigit = false
            while i < n {
                let c = bytes[i]
                if c >= 48 && c <= 57 { hasDigit = true; i += 1 }
                else if c == 46 && !hasDot { hasDot = true; i += 1 }
                else { break }
            }
            guard hasDigit else { i = start; return nil }
            return Double(String(decoding: bytes[start..<i], as: UTF8.self)).map { CGFloat($0) }
        }

        var cur = CGPoint.zero
        var startPt = CGPoint.zero
        var lastCtrl = CGPoint.zero
        var prevCmd: UInt8 = 0
        var cmd: UInt8 = 0

        while i < n {
            skipSep()
            guard i < n else { break }
            if isCmd(bytes[i]) { cmd = bytes[i]; i += 1 } else if cmd == 0 { break }
            switch cmd {
            case 77, 109:
                guard let x = readNum(), let y = readNum() else { cmd = 0; continue }
                let pt = cmd == 109 ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                cg.move(to: pt); cur = pt; startPt = pt; lastCtrl = pt; prevCmd = cmd
                cmd = (cmd == 109) ? 108 : 76
            case 76, 108:
                guard let x = readNum(), let y = readNum() else { cmd = 0; continue }
                let pt = cmd == 108 ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                cg.addLine(to: pt); cur = pt; lastCtrl = pt; prevCmd = cmd
            case 72, 104:
                guard let x = readNum() else { cmd = 0; continue }
                let pt = CGPoint(x: cmd == 104 ? cur.x + x : x, y: cur.y)
                cg.addLine(to: pt); cur = pt; lastCtrl = pt; prevCmd = cmd
            case 86, 118:
                guard let y = readNum() else { cmd = 0; continue }
                let pt = CGPoint(x: cur.x, y: cmd == 118 ? cur.y + y : y)
                cg.addLine(to: pt); cur = pt; lastCtrl = pt; prevCmd = cmd
            case 67, 99:
                guard let x1 = readNum(), let y1 = readNum(),
                      let x2 = readNum(), let y2 = readNum(),
                      let x = readNum(), let y = readNum() else { cmd = 0; continue }
                let rel = cmd == 99
                let c1 = rel ? CGPoint(x: cur.x + x1, y: cur.y + y1) : CGPoint(x: x1, y: y1)
                let c2 = rel ? CGPoint(x: cur.x + x2, y: cur.y + y2) : CGPoint(x: x2, y: y2)
                let end = rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                cg.addCurve(to: end, control1: c1, control2: c2)
                cur = end; lastCtrl = c2; prevCmd = cmd
            case 83, 115:
                guard let x2 = readNum(), let y2 = readNum(),
                      let x = readNum(), let y = readNum() else { cmd = 0; continue }
                let rel = cmd == 115
                let wasCubic = prevCmd == 67 || prevCmd == 99 || prevCmd == 83 || prevCmd == 115
                let c1 = wasCubic ? CGPoint(x: 2 * cur.x - lastCtrl.x, y: 2 * cur.y - lastCtrl.y) : cur
                let c2 = rel ? CGPoint(x: cur.x + x2, y: cur.y + y2) : CGPoint(x: x2, y: y2)
                let end = rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                cg.addCurve(to: end, control1: c1, control2: c2)
                cur = end; lastCtrl = c2; prevCmd = cmd
            case 90, 122:
                cg.closeSubpath(); cur = startPt; lastCtrl = startPt; prevCmd = cmd; cmd = 0
            default:
                cmd = 0
            }
        }
        let immutable = cg.copy() ?? cg
        cache.setObject(Box(immutable), forKey: key)
        return Path(immutable)
    }
}
