import SwiftUI
import UIKit

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    @State private var showingScanner = false
    @State private var isPairing = false
    @State private var pairingError: String?
    @State private var showingDisconnectConfirm = false
    @State private var pendingScannerAction: PendingScannerAction?

    private enum PendingScannerAction {
        case scan(String)
        case paste
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Source", selection: syncModeBinding) {
                        Text("iCloud").tag(MobileSyncSourceMode.iCloud)
                        Text("S3 object storage").tag(MobileSyncSourceMode.s3)
                    }
                    .disabled(isPairing)

                    if model.syncMode == .s3 {
                        if let config = model.s3Config, config.isComplete {
                            LabeledContent("Bucket") {
                                Text(verbatim: config.displaySummary)
                                    .foregroundStyle(Palette.ink2)
                                    .multilineTextAlignment(.trailing)
                            }

                            if isPairing {
                                pairingProgressRow
                            }

                            Button("Disconnect", role: .destructive) {
                                showingDisconnectConfirm = true
                            }
                            .disabled(isPairing)
                        } else {
                            if isPairing {
                                pairingProgressRow
                            }

                            Button {
                                showingScanner = true
                            } label: {
                                Label("Scan QR Code", systemImage: "qrcode.viewfinder")
                            }
                            .disabled(isPairing)

                            Button {
                                pasteSyncKey()
                            } label: {
                                Label("Paste Sync Key", systemImage: "doc.on.clipboard")
                            }
                            .disabled(isPairing)
                        }
                    }
                } header: {
                    Text("Sync")
                } footer: {
                    syncFooter
                }

                Section {
                    Toggle("Demo mode", isOn: demoBinding)
                } header: {
                    Text("Sample data")
                } footer: {
                    Text("Demo mode shows synthetic data. Turn it off to read your own reports.")
                }

                Section {
                    Text(verbatim: Ranking.methodology(locale: locale))
                        .font(.footnote)
                        .foregroundStyle(Palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                    LabeledContent("Rank curve version") {
                        Text(verbatim: UsageRank.version)
                    }
                } header: {
                    Text("Ranking")
                }

                Section {
                    LabeledContent("Version") {
                        Text(verbatim: appVersion)
                    }
                    LabeledContent("Report schema") {
                        Text(verbatim: "v1")
                    }
                } header: {
                    Text("About")
                } footer: {
                    if model.syncMode == .s3 {
                        Text("Reports come from Macs publishing to your paired S3 bucket.")
                    } else {
                        Text("Reports come from Macs signed in to the same Apple ID.")
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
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
            .confirmationDialog(
                "Disconnect S3?",
                isPresented: $showingDisconnectConfirm,
                titleVisibility: .visible
            ) {
                Button("Disconnect", role: .destructive) {
                    Task { await model.disconnectS3() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes the saved S3 credentials from this iPhone and switches back to iCloud.")
            }
        }
    }

    private var pairingProgressRow: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text("Connecting to S3…")
                .foregroundStyle(Palette.ink2)
        }
    }

    @ViewBuilder
    private var syncFooter: some View {
        if model.syncMode == .s3 {
            if model.s3Config?.isComplete == true {
                Text("Reports are read from your paired S3 bucket. Credentials are stored in the iOS Keychain.")
            } else {
                Text("Open Token Taken on your Mac, enable S3 sync, and scan the QR code or copy the Sync Key.")
            }
        } else {
            Text("Reads reports published to your iCloud Drive by Macs signed in to the same Apple ID.")
        }
    }

    private var syncModeBinding: Binding<MobileSyncSourceMode> {
        Binding(
            get: { model.syncMode },
            set: { mode in Task { await model.setSyncMode(mode) } }
        )
    }

    private var demoBinding: Binding<Bool> {
        Binding(
            get: { model.demoMode },
            set: { enabled in Task { await model.setDemoMode(enabled) } }
        )
    }

    private var pairingErrorPresented: Binding<Bool> {
        Binding(
            get: { pairingError != nil },
            set: { presented in
                if !presented { pairingError = nil }
            }
        )
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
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
