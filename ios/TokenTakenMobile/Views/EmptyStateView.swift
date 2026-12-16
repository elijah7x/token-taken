import SwiftUI
import UIKit

struct EmptyStateView: View {
    @Environment(AppModel.self) private var model

    @State private var showingScanner = false
    @State private var isPairing = false
    @State private var pairingError: String?
    @State private var pendingScannerAction: PendingScannerAction?

    private enum PendingScannerAction {
        case scan(String)
        case paste
    }

    var body: some View {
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

            if let detail {
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if isPairing {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Connecting to S3…")
                        .font(.callout)
                        .foregroundStyle(Palette.ink2)
                }
            }

            VStack(spacing: 10) {
                if showS3PairingActions {
                    Button {
                        showingScanner = true
                    } label: {
                        Label("Scan S3 QR Code", systemImage: "qrcode.viewfinder")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isPairing)

                    Button {
                        pasteSyncKey()
                    } label: {
                        Label("Paste Sync Key", systemImage: "doc.on.clipboard")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isPairing)
                }

                if showS3PairingActions {
                    Button {
                        Task { await model.setDemoMode(true) }
                    } label: {
                        Text("View sample data")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isPairing)
                } else {
                    Button {
                        Task { await model.setDemoMode(true) }
                    } label: {
                        Text("View sample data")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isPairing)
                }

                Button {
                    Task { await model.reload() }
                } label: {
                    Text("Try again")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isPairing)
            }
            .controlSize(.large)
            .padding(.top, 4)
        }
        .padding(.top, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(isPresented: $showingScanner, onDismiss: handlePendingScannerAction) {
            QRScannerSheet(
                onScan: { code in
                    pendingScannerAction = .scan(code)
                },
                onPasteInstead: {
                    pendingScannerAction = .paste
                }
            )
        }
        .alert("Couldn't Connect to S3", isPresented: pairingErrorPresented) {
            Button("OK", role: .cancel) { pairingError = nil }
        } message: {
            if let pairingError {
                Text(verbatim: pairingError)
            }
        }
    }

    private var showS3PairingActions: Bool {
        model.s3Config?.isComplete != true
            || model.state == .s3NotConfigured
            || model.state == .s3AuthFailed
    }

    private var pairingErrorPresented: Binding<Bool> {
        Binding(
            get: { pairingError != nil },
            set: { presented in
                if !presented { pairingError = nil }
            }
        )
    }

    private var symbol: String {
        switch model.state {
        case .downloading: "icloud.and.arrow.down"
        case .unsupportedVersion: "arrow.down.circle"
        case .decodeFailed: "exclamationmark.triangle"
        case .iCloudUnavailable: "icloud.slash"
        case .s3NotConfigured: "qrcode.viewfinder"
        case .s3AuthFailed: "exclamationmark.shield"
        case .s3Unavailable: "externaldrive.badge.exclamationmark"
        default: model.syncMode == .s3 ? "externaldrive" : "icloud"
        }
    }

    private var title: LocalizedStringKey {
        switch model.state {
        case .downloading: "Downloading report"
        case .unsupportedVersion: "Update Token Taken"
        case .decodeFailed: "Couldn't read the report"
        case .iCloudUnavailable: "iCloud is unavailable"
        case .s3NotConfigured: "Connect to S3"
        case .s3AuthFailed: "S3 authentication failed"
        case .s3Unavailable: "S3 is unavailable"
        default: "No report yet"
        }
    }

    private var message: LocalizedStringKey {
        switch model.state {
        case .downloading:
            "Waiting for iCloud to finish downloading your report. Try again in a moment."
        case .unsupportedVersion:
            model.syncMode == .s3
                ? "The report in S3 uses a newer format than this version of the app supports."
                : "The report in iCloud uses a newer format than this version of the app supports."
        case .decodeFailed:
            "The report file couldn't be decoded. Try again, or open Token Taken on your Mac."
        case .iCloudUnavailable:
            "Sign in to iCloud, then try again."
        case .s3NotConfigured:
            "Pair with your Mac to read reports from your S3 bucket."
        case .s3AuthFailed:
            "Your S3 credentials were rejected or the bucket was not found. Scan a fresh QR code or paste a new Sync Key from your Mac."
        case .s3Unavailable:
            "Couldn't reach your S3 bucket. Check your network connection and try again."
        default:
            "Waiting for the first report from your Mac."
        }
    }

    private var detail: LocalizedStringKey? {
        switch model.state {
        case .noReport where model.syncMode == .s3:
            "Open Token Taken on your Mac, turn on S3 sync and Sync to iPhone, then refresh."
        case .noReport, .iCloudUnavailable:
            "Open Token Taken on your Mac, go to Settings, and turn on Sync to iPhone. Your Mac and this iPhone must use the same Apple ID."
        case .s3NotConfigured:
            "Open Token Taken on your Mac, enable S3 sync, and scan the QR code or copy the Sync Key."
        default:
            nil
        }
    }

    private func handlePendingScannerAction() {
        guard let action = pendingScannerAction else { return }
        pendingScannerAction = nil
        switch action {
        case .scan(let code):
            pair(with: code)
        case .paste:
            pasteSyncKey()
        }
    }

    private func pasteSyncKey() {
        let raw = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !raw.isEmpty else {
            pairingError = S3PairingFeedback.emptyClipboardMessage
            return
        }
        pair(with: raw)
    }

    private func pair(with syncKey: String) {
        guard !isPairing else { return }
        isPairing = true
        Task {
            defer { isPairing = false }
            do {
                try await model.pairS3(syncKey: syncKey)
            } catch {
                pairingError = S3PairingFeedback.errorMessage(for: error)
            }
        }
    }
}
