import AppKit
import MacCore
import SwiftUI

/// Post-login QR pairing screen shown right after the user completes sign-in on Mac (when no mobile device
/// has been paired yet). Generates a live one-time QR code automatically, surfaces inline approval the instant
/// the iPhone/iPad scans it, and enters the full Workbench automatically once pairing succeeds.
struct MacPostLoginPairingView: View {
    @Bindable var model: WorkbenchModel
    let host: HostModel

    @Environment(\.colorScheme) private var colorScheme
    @State private var copiedCode = false
    @State private var requestedInitialCode = false
    @State private var baselineApprovedIDs: Set<String>?
    @State private var pairedCelebration = false

    private var externalApprovedIDs: Set<String> {
        Set(PostLoginPairingPolicy.externalPairedDevices(in: host.approved, ownDeviceId: model.deviceId).map(\.deviceId))
    }

    var body: some View {
        let palette = MacWelcomePalette.forScheme(colorScheme)

        ZStack {
            palette.background.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar(palette: palette)

                Spacer(minLength: 16)

                VStack(spacing: 22) {
                    stepStrip(palette: palette)

                    VStack(spacing: 6) {
                        Text("Pair your phone with TAO")
                            .font(.system(size: 24, weight: .semibold))
                            .tracking(-0.3)
                            .foregroundStyle(palette.foreground)
                        Text("Open TAO on your iPhone or iPad and scan this QR code to connect this Mac.")
                            .font(.system(size: 13.5))
                            .foregroundStyle(palette.muted)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 420)
                    }

                    if pairedCelebration {
                        pairedSuccessCard(palette: palette)
                    } else {
                        qrPairingCard(palette: palette)
                    }

                    if !host.pending.isEmpty {
                        pendingApprovalCard(palette: palette)
                    }
                }
                .frame(maxWidth: 500)
                .padding(.horizontal, 24)

                Spacer(minLength: 32)
            }
        }
        .onAppear {
            captureBaselineIfReady()
            ensureHostAndGenerateCode()
        }
        .onChange(of: host.isRunning) { _, running in
            if running {
                captureBaselineIfReady()
                ensureHostAndGenerateCode()
            }
        }
        .onChange(of: host.state != nil) { _, ready in
            if ready {
                captureBaselineIfReady()
                ensureHostAndGenerateCode()
            }
        }
        .onChange(of: externalApprovedIDs) { _, currentIDs in
            guard let baseline = baselineApprovedIDs else {
                captureBaselineIfReady()
                return
            }
            let newlyPaired = currentIDs.subtracting(baseline)
            if !newlyPaired.isEmpty {
                triggerPairedCelebration()
            }
        }
    }

    private func captureBaselineIfReady() {
        // Wait until the host is running and has completed at least one status poll before snapshotting
        // existing approved devices. If an external mobile device is already paired (and we aren't in explicit
        // preview mode), enter the Workbench directly instead of prompting to scan again.
        guard baselineApprovedIDs == nil, host.isRunning, host.state != nil else { return }
        if !model.isPreviewingPostLoginPairing && !externalApprovedIDs.isEmpty {
            model.completePostLoginPairing()
            return
        }
        baselineApprovedIDs = externalApprovedIDs
    }

    private func triggerPairedCelebration() {
        guard !pairedCelebration else { return }
        withAnimation(.spring(response: 0.34, dampingFraction: 0.85)) {
            pairedCelebration = true
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            model.completePostLoginPairing()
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
                Spacer().frame(width: 76)
                Spacer()
                Button {
                    model.completePostLoginPairing()
                } label: {
                    Text("Pair later, open Workbench")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.muted)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(palette.subtleSurface, in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.outlineBorder, lineWidth: 0.8))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .t3Cursor(.pointingHand)
            }
            .padding(.trailing, 18)
        }
        .frame(height: 52)
        .background(WindowDragArea())
    }

    // MARK: - Step Strip

    private func stepStrip(palette: MacWelcomePalette) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.success)
                Text("Sign in")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.muted)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(palette.subtleSurface, in: Capsule())

            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 1)
                        .fill(palette.muted.opacity(0.45))
                        .frame(width: 3, height: 3)
                }
            }

            HStack(spacing: 6) {
                Circle()
                    .fill(pairedCelebration ? palette.success : palette.taoViolet)
                    .frame(width: 8, height: 8)
                Text("Pair phone")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.foreground)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(palette.cardFill, in: Capsule())
            .overlay(Capsule().strokeBorder(palette.outlineBorder, lineWidth: 0.8))
        }
    }

    // MARK: - QR Card

    private func qrPairingCard(palette: MacWelcomePalette) -> some View {
        VStack(spacing: 18) {
            if !host.isRunning {
                VStack(spacing: 12) {
                    TaoGeometricLoader(size: .regular)
                    Text("Starting local TAO host…")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.muted)
                    if case .stopped = host.phase {
                        Button("Start Host") { host.start() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.regular)
                            .t3Cursor(.pointingHand)
                    }
                }
                .frame(height: 220)
            } else if let code = host.codeText, let url = host.qrURL, let qr = QRCode.image(for: url, scale: 6) {
                HStack(alignment: .center, spacing: 24) {
                    Image(decorative: qr, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 180, height: 180)
                        .padding(12)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.8)
                        )

                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("One-time pairing code")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(palette.muted)
                            Text(verbatim: code)
                                .font(.system(size: 20, weight: .semibold, design: .monospaced))
                                .foregroundStyle(palette.foreground)
                                .textSelection(.enabled)
                        }

                        if let expires = host.codeExpires {
                            HStack(spacing: 5) {
                                Image(systemName: "clock")
                                    .font(.system(size: 11))
                                Text(expires, style: .relative)
                                    .font(.system(size: 12))
                            }
                            .foregroundStyle(palette.muted)
                        }

                        VStack(spacing: 8) {
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(code, forType: .string)
                                copiedCode = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { copiedCode = false }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: copiedCode ? "checkmark" : "doc.on.doc")
                                        .font(.system(size: 12, weight: .semibold))
                                    Text(copiedCode ? "Copied" : "Copy code")
                                        .font(.system(size: 13, weight: .semibold))
                                }
                                .foregroundStyle(palette.pillForeground)
                                .frame(maxWidth: .infinity)
                                .frame(height: 36)
                                .background(palette.pillFill, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .t3Cursor(.pointingHand)

                            Button {
                                host.newCode()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.system(size: 12, weight: .medium))
                                    Text("Refresh QR")
                                        .font(.system(size: 13, weight: .medium))
                                }
                                .foregroundStyle(palette.foreground)
                                .frame(maxWidth: .infinity)
                                .frame(height: 34)
                                .background(palette.subtleSurface, in: Capsule())
                                .overlay(Capsule().strokeBorder(palette.outlineBorder, lineWidth: 0.8))
                            }
                            .buttonStyle(.plain)
                            .disabled(host.busyNewCode)
                            .t3Cursor(.pointingHand)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                VStack(spacing: 12) {
                    if host.busyNewCode {
                        TaoGeometricLoader(size: .regular)
                        Text("Generating pairing QR code…")
                            .font(.system(size: 13.5))
                            .foregroundStyle(palette.muted)
                    } else {
                        Text(host.codeError ?? String(appLocalized: "Generate a one-time QR code to pair your phone."))
                            .font(.system(size: 13))
                            .foregroundStyle(host.codeError != nil ? palette.danger : palette.muted)
                            .multilineTextAlignment(.center)
                        Button {
                            if !host.remoteEnabled { host.setRemoteEnabled(true) }
                            host.newCode()
                        } label: {
                            Text("Generate QR Code")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(palette.pillForeground)
                                .padding(.horizontal, 20)
                                .frame(height: 38)
                                .background(palette.pillFill, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .t3Cursor(.pointingHand)
                    }
                }
                .frame(height: 200)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(palette.cardFill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(palette.outlineBorder, lineWidth: 0.7))
        .shadow(color: palette.isLight ? Color.black.opacity(0.045) : .clear, radius: 18, y: 6)
    }

    // MARK: - Inline Device Approval

    private func pendingApprovalCard(palette: MacWelcomePalette) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(host.pending) { req in
                HStack(spacing: 12) {
                    Image(systemName: "iphone.radiowaves.left.and.right")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(palette.taoViolet)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Device waiting for approval")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(palette.foreground)
                        Text(verbatim: "\(String(req.deviceId.prefix(12))) · \(req.ip ?? "relay")")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(palette.muted)
                    }
                    Spacer()
                    Button("Deny") { host.rejectPending(req) }
                        .buttonStyle(.plain)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.muted)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(palette.subtleSurface, in: Capsule())
                        .t3Cursor(.pointingHand)
                    Button("Allow") {
                        host.approvePending(req)
                        triggerPairedCelebration()
                    }
                        .buttonStyle(.plain)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.pillForeground)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(palette.pillFill, in: Capsule())
                        .t3Cursor(.pointingHand)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.cardFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(palette.taoViolet.opacity(0.45), lineWidth: 1))
    }

    private func pairedSuccessCard(palette: MacWelcomePalette) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 40))
                .foregroundStyle(palette.success)
            Text("Paired! Ready to TAO!")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(palette.foreground)
            Text("Opening your TAO Workbench…")
                .font(.system(size: 13))
                .foregroundStyle(palette.muted)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 220)
        .padding(24)
        .background(palette.cardFill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(palette.success.opacity(0.35), lineWidth: 1))
    }

    private func ensureHostAndGenerateCode() {
        if case .stopped = host.phase {
            host.start()
            return
        }
        guard host.isRunning else { return }
        if !host.remoteEnabled {
            host.setRemoteEnabled(true)
        }
        if !requestedInitialCode && host.codeText == nil && !host.busyNewCode {
            requestedInitialCode = true
            host.newCode()
        }
    }
}
