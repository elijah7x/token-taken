import Foundation

/// Reads `mobile/v1/report-*.json` from a user-configured S3-compatible bucket.
struct S3ReportSource: ReportSource {
    static let reportPrefix = "mobile/v1/"
    static let maxConcurrentDownloads = 6

    let config: S3SyncConfig?

    init(config: S3SyncConfig?) {
        self.config = config
    }

    func load() async -> ReportLoad {
        guard let config, config.isComplete else {
            return ReportLoad(report: nil, state: .s3NotConfigured)
        }

        let client = S3ObjectClient(config: config)
        let listedObjects: [S3ListedObject]
        do {
            listedObjects = try await client.listObjects(prefix: Self.reportPrefix).objects
        } catch {
            return ReportLoad(report: nil, state: Self.mapClientError(error))
        }

        let candidates = listedObjects
            .filter { Self.isReportKey($0.key) }
            .sorted { lhs, rhs in
                let leftDate = lhs.lastModified ?? .distantFuture
                let rightDate = rhs.lastModified ?? .distantFuture
                if leftDate != rightDate {
                    return leftDate > rightDate
                }
                return lhs.key > rhs.key
            }
            .map(\.key)
        guard !candidates.isEmpty else {
            return ReportLoad(report: nil, state: .noReport)
        }

        let outcomes = await withTaskGroup(of: FetchOutcome.self) { group in
            var results: [FetchOutcome] = []
            results.reserveCapacity(candidates.count)
            var nextIndex = 0
            let initialCount = min(Self.maxConcurrentDownloads, candidates.count)
            while nextIndex < initialCount {
                let key = candidates[nextIndex]
                nextIndex += 1
                group.addTask {
                    await Self.fetchCandidate(key: key, client: client)
                }
            }

            while let outcome = await group.next() {
                results.append(outcome)
                if nextIndex < candidates.count {
                    let key = candidates[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        await Self.fetchCandidate(key: key, client: client)
                    }
                }
            }
            return results
        }

        var newest: MobileReport?
        var sawUnsupportedVersion = false
        var sawCorruptData = false
        var sawAuthFailure = false
        var sawUnavailable = false

        for outcome in outcomes {
            switch outcome {
            case .data(let data):
                do {
                    let report = try MobileReport.decode(data)
                    if let current = newest {
                        if report.generatedAt > current.generatedAt { newest = report }
                    } else {
                        newest = report
                    }
                } catch MobileReportError.unsupportedSchemaVersion {
                    sawUnsupportedVersion = true
                } catch {
                    sawCorruptData = true
                }
            case .missing:
                break
            case .authFailed:
                sawAuthFailure = true
            case .unavailable:
                sawUnavailable = true
            }
        }

        if let newest {
            return ReportLoad(report: newest, state: ReportStateRules.state(for: newest))
        }
        if sawCorruptData {
            return ReportLoad(report: nil, state: .decodeFailed)
        }
        if sawUnsupportedVersion {
            return ReportLoad(report: nil, state: .unsupportedVersion)
        }
        if sawAuthFailure {
            return ReportLoad(report: nil, state: .s3AuthFailed)
        }
        if sawUnavailable {
            return ReportLoad(report: nil, state: .s3Unavailable)
        }
        return ReportLoad(report: nil, state: .noReport)
    }

    static func isReportKey(_ key: String) -> Bool {
        guard key.hasPrefix(reportPrefix) else { return false }
        let filename = key.dropFirst(reportPrefix.count)
        guard !filename.contains("/") else { return false }
        return filename.hasPrefix("report-")
            && filename.hasSuffix(".json")
            && filename.count > "report-.json".count
    }

    static func mapClientError(_ error: any Error) -> ReportState {
        if let clientError = error as? S3ClientError {
            switch clientError {
            case .unauthorized, .bucketNotFound:
                return .s3AuthFailed
            default:
                return .s3Unavailable
            }
        }
        return .s3Unavailable
    }

    private enum FetchOutcome: Sendable {
        case data(Data)
        case missing
        case authFailed
        case unavailable
    }

    private static func fetchCandidate(key: String, client: S3ObjectClient) async -> FetchOutcome {
        do {
            let data = try await client.getObject(key)
            return .data(data)
        } catch S3ClientError.notFound {
            return .missing
        } catch {
            return mapClientError(error) == .s3AuthFailed ? .authFailed : .unavailable
        }
    }
}

enum S3PairingFeedback {
    static var emptyClipboardMessage: String {
        String(localized: "The clipboard is empty. Copy the Sync Key from Token Taken on your Mac first.")
    }

    static func errorMessage(for error: any Error) -> String {
        if let clientError = error as? S3ClientError {
            switch clientError {
            case .unauthorized:
                return String(localized: "S3 authentication failed. Check your Sync Key and permissions, then try again.")
            case .bucketNotFound:
                return String(localized: "The S3 bucket could not be found. Check your Sync Key and try again.")
            default:
                return String(localized: "Couldn't connect to S3. Check your network connection and Sync Key, then try again.")
            }
        }
        if error is S3KeychainError {
            return String(localized: "Couldn't save S3 credentials to Keychain. Please try again.")
        }
        return String(localized: "Invalid Sync Key. Copy a fresh Sync Key or scan the QR code from Token Taken on your Mac.")
    }
}
