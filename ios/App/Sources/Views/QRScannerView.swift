@preconcurrency import AVFoundation
import SwiftUI

/// Scans the QR code the computer shows. It hands back the text exactly as scanned; `PairingInput` decides whether it is a
/// pairing code. Where there is no camera (the simulator, a device without one) or the person said no, it says so and the
/// code can still be typed or pasted.
struct QRScannerView: View {
    var prompt: LocalizedStringKey = "Point the camera at the QR code on your computer."
    let onCode: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var state = CameraState.checking

    enum CameraState { case checking, ready, denied, unavailable }

    var body: some View {
        NavigationStack {
            Group {
                switch state {
                case .checking: TaoGeometricLoader(size: .regular)
                case .ready:
                    ScannerRepresentable { text in
                        dismiss()
                        onCode(text)
                    }
                    .ignoresSafeArea()
                    .overlay(alignment: .bottom) {
                        Text(prompt)
                            .font(.subheadline).padding(10).background(.thinMaterial, in: Capsule()).padding(.bottom, 32)
                    }
                case .denied:
                    notice("Camera access is off for TAO. Turn it on in Settings, or type the code instead.", symbol: "camera.fill")
                case .unavailable:
                    notice("This device has no camera to scan with. Type or paste the code instead.", symbol: "camera.fill")
                }
            }
            .navigationTitle("Scan QR code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.accessibilityIdentifier("scan-cancel") } }
        }
        .task { state = await Self.cameraState() }
    }

    private func notice(_ text: LocalizedStringKey, symbol: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 40)).foregroundStyle(.secondary)
            Text(text).multilineTextAlignment(.center).accessibilityIdentifier("scan-notice")
        }
        .padding(28)
    }

    static func cameraState() async -> CameraState {
        guard AVCaptureDevice.default(for: .video) != nil else { return .unavailable }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return .ready
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video) ? .ready : .denied
        default: return .denied
        }
    }
}

private struct ScannerRepresentable: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerController {
        let c = ScannerController()
        c.onCode = onCode
        return c
    }

    func updateUIViewController(_ controller: ScannerController, context: Context) {}
}

private final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    private let session = AVCaptureSession()
    private let preview = AVCaptureVideoPreviewLayer()
    private var delivered = false

    override func viewDidLoad() {
        super.viewDidLoad()
        guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        preview.session = session
        preview.videoGravity = .resizeAspectFill
        view.layer.addSublayer(preview)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview.frame = view.bounds
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        let s = session
        DispatchQueue.global(qos: .userInitiated).async { if !s.isRunning { s.startRunning() } }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let s = session
        DispatchQueue.global(qos: .userInitiated).async { if s.isRunning { s.stopRunning() } }
    }

    nonisolated func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard let text = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
        MainActor.assumeIsolated {
            guard !delivered else { return }
            delivered = true
            onCode?(text)
        }
    }
}
