import AVFoundation
import SwiftUI
import UIKit

/// Scans a Token Taken S3 Sync Key QR code, with graceful fallbacks when camera access is unavailable or denied.
struct QRScannerSheet: View {
    let onScan: (String) -> Void
    let onPasteInstead: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var cameraState: CameraState = .checking
    @State private var didComplete = false

    private enum CameraState: Equatable {
        case checking
        case authorized
        case denied
        case unavailable
    }

    var body: some View {
        NavigationStack {
            Group {
                switch cameraState {
                case .checking:
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Palette.solid.ignoresSafeArea())

                case .authorized:
                    scannerOverlay

                case .denied:
                    fallbackView(
                        symbol: "camera.fill",
                        title: "Camera access needed",
                        message: "Allow camera access in Settings to scan your Mac's sync QR code, or paste the Sync Key instead.",
                        showOpenSettings: true
                    )

                case .unavailable:
                    fallbackView(
                        symbol: "video.slash",
                        title: "Camera unavailable",
                        message: "This device doesn't have an available camera. Copy the Sync Key from Token Taken on your Mac and paste it instead.",
                        showOpenSettings: false
                    )
                }
            }
            .navigationTitle("Scan QR Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .task {
            await resolveCameraState()
        }
    }

    private var scannerOverlay: some View {
        ZStack {
            QRScannerCameraView(
                onScan: { code in
                    completeScan(with: code)
                },
                onUnavailable: {
                    cameraState = .unavailable
                }
            )
            .ignoresSafeArea()

            VStack(spacing: 24) {
                Spacer()

                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(.white.opacity(0.9), lineWidth: 2.5)
                    .frame(width: 240, height: 240)
                    .shadow(color: .black.opacity(0.35), radius: 8)
                    .accessibilityHidden(true)

                Spacer()

                VStack(spacing: 12) {
                    Text("Point your camera at the sync QR code in Token Taken on your Mac.")
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)

                    Button {
                        triggerPasteInstead()
                    } label: {
                        Label("Paste Sync Key Instead", systemImage: "doc.on.clipboard")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                .padding(16)
                .background {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(.black.opacity(0.62))
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
        }
    }

    private func fallbackView(
        symbol: String,
        title: LocalizedStringKey,
        message: LocalizedStringKey,
        showOpenSettings: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 32))
                .foregroundStyle(Palette.accent)
                .accessibilityHidden(true)

            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(Palette.ink1)

            Text(message)
                .font(.callout)
                .foregroundStyle(Palette.ink2)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 10) {
                Button {
                    triggerPasteInstead()
                } label: {
                    Label("Paste Sync Key Instead", systemImage: "doc.on.clipboard")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)

                if showOpenSettings, let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                    Button {
                        openURL(settingsURL)
                    } label: {
                        Text("Open Settings")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .controlSize(.large)
            .padding(.top, 4)

            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.top, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.solid.ignoresSafeArea())
    }

    private func resolveCameraState() async {
        guard AVCaptureDevice.default(for: .video) != nil else {
            cameraState = .unavailable
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            cameraState = .authorized
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            cameraState = granted ? .authorized : .denied
        case .denied, .restricted:
            cameraState = .denied
        @unknown default:
            cameraState = .unavailable
        }
    }

    private func completeScan(with code: String) {
        guard !didComplete else { return }
        didComplete = true
        dismiss()
        onScan(code)
    }

    private func triggerPasteInstead() {
        guard !didComplete else { return }
        didComplete = true
        dismiss()
        onPasteInstead()
    }
}

private struct QRScannerCameraView: UIViewControllerRepresentable {
    let onScan: (String) -> Void
    let onUnavailable: () -> Void

    func makeUIViewController(context: Context) -> QRScannerViewController {
        QRScannerViewController(onScan: onScan, onUnavailable: onUnavailable)
    }

    func updateUIViewController(_ uiViewController: QRScannerViewController, context: Context) {
        uiViewController.onScan = onScan
        uiViewController.onUnavailable = onUnavailable
    }
}

/// Runs `AVCaptureSession` start/stop calls off the main thread on a private serial queue.
private final class CaptureSessionRunner: @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "io.github.elijah7x.TokenTaken.iOS.qrscanner")

    func start() {
        queue.async { [self] in
            guard !self.session.isRunning else { return }
            self.session.startRunning()
        }
    }

    func stop() {
        queue.async { [self] in
            guard self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }
}

private final class QRScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onScan: (String) -> Void
    var onUnavailable: () -> Void

    private let runner = CaptureSessionRunner()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var isConfigured = false
    private var hasScanned = false

    init(onScan: @escaping (String) -> Void, onUnavailable: @escaping () -> Void) {
        self.onScan = onScan
        self.onUnavailable = onUnavailable
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        runner.stop()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        configureSession()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if isConfigured, !hasScanned {
            runner.start()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        runner.stop()
    }

    private func configureSession() {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device)
        else {
            notifyUnavailable()
            return
        }

        let session = runner.session
        session.beginConfiguration()
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            notifyUnavailable()
            return
        }
        session.addInput(input)

        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            notifyUnavailable()
            return
        }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        guard output.availableMetadataObjectTypes.contains(.qr) else {
            session.commitConfiguration()
            notifyUnavailable()
            return
        }
        output.metadataObjectTypes = [.qr]
        session.commitConfiguration()

        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        previewLayer = layer
        isConfigured = true
        runner.start()
    }

    private func notifyUnavailable() {
        Task { @MainActor [weak self] in
            self?.onUnavailable()
        }
    }

    private func handleScannedCode(_ value: String) {
        guard !hasScanned else { return }
        hasScanned = true
        runner.stop()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        onScan(value)
    }

    nonisolated func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let readable = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              readable.type == .qr,
              let value = readable.stringValue,
              !value.isEmpty
        else { return }
        Task { @MainActor [weak self] in
            self?.handleScannedCode(value)
        }
    }
}
