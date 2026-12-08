import AppKit
import SwiftUI
import VibeTransport

// MARK: - T3 Code / Clerk Visual Tokens (mirrors reference/t3code index.css + clerkAppearance.ts + clerk-theme.json)

struct T3AuthPalette {
    let isDark: Bool
    let card: Color
    let rail: Color
    let input: Color
    let control: Color
    let controlHover: Color
    let tile: Color
    let border: Color
    let inputBorder: Color
    let foreground: Color
    let mutedForeground: Color
    let primary: Color
    let primaryHover: Color
    let link: Color
    let danger: Color
    let dangerSurface: Color
    let success: Color
    let successSurface: Color

    static func forScheme(_ scheme: ColorScheme) -> T3AuthPalette {
        if scheme == .dark {
            return T3AuthPalette(
                isDark: true,
                card: Color(hex: 0x0F0F11),
                rail: Color(hex: 0x0A0A0C),
                input: Color(hex: 0x141417),
                control: Color.white.opacity(0.035),
                controlHover: Color.white.opacity(0.065),
                tile: Color.white.opacity(0.04),
                border: Color.white.opacity(0.085),
                inputBorder: Color.white.opacity(0.12),
                foreground: Color(hex: 0xF5F5F5),
                mutedForeground: Color(hex: 0x9CA3AF),
                primary: Color(hex: 0x346BF1),
                primaryHover: Color(hex: 0x2B5CD9),
                link: Color(hex: 0x60A5FA),
                danger: Color(hex: 0xFF6467),
                dangerSurface: Color(hex: 0xEF4444).opacity(0.14),
                success: Color(hex: 0x34D399),
                successSurface: Color(hex: 0x10B981).opacity(0.14)
            )
        }
        return T3AuthPalette(
            isDark: false,
            card: Color(hex: 0xFFFFFF),
            rail: Color(hex: 0xFAFAFA),
            input: Color(hex: 0xFFFFFF),
            control: Color(hex: 0xFFFFFF),
            controlHover: Color(hex: 0xF4F4F5),
            tile: Color(hex: 0xFAFAFA),
            border: Color(hex: 0xE4E4E7),
            inputBorder: Color(hex: 0xD4D4D8),
            foreground: Color(hex: 0x18181B),
            mutedForeground: Color(hex: 0x71717A),
            primary: Color(hex: 0x1B4ED8),
            primaryHover: Color(hex: 0x1E40AF),
            link: Color(hex: 0x1B4ED8),
            danger: Color(hex: 0xC10007),
            dangerSurface: Color(hex: 0xEF4444).opacity(0.08),
            success: Color(hex: 0x059669),
            successSurface: Color(hex: 0x10B981).opacity(0.10)
        )
    }
}

// MARK: - Cached User Avatar View (macOS)

struct MacUserAvatarView: View {
    let user: AuthUser
    var size: CGFloat = 28

    @Environment(\.colorScheme) private var colorScheme
    @State private var image: NSImage?

    var body: some View {
        let palette = T3AuthPalette.forScheme(colorScheme)
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            } else {
                Circle()
                    .fill(palette.primary.opacity(palette.isDark ? 0.22 : 0.12))
                Text(verbatim: user.initials)
                    .font(.system(size: max(9, size * 0.4), weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.isDark ? Color(hex: 0x93C5FD) : palette.primary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(
            Circle().strokeBorder(palette.border, lineWidth: 0.75)
        )
        .task(id: user.avatarUrl) {
            guard let urlStr = user.avatarUrl, !urlStr.isEmpty else {
                image = nil
                return
            }
            if let data = await AuthAvatarCache.shared.data(for: urlStr),
               let decoded = NSImage(data: data) {
                image = decoded
            }
        }
    }
}

// MARK: - Sign In / Link Email Sheet (1:1 T3 Code / Clerk Appearance)

struct MacAuthSheet: View {
    @Bindable var model: WorkbenchModel
    var linkEmailOnly: Bool = false
    var onSuccess: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var emailFocused: Bool
    @FocusState private var otpFocused: Bool

    @State private var email = ""
    @State private var code = ""
    @State private var otpSent = false
    @State private var resendCountdown = 0
    @State private var working = false
    @State private var awaitingBrowserProvider: AuthProviderKind?
    @State private var errorMessage: String?
    @State private var infoMessage: String?

    private var coordinator: MacAuthCoordinator { MacAuthCoordinator.shared }

    var body: some View {
        let palette = T3AuthPalette.forScheme(colorScheme)

        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 20) {
                // Header: left-aligned matching `clerkAppearance.elements.header: "items-start text-start"`
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 10) {
                        Image("TaoHorizontal")
                            .renderingMode(.original)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(height: 28)
                            .accessibilityLabel("TAO")

                        VStack(alignment: .leading, spacing: 4) {
                            Text(headerTitle)
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(palette.foreground)
                            Text(headerSubtitle)
                                .font(.system(size: 13))
                                .foregroundStyle(palette.mutedForeground)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    Spacer(minLength: 8)

                    Button {
                        coordinator.cancelActiveOAuth()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.mutedForeground)
                            .frame(width: 26, height: 26)
                            .background(palette.control, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .t3Tooltip("Close", shortcut: "Esc")
                    .t3Cursor(.pointingHand)
                }

                // Inline status / error banners (always visible near top)
                if let errorMessage {
                    T3AuthBanner(text: errorMessage, style: .error, palette: palette) {
                        self.errorMessage = nil
                    }
                }
                if let infoMessage {
                    T3AuthBanner(text: infoMessage, style: .success, palette: palette) {
                        self.infoMessage = nil
                    }
                }

                if !otpSent {
                    if !linkEmailOnly {
                        // Clerk / T3 Code signature horizontal OAuth provider row
                        VStack(spacing: 10) {
                            HStack(spacing: 8) {
                                T3SocialAuthButton(
                                    provider: .apple,
                                    label: "Apple",
                                    palette: palette,
                                    disabled: working
                                ) {
                                    Task { await runAppleSignIn() }
                                }
                                T3SocialAuthButton(
                                    provider: .google,
                                    label: "Google",
                                    palette: palette,
                                    disabled: working
                                ) {
                                    Task { await runOAuth(.google) }
                                }
                                T3SocialAuthButton(
                                    provider: .github,
                                    label: "GitHub",
                                    palette: palette,
                                    disabled: working
                                ) {
                                    Task { await runOAuth(.github) }
                                }
                            }

                            if let waiting = awaitingBrowserProvider {
                                browserWaitingStrip(provider: waiting, palette: palette)
                            }
                        }

                        // Centered "or" hairline divider (exact Clerk style)
                        HStack(spacing: 12) {
                            Rectangle().fill(palette.border).frame(height: 1)
                            Text("or")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(palette.mutedForeground)
                            Rectangle().fill(palette.border).frame(height: 1)
                        }
                    }

                    // Email Address + Continue (exact Clerk form field + primary button)
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Email address")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(palette.foreground)

                            TextField("", text: $email, prompt: Text("Enter your email address").foregroundStyle(palette.mutedForeground.opacity(0.75)))
                                .textFieldStyle(.plain)
                                .font(.system(size: 13.5))
                                .foregroundStyle(palette.foreground)
                                .focused($emailFocused)
                                .disabled(working)
                                .padding(.horizontal, 12)
                                .frame(height: 38)
                                .background(palette.input, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(emailFocused ? palette.primary : palette.inputBorder, lineWidth: emailFocused ? 1.5 : 1)
                                )
                                .t3IBeamCursor()
                                .onSubmit {
                                    if canSendEmail && !working {
                                        Task { await sendOTP() }
                                    }
                                }
                        }

                        T3PrimaryAuthButton(
                            title: "Continue",
                            isLoading: working && awaitingBrowserProvider == nil,
                            disabled: !canSendEmail || working,
                            palette: palette
                        ) {
                            Task { await sendOTP() }
                        }
                    }
                } else {
                    // Step 2: Clerk-style 6-digit OTP verification
                    VStack(alignment: .leading, spacing: 16) {
                        // Email pill with edit action
                        HStack(spacing: 8) {
                            Text(verbatim: email.trimmingCharacters(in: .whitespacesAndNewlines))
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(palette.foreground)
                                .lineLimit(1)
                            Button {
                                otpSent = false
                                code = ""
                                errorMessage = nil
                                infoMessage = nil
                                DispatchQueue.main.async { emailFocused = true }
                            } label: {
                                Image(systemName: "pencil")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(palette.link)
                            }
                            .buttonStyle(.plain)
                            .t3Tooltip("Change email")
                            .t3Cursor(.pointingHand)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(palette.tile, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(palette.border, lineWidth: 1)
                        )

                        // 6 segmented monospace code cells
                        MacSegmentedOTPField(
                            code: $code,
                            isFocused: $otpFocused,
                            disabled: working,
                            palette: palette
                        ) {
                            if code.count == 6 && !working {
                                Task { await verifyOTP() }
                            }
                        }

                        // Resend row
                        HStack(spacing: 4) {
                            Text("Didn't receive a code?")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.mutedForeground)
                            if resendCountdown > 0 {
                                Text("Resend (\(resendCountdown)s)")
                                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                                    .foregroundStyle(palette.mutedForeground)
                            } else {
                                Button("Resend") {
                                    Task { await sendOTP() }
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(palette.link)
                                .disabled(working)
                                .t3Cursor(.pointingHand)
                            }
                            Spacer()
                        }

                        T3PrimaryAuthButton(
                            title: linkEmailOnly ? "Verify & Link" : "Continue",
                            isLoading: working,
                            disabled: code.count != 6 || working,
                            palette: palette
                        ) {
                            Task { await verifyOTP() }
                        }
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 26)
            .padding(.bottom, 22)

            Rectangle().fill(palette.border).frame(height: 1)

            // Clerk-style quiet footer (`clerkAppearance.elements.footer: "bg-transparent bg-none"`)
            HStack(spacing: 6) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 10.5, weight: .medium))
                Text("Secured by TAO")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(palette.mutedForeground.opacity(0.8))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(palette.rail.opacity(0.6))
        }
        .frame(width: 400)
        .background(palette.card)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 1)
        )
        .task {
            await model.auth.loadProviders()
            if linkEmailOnly { emailFocused = true }
        }
        .task(id: resendCountdown) {
            guard resendCountdown > 0 else { return }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if resendCountdown > 0 { resendCountdown -= 1 }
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

    private func browserWaitingStrip(provider: AuthProviderKind, palette: T3AuthPalette) -> some View {
        HStack(spacing: 8) {
            TaoGeometricLoader(size: .small)
            Text("Continue with \(providerDisplayTitle(provider)) in your browser tab…")
                .font(.system(size: 12))
                .foregroundStyle(palette.mutedForeground)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("Cancel") {
                coordinator.cancelActiveOAuth()
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(palette.link)
            .t3Cursor(.pointingHand)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(palette.tile, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.border, lineWidth: 1))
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
            let res = try await model.auth.startEmailOTP(email: email, linkToCurrentAccount: linkEmailOnly)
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
            try await model.auth.verifyEmailOTP(email: email, code: code, linkToCurrentAccount: linkEmailOnly)
            await model.syncThisMacHostWithAccount()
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
            try await model.auth.completeAppleSignIn(
                identityToken: cred.identityToken,
                nonce: nonce.raw,
                displayName: cred.displayName,
                linkToCurrentAccount: false
            )
            await model.syncThisMacHostWithAccount()
            dismiss()
        } catch AuthError.cancelled {
            // Cancelled cleanly.
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runOAuth(_ provider: AuthProviderKind) async {
        working = true
        awaitingBrowserProvider = provider
        errorMessage = nil
        defer {
            working = false
            awaitingBrowserProvider = nil
        }
        do {
            let (cb, pkce) = try await coordinator.performBrowserOAuth(authManager: model.auth) { redirectURI in
                try await model.auth.prepareOAuthLoginAsync(provider: provider, redirectURI: redirectURI)
            }
            try await model.auth.completeOAuthCallback(url: cb, pkce: pkce, linkToCurrentAccount: false)
            await model.syncThisMacHostWithAccount()
            dismiss()
        } catch AuthError.cancelled {
            // Cancelled cleanly.
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func providerDisplayTitle(_ provider: AuthProviderKind) -> String {
        switch provider {
        case .emailOTP: String(appLocalized: "Email")
        case .apple: "Apple"
        case .google: "Google"
        case .github: "GitHub"
        }
    }
}

// MARK: - Modal Sheet Wrapper for Workbench Sidebar Footer (T3 Code / Clerk 2-Column UserProfile)

struct MacAccountSheet: View {
    @Bindable var model: WorkbenchModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = T3AuthPalette.forScheme(colorScheme)
        ZStack(alignment: .topTrailing) {
            MacAccountPane(
                model: model,
                embeddedInDashboard: false,
                onRequestSignIn: {
                    dismiss()
                    model.openWelcomeSignIn()
                },
                onClose: { dismiss() }
            )

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.mutedForeground)
                    .frame(width: 26, height: 26)
                    .background(palette.control, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .padding(.top, 14)
            .padding(.trailing, 14)
            .t3Tooltip("Close", shortcut: "Esc")
            .t3Cursor(.pointingHand)
        }
        .frame(width: 720, height: 560)
        .background(palette.card)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 1)
        )
    }
}

// MARK: - Reusable Account Settings Pane (ClerkUserProfilePage layout — Workbench Sheet & Dashboard Window)

struct MacAccountPane: View {
    private enum AccountTab: String, CaseIterable, Identifiable {
        case profile
        case security
        case subscription
        case computers

        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .profile: "Profile"
            case .security: "Security"
            case .subscription: "Subscription"
            case .computers: "Computers"
            }
        }

        var symbol: String {
            switch self {
            case .profile: "person.crop.circle"
            case .security: "shield"
            case .subscription: "creditcard"
            case .computers: "desktopcomputer"
            }
        }
    }

    @Bindable var model: WorkbenchModel
    var embeddedInDashboard: Bool = true
    var onRequestSignIn: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedTab: AccountTab = .profile
    @State private var linkingEmail = false
    private var coordinator: MacAuthCoordinator { MacAuthCoordinator.shared }
    @State private var editingName = false
    @State private var draftName = ""
    @State private var confirmingSignOut = false
    @State private var confirmingDelete = false
    @State private var deleteConfirmInput = ""
    @State private var statusError: String?
    @State private var statusSuccess: String?
    @State private var busyProvider: AuthProviderKind?
    @State private var refreshing = false
    @State private var copiedId = false

    var body: some View {
        let palette = T3AuthPalette.forScheme(colorScheme)

        Group {
            if model.auth.isSignedIn, let user = model.auth.user {
                HStack(spacing: 0) {
                    leftNavRail(palette: palette)
                    Rectangle().fill(palette.border).frame(width: 1)
                    rightContentPane(user: user, palette: palette)
                }
            } else {
                signedOutPane(palette: palette)
            }
        }
        .background(palette.card)
        .task {
            await refreshAll()
        }
        .sheet(isPresented: $linkingEmail) {
            MacAuthSheet(model: model, linkEmailOnly: true) {
                statusError = nil
                statusSuccess = String(appLocalized: "Email linked successfully.")
            }
        }
        .alert("Edit display name", isPresented: $editingName) {
            TextField("Display name", text: $draftName)
            Button("Save") {
                let next = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !next.isEmpty else { return }
                Task {
                    statusError = nil
                    do {
                        try await model.auth.updateDisplayName(next)
                        statusSuccess = String(appLocalized: "Display name updated.")
                    } catch {
                        statusError = error.localizedDescription
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Sign out of TAO?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) {
                Task {
                    await model.auth.logout()
                    onClose?()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your locally paired computers and local host stay untouched.")
        }
        .alert("Delete account permanently?", isPresented: $confirmingDelete) {
            TextField("Type DELETE to confirm", text: $deleteConfirmInput)
            Button("Delete Account", role: .destructive) {
                guard deleteConfirmInput.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "DELETE" else {
                    statusError = String(appLocalized: "Type DELETE to confirm account deletion.")
                    return
                }
                Task {
                    do {
                        try await model.auth.deleteAccount()
                        deleteConfirmInput = ""
                        onClose?()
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

    // MARK: Left Navigation Rail (Clerk UserProfile style)

    private func leftNavRail(palette: T3AuthPalette) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Image("TaoHorizontal")
                    .renderingMode(.original)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(height: 20)
                    .padding(.bottom, 8)
                    .accessibilityLabel("TAO")
                Text("Account")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(palette.foreground)
                Text("Manage your account info.")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.mutedForeground)
            }
            .padding(.horizontal, 16)
            .padding(.top, 20)
            .padding(.bottom, 16)

            VStack(spacing: 2) {
                ForEach(AccountTab.allCases) { tab in
                    let active = selectedTab == tab
                    Button {
                        selectedTab = tab
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: tab.symbol)
                                .font(.system(size: 13, weight: active ? .semibold : .regular))
                                .foregroundStyle(active ? palette.foreground : palette.mutedForeground)
                                .frame(width: 16)
                            Text(tab.title)
                                .font(.system(size: 13, weight: active ? .medium : .regular))
                                .foregroundStyle(active ? palette.foreground : palette.mutedForeground)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(active ? palette.controlHover : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .t3Cursor(.pointingHand)
                }
            }
            .padding(.horizontal, 10)

            Spacer()

            Rectangle().fill(palette.border).frame(height: 1)

            Button {
                confirmingSignOut = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "rectangle.portrait.and.arrow.right")
                        .font(.system(size: 12.5))
                    Text("Sign Out")
                        .font(.system(size: 13, weight: .medium))
                    Spacer()
                }
                .foregroundStyle(palette.mutedForeground)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .t3Cursor(.pointingHand)
        }
        .frame(width: 192)
        .frame(maxHeight: .infinity)
        .background(palette.rail)
    }

    // MARK: Right Content Area (`ClerkUserProfilePage`)

    private func rightContentPane(user: AuthUser, palette: T3AuthPalette) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Always-visible top feedback banners (error / success / awaiting browser)
                if statusError != nil || statusSuccess != nil || (busyProvider == .google || busyProvider == .github) {
                    VStack(spacing: 8) {
                        if let statusError {
                            T3AuthBanner(text: statusError, style: .error, palette: palette) {
                                self.statusError = nil
                            }
                        }
                        if let statusSuccess {
                            T3AuthBanner(text: statusSuccess, style: .success, palette: palette) {
                                self.statusSuccess = nil
                            }
                        }
                        if let waiting = busyProvider, waiting == .google || waiting == .github {
                            HStack(spacing: 8) {
                                TaoGeometricLoader(size: .small)
                                Text("Continue with \(providerPlainName(waiting)) in your browser tab…")
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.mutedForeground)
                                Spacer()
                                Button("Cancel") {
                                    coordinator.cancelActiveOAuth()
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(palette.link)
                                .t3Cursor(.pointingHand)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(palette.tile, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.border, lineWidth: 1))
                        }
                    }
                    .padding(.bottom, 16)
                }

                switch selectedTab {
                case .profile:
                    profileTab(user: user, palette: palette)
                case .security:
                    securityTab(palette: palette)
                case .subscription:
                    subscriptionTab(palette: palette)
                case .computers:
                    computersTab(palette: palette)
                }
            }
            .padding(.horizontal, 26)
            .padding(.top, 22)
            .padding(.bottom, 26)
            .padding(.trailing, embeddedInDashboard ? 0 : 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.card)
    }

    // MARK: Tab 1 — Profile & Connected Accounts

    private func profileTab(user: AuthUser, palette: T3AuthPalette) -> some View {
        let linked = Dictionary(model.auth.identities.map { ($0.provider, $0) }, uniquingKeysWith: { first, _ in first })
        let canUnlink = model.auth.identities.count > 1

        return VStack(alignment: .leading, spacing: 0) {
            clerkPageHeader(
                title: "Profile details",
                description: "Your TAO identity, avatar, and linked sign-in providers.",
                palette: palette
            )

            // User Identity Row
            clerkSectionDivider(palette: palette)
            HStack(spacing: 14) {
                MacUserAvatarView(user: user, size: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: user.primaryLabel)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(palette.foreground)
                    if let email = user.email {
                        Text(verbatim: email)
                            .font(.system(size: 12))
                            .foregroundStyle(palette.mutedForeground)
                    }
                    HStack(spacing: 6) {
                        Text(verbatim: "ID: \(user.id.prefix(12))…")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(palette.mutedForeground.opacity(0.85))
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(user.id, forType: .string)
                            copiedId = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedId = false }
                        } label: {
                            Image(systemName: copiedId ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 10.5))
                                .foregroundStyle(copiedId ? palette.success : palette.mutedForeground)
                        }
                        .buttonStyle(.plain)
                        .t3Tooltip("Copy Account ID")
                        .t3Cursor(.pointingHand)
                    }
                }
                Spacer(minLength: 8)
                T3OutlineButton(title: "Update profile", palette: palette) {
                    draftName = user.displayName ?? ""
                    editingName = true
                }
            }
            .padding(.vertical, 16)

            // Connected Accounts Header
            clerkSectionDivider(palette: palette)
            VStack(alignment: .leading, spacing: 2) {
                Text("Connected accounts")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.foreground)
                Text("Link multiple sign-in methods to access the same TAO account from any device.")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.mutedForeground)
            }
            .padding(.top, 16)
            .padding(.bottom, 10)

            ForEach(Array(AuthProviderKind.allCases.enumerated()), id: \.element.id) { idx, provider in
                if idx > 0 { clerkSectionDivider(palette: palette) }
                let identity = linked[provider]
                clerkProfileRow(palette: palette, icon: {
                    MacAuthProviderGlyph(provider: provider, size: 15)
                }) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(providerName(provider))
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(palette.foreground)
                                if identity != nil {
                                    Text("Connected")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(palette.success)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(palette.successSurface, in: Capsule())
                                }
                            }
                            Text(verbatim: identity?.email ?? identity?.displayName ?? (identity != nil ? String(appLocalized: "Linked") : String(appLocalized: "Not linked")))
                                .font(.system(size: 12))
                                .foregroundStyle(palette.mutedForeground)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        if busyProvider == provider {
                            TaoGeometricLoader(size: .small)
                        } else if identity != nil {
                            if canUnlink {
                                T3OutlineButton(title: "Unlink", destructive: true, palette: palette) {
                                    Task { await unlink(provider) }
                                }
                            } else {
                                Text("Primary")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(palette.mutedForeground)
                            }
                        } else {
                            T3OutlineButton(title: "Connect", palette: palette) {
                                Task { await link(provider) }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Tab 2 — Security & Active Devices

    private func securityTab(palette: T3AuthPalette) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            clerkPageHeader(
                title: "Security & devices",
                description: "Active sessions signed in to your TAO account.",
                palette: palette
            )

            clerkSectionDivider(palette: palette)

            if model.auth.sessions.isEmpty {
                Text("No active sessions loaded.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.mutedForeground)
                    .padding(.vertical, 18)
            } else {
                ForEach(Array(model.auth.sessions.enumerated()), id: \.element.id) { idx, s in
                    if idx > 0 { clerkSectionDivider(palette: palette) }
                    clerkProfileRow(palette: palette, icon: {
                        Image(systemName: platformSymbol(s.platform))
                            .font(.system(size: 14))
                            .foregroundStyle(palette.mutedForeground)
                    }) {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(verbatim: s.deviceName ?? s.platform.uppercased())
                                        .font(.system(size: 13.5, weight: .medium))
                                        .foregroundStyle(palette.foreground)
                                    if s.current {
                                        Text("This device")
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundStyle(palette.success)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1.5)
                                            .background(palette.successSurface, in: Capsule())
                                    }
                                }
                                Text(verbatim: s.lastUsedDate.formatted(date: .abbreviated, time: .shortened))
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.mutedForeground)
                            }
                            Spacer(minLength: 8)
                            if !s.current {
                                T3OutlineButton(title: "Revoke", destructive: true, palette: palette) {
                                    Task {
                                        statusError = nil
                                        do { try await model.auth.revokeSession(s.id) }
                                        catch { statusError = error.localizedDescription }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            if model.auth.sessions.count > 1 {
                clerkSectionDivider(palette: palette)
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sign out other devices")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(palette.foreground)
                        Text("Revoke every session except this Mac.")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.mutedForeground)
                    }
                    Spacer()
                    T3OutlineButton(title: "Sign out others", destructive: true, palette: palette) {
                        Task {
                            statusError = nil
                            do {
                                try await model.auth.logoutAll(keepCurrent: true)
                                statusSuccess = String(appLocalized: "Signed out all other devices.")
                            } catch {
                                statusError = error.localizedDescription
                            }
                        }
                    }
                }
                .padding(.vertical, 16)
            }

            // Danger Zone: Account Deletion
            clerkSectionDivider(palette: palette)
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Delete account")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.danger)
                    Text("Permanently remove your TAO account, linked sign-in methods, and active sessions.")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.mutedForeground)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 10)
                T3OutlineButton(title: "Delete account", destructive: true, palette: palette) {
                    deleteConfirmInput = ""
                    confirmingDelete = true
                }
            }
            .padding(.vertical, 16)
        }
    }

    // MARK: Tab 3 — Plan & Subscription

    private func subscriptionTab(palette: T3AuthPalette) -> some View {
        let ent = model.auth.entitlement
        let statusText: LocalizedStringKey = {
            switch ent?.status {
            case "trialing": return "Pro (3-Day Free Trial)"
            case "active": return "TAO Pro"
            case "grace_period": return "Pro (Grace Period)"
            case "expired": return "Subscription Expired"
            default: return "Free Preview"
            }
        }()

        return VStack(alignment: .leading, spacing: 0) {
            clerkPageHeader(
                title: "Plan & subscription",
                description: "Your current plan and cross-platform entitlement status.",
                palette: palette
            )

            clerkSectionDivider(palette: palette)
            clerkProfileRow(palette: palette, icon: {
                Image(systemName: "crown")
                    .font(.system(size: 14))
                    .foregroundStyle(ent?.isEntitled == true ? palette.success : palette.link)
            }) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(statusText)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.foreground)
                        Text(ent?.isEntitled == true ? "Active" : "Preview")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(ent?.isEntitled == true ? palette.success : palette.link)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background((ent?.isEntitled == true ? palette.successSurface : palette.primary.opacity(0.14)), in: Capsule())
                    }
                    if let exp = ent?.effectiveExpirationDate {
                        Text("Valid until \(exp.formatted(date: .abbreviated, time: .shortened))")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.mutedForeground)
                    } else if ent?.trialEligible == true {
                        Text("Eligible for the 3-day free trial. Subscription checkout (Creem / Apple IAP / Alipay) will plug in here in the billing phase.")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.mutedForeground)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    // MARK: Tab 4 — Linked Computers (modeled on T3ConnectUserProfilePage.tsx)

    private func computersTab(palette: T3AuthPalette) -> some View {
        let canSyncThisMac = HostModel.shared.isRunning || model.thisMac != nil
        return VStack(alignment: .leading, spacing: 0) {
            clerkPageHeader(
                title: "Computers",
                description: "Computers linked to your TAO account. After your first phone pairs via QR code, new devices signed into your account connect automatically.",
                palette: palette,
                extraAction: canSyncThisMac ? {
                    T3OutlineButton(title: "Sync This Mac", palette: palette) {
                        Task {
                            await model.syncThisMacHostWithAccount()
                            statusSuccess = String(appLocalized: "This Mac synced with your account.")
                        }
                    }
                } : nil
            )

            clerkSectionDivider(palette: palette)

            if model.auth.hosts.isEmpty {
                VStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(palette.tile)
                            .frame(width: 40, height: 40)
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.border, lineWidth: 1))
                        Image(systemName: "desktopcomputer")
                            .font(.system(size: 16))
                            .foregroundStyle(palette.mutedForeground)
                    }
                    Text("No computers linked yet")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.foreground)
                    Text("Connect this Mac's host to register it with your TAO account.")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.mutedForeground)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
            } else {
                ForEach(Array(model.auth.hosts.enumerated()), id: \.element.id) { idx, h in
                    if idx > 0 { clerkSectionDivider(palette: palette) }
                    clerkProfileRow(palette: palette, icon: {
                        Image(systemName: "desktopcomputer")
                            .font(.system(size: 14))
                            .foregroundStyle(palette.mutedForeground)
                    }) {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(verbatim: h.label ?? h.apiKeyHead)
                                        .font(.system(size: 13.5, weight: .medium))
                                        .foregroundStyle(palette.foreground)
                                    Circle()
                                        .fill(h.isOnline ? palette.success : palette.mutedForeground.opacity(0.45))
                                        .frame(width: 6, height: 6)
                                    Text(h.isOnline ? "Online" : "Offline")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(h.isOnline ? palette.success : palette.mutedForeground)
                                    Text(h.isAutoConnectEnabled ? "Auto-connect ready" : "Scan QR on first phone")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(palette.mutedForeground)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(palette.tile, in: Capsule())
                                }
                                Text(verbatim: h.apiKeyHead)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(palette.mutedForeground)
                            }
                            Spacer(minLength: 8)
                            T3OutlineButton(title: "Remove", destructive: true, palette: palette) {
                                Task {
                                    statusError = nil
                                    do { try await model.unlinkAccountHost(apiKeyHead: h.apiKeyHead) }
                                    catch { statusError = error.localizedDescription }
                                }
                            }
                        }
                    }
                }
            }

            if HostModel.shared.isRunning && model.thisMacCloudKeyHead != nil {
                clerkSectionDivider(palette: palette)
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Require approval on this Mac for new account devices")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(palette.foreground)
                        Text("Off by default: after your first phone pairs via QR code, new devices signed into your TAO account connect automatically.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.mutedForeground)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 10)
                    Toggle("", isOn: Binding(
                        get: { model.cloudRequireDeviceApproval },
                        set: { next in
                            Task {
                                statusError = nil
                                do { try await model.setCloudRequireDeviceApproval(next) }
                                catch { statusError = error.localizedDescription }
                            }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                .padding(.vertical, 14)
            }
        }
    }

    // MARK: Signed-Out Empty State

    private func signedOutPane(palette: T3AuthPalette) -> some View {
        VStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(palette.tile)
                    .frame(width: 52, height: 52)
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.border, lineWidth: 1))
                Image("TaoMark")
                    .renderingMode(.original)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 34, height: 34)
            }
            VStack(spacing: 6) {
                Text("Sign in to TAO")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(palette.foreground)
                Text("Sign in with Email verification code, Apple, Google, or GitHub to sync your profile, link your Mac and iPhone, and manage active sessions.")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.mutedForeground)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
            }
            T3PrimaryAuthButton(title: "Sign In / Sign Up", isLoading: false, disabled: false, palette: palette) {
                if let onRequestSignIn {
                    onRequestSignIn()
                } else {
                    model.openWelcomeSignIn()
                }
            }
            .frame(width: 220)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    // MARK: ClerkUserProfilePage Primitives

    private func clerkPageHeader(
        title: LocalizedStringKey,
        description: LocalizedStringKey,
        palette: T3AuthPalette,
        extraAction: (() -> T3OutlineButton)? = nil
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.foreground)
                Text(description)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.mutedForeground)
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                if let extraAction {
                    extraAction()
                }
                Button {
                    Task { await refreshAll() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .medium))
                            .rotationEffect(.degrees(refreshing ? 360 : 0))
                        Text("Refresh")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(palette.foreground)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(palette.control, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(refreshing)
                .t3Cursor(.pointingHand)
            }
        }
        .padding(.bottom, 16)
    }

    private func clerkProfileRow<Icon: View, Content: View>(
        palette: T3AuthPalette,
        @ViewBuilder icon: () -> Icon,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.tile)
                    .frame(width: 32, height: 32)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(palette.border, lineWidth: 1)
                    )
                icon()
            }
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 13)
    }

    private func clerkSectionDivider(palette: T3AuthPalette) -> some View {
        Rectangle().fill(palette.border).frame(height: 1)
    }

    // MARK: Actions

    private func refreshAll() async {
        refreshing = true
        defer { refreshing = false }
        await model.auth.loadProviders()
        if model.auth.isSignedIn {
            try? await model.auth.refreshProfile()
            try? await model.auth.refreshSessions()
        }
    }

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
                try await model.auth.completeAppleSignIn(
                    identityToken: cred.identityToken,
                    nonce: nonce.raw,
                    displayName: cred.displayName,
                    linkToCurrentAccount: true
                )
            } else {
                let (cb, pkce) = try await coordinator.performBrowserOAuth(authManager: model.auth) { redirectURI in
                    try await model.auth.prepareOAuthLink(provider: provider, redirectURI: redirectURI)
                }
                try await model.auth.completeOAuthCallback(url: cb, pkce: pkce, linkToCurrentAccount: true)
            }
            try? await model.auth.refreshProfile()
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
            try await model.auth.unlinkIdentity(provider)
            statusSuccess = String(appLocalized: "\(providerPlainName(provider)) unlinked.")
        } catch {
            statusError = error.localizedDescription
        }
    }

    private func providerName(_ provider: AuthProviderKind) -> LocalizedStringKey {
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

// MARK: - Reusable T3 Code / Clerk Styled Controls

private struct T3SocialAuthButton: View {
    let provider: AuthProviderKind
    let label: String
    let palette: T3AuthPalette
    let disabled: Bool
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                MacAuthProviderGlyph(provider: provider, size: 15)
                Text(verbatim: label)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.foreground)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 38)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(hovered ? palette.controlHover : palette.control)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(palette.border, lineWidth: 1)
            )
            .shadow(color: palette.isDark ? .clear : Color.black.opacity(0.04), radius: 2, y: 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1)
        .onHover { hovered = $0 }
        .t3Cursor(.pointingHand)
    }
}

private struct T3PrimaryAuthButton: View {
    let title: LocalizedStringKey
    let isLoading: Bool
    let disabled: Bool
    let palette: T3AuthPalette
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if isLoading {
                    TaoGeometricLoader(size: .small, color: .white)
                }
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 38)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(disabled ? palette.primary.opacity(0.45) : (hovered ? palette.primaryHover : palette.primary))
            )
            .shadow(color: disabled ? .clear : palette.primary.opacity(0.26), radius: 5, y: 2)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hovered = $0 }
        .t3Cursor(.pointingHand)
    }
}

private struct T3OutlineButton: View {
    let title: LocalizedStringKey
    var destructive: Bool = false
    let palette: T3AuthPalette
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(destructive ? palette.danger : palette.foreground)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(hovered ? (destructive ? palette.dangerSurface : palette.controlHover) : palette.control)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(destructive ? palette.danger.opacity(0.35) : palette.border, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .t3Cursor(.pointingHand)
    }
}

private struct T3AuthBanner: View {
    enum Style { case error, success }
    let text: String
    let style: Style
    let palette: T3AuthPalette
    let onDismiss: () -> Void

    var body: some View {
        let tint = style == .error ? palette.danger : palette.success
        let bg = style == .error ? palette.dangerSurface : palette.successSurface
        let symbol = style == .error ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.top, 1)
            Text(verbatim: text)
                .font(.system(size: 12.5))
                .foregroundStyle(palette.foreground)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.mutedForeground)
            }
            .buttonStyle(.plain)
            .t3Cursor(.pointingHand)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(bg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(tint.opacity(0.32), lineWidth: 1))
    }
}

// MARK: - 6-Box Segmented OTP Input (exact Clerk otpCodeField aesthetic)

struct MacSegmentedOTPField: View {
    @Binding var code: String
    var isFocused: FocusState<Bool>.Binding
    let disabled: Bool
    let palette: T3AuthPalette
    let onComplete: () -> Void

    var body: some View {
        let digits = Array(code.prefix(6))
        ZStack {
            // Hidden input field capturing typing, paste, and backspace natively
            TextField("", text: $code)
                .textFieldStyle(.plain)
                .focused(isFocused)
                .disabled(disabled)
                .opacity(0.01)
                .frame(maxWidth: .infinity, maxHeight: 46)
                .onChange(of: code) { _, next in
                    let cleaned = String(next.filter(\.isNumber).prefix(6))
                    if cleaned != next { code = cleaned }
                    if cleaned.count == 6 { onComplete() }
                }
                .onSubmit(onComplete)

            HStack(spacing: 8) {
                ForEach(0..<6, id: \.self) { idx in
                    let isActive = isFocused.wrappedValue && (idx == digits.count || (digits.count == 6 && idx == 5))
                    let char = idx < digits.count ? String(digits[idx]) : ""
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(palette.input)
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(isActive ? palette.primary : palette.inputBorder, lineWidth: isActive ? 1.5 : 1)
                        Text(verbatim: char)
                            .font(.system(size: 18, weight: .semibold, design: .monospaced))
                            .foregroundStyle(palette.foreground)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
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

// MARK: - Exact Official Platform Logos (1:1 with T3 Code / Clerk: Apple Icons.tsx, 4-color Google G, GitHub Octocat)

struct MacAuthProviderGlyph: View {
    let provider: AuthProviderKind
    var size: CGFloat = 16
    var tintOverride: Color? = nil
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let fg = tintOverride ?? (colorScheme == .dark ? Color(hex: 0xF5F5F5) : Color(hex: 0x18181B))
        Group {
            switch provider {
            case .emailOTP:
                Image(systemName: "envelope")
                    .font(.system(size: size * 0.88, weight: .medium))
                    .foregroundStyle(fg)
            case .apple:
                AuthVectorShape(path: OfficialAuthLogoPaths.apple, viewBox: CGRect(x: 0, y: 0, width: 24, height: 24))
                    .fill(fg)
            case .google:
                ZStack {
                    AuthVectorShape(path: OfficialAuthLogoPaths.googleRed, viewBox: CGRect(x: 0, y: 0, width: 24, height: 24))
                        .fill(Color(hex: 0xEA4335))
                    AuthVectorShape(path: OfficialAuthLogoPaths.googleBlue, viewBox: CGRect(x: 0, y: 0, width: 24, height: 24))
                        .fill(Color(hex: 0x4285F4))
                    AuthVectorShape(path: OfficialAuthLogoPaths.googleYellow, viewBox: CGRect(x: 0, y: 0, width: 24, height: 24))
                        .fill(Color(hex: 0xFBBC05))
                    AuthVectorShape(path: OfficialAuthLogoPaths.googleGreen, viewBox: CGRect(x: 0, y: 0, width: 24, height: 24))
                        .fill(Color(hex: 0x34A853))
                }
            case .github:
                AuthVectorShape(path: OfficialAuthLogoPaths.github, viewBox: CGRect(x: 0, y: 0, width: 24, height: 24))
                    .fill(fg)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        // A logo is never mirrored in a right-to-left language (SwiftUI mirrors drawn paths).
        .keepsLeftToRight()
    }
}

private enum OfficialAuthLogoPaths {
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

private struct AuthVectorShape: Shape {
    let path: String
    let viewBox: CGRect

    func path(in rect: CGRect) -> Path {
        let raw = AuthSVGParser.parse(path)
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

private enum AuthSVGParser {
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
