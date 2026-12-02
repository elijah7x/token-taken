import Foundation

public enum S3ProviderPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case cloudflareR2 = "cloudflare-r2"
    case aliyunOSS = "aliyun-oss"
    case tencentCOS = "tencent-cos"
    case backblazeB2 = "backblaze-b2"
    case custom = "custom"

    public var id: String { rawValue }

    public var defaultAddressingStyle: S3AddressingStyle {
        switch self {
        case .cloudflareR2: .path
        case .aliyunOSS: .virtualHosted
        case .tencentCOS: .virtualHosted
        case .backblazeB2: .path
        case .custom: .path
        }
    }

    public var endpointPlaceholder: String {
        switch self {
        case .cloudflareR2: "https://<account-id>.r2.cloudflarestorage.com"
        case .aliyunOSS: "https://oss-cn-hangzhou.aliyuncs.com"
        case .tencentCOS: "https://cos.ap-shanghai.myqcloud.com"
        case .backblazeB2: "https://s3.us-west-004.backblazeb2.com"
        case .custom: "https://s3.us-east-1.amazonaws.com"
        }
    }
}

public enum S3AddressingStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case path = "path"
    case virtualHosted = "virtual-hosted"

    public var id: String { rawValue }
}

public enum S3SyncKeyError: Error, Sendable, Equatable {
    case empty
    case invalidFormat
    case unsupportedVersion(Int)
    case incompleteConfig
}

public struct S3SyncConfig: Codable, Hashable, Sendable {
    public static let syncKeyPrefix = "ttsync1:"
    public static let defaultObjectPrefix = "token-taken"

    public var preset: S3ProviderPreset
    public var endpoint: String
    public var region: String
    public var bucket: String
    public var prefix: String
    public var addressingStyle: S3AddressingStyle
    public var accessKeyID: String
    public var secretAccessKey: String

    public init(
        preset: S3ProviderPreset = .cloudflareR2,
        endpoint: String,
        region: String = "",
        bucket: String,
        prefix: String = S3SyncConfig.defaultObjectPrefix,
        addressingStyle: S3AddressingStyle? = nil,
        accessKeyID: String,
        secretAccessKey: String
    ) {
        let normalized = Self.normalizeFields(
            preset: preset,
            endpoint: endpoint,
            region: region,
            bucket: bucket,
            prefix: prefix,
            explicitAddressingStyle: addressingStyle,
            accessKeyID: accessKeyID,
            secretAccessKey: secretAccessKey
        )
        self.preset = normalized.preset
        self.endpoint = normalized.endpoint
        self.region = normalized.region
        self.bucket = normalized.bucket
        self.prefix = normalized.prefix
        self.addressingStyle = normalized.addressingStyle
        self.accessKeyID = normalized.accessKeyID
        self.secretAccessKey = normalized.secretAccessKey
    }

    public func normalized() -> S3SyncConfig {
        let fields = Self.normalizeFields(
            preset: preset,
            endpoint: endpoint,
            region: region,
            bucket: bucket,
            prefix: prefix,
            explicitAddressingStyle: addressingStyle,
            accessKeyID: accessKeyID,
            secretAccessKey: secretAccessKey
        )
        return S3SyncConfig(raw: fields)
    }

    public var isComplete: Bool {
        let trimmedBucket = bucket.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAccessKey = accessKeyID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSecretKey = secretAccessKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBucket.isEmpty,
              !trimmedAccessKey.isEmpty,
              !trimmedSecretKey.isEmpty,
              !trimmedEndpoint.isEmpty,
              let url = URL(string: trimmedEndpoint),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              let host = components.host,
              !host.isEmpty
        else {
            return false
        }
        if scheme == "https" {
            return true
        }
        if scheme == "http" {
            return Self.isLocalOrLANHost(host)
        }
        return false
    }

    public var endpointHost: String {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let host = URLComponents(string: trimmed)?.host, !host.isEmpty {
            return host
        }
        if !trimmed.contains("://"),
           let host = URLComponents(string: "https://" + trimmed)?.host,
           !host.isEmpty {
            return host
        }
        return ""
    }

    public var displaySummary: String {
        let host = endpointHost
        if !bucket.isEmpty && !host.isEmpty {
            return "\(bucket) · \(host)"
        }
        return !bucket.isEmpty ? bucket : host
    }

    public func encodedSyncKey() throws -> String {
        let normalized = self.normalized()
        guard normalized.isComplete else {
            throw S3SyncKeyError.incompleteConfig
        }
        let payload = SyncKeyPayloadV1(
            v: 1,
            p: normalized.preset.rawValue,
            e: normalized.endpoint,
            r: normalized.region,
            b: normalized.bucket,
            x: normalized.prefix,
            s: normalized.addressingStyle.rawValue,
            k: normalized.accessKeyID,
            sk: normalized.secretAccessKey
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(payload)
        let base64 = data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return Self.syncKeyPrefix + base64
    }

    public static func decodeSyncKey(_ raw: String) throws -> S3SyncConfig {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw S3SyncKeyError.empty
        }

        let keyString: String
        if let components = URLComponents(string: trimmed),
           components.scheme?.lowercased() == "tokentaken" {
            guard components.host?.lowercased() == "sync",
                  let queryKey = components.queryItems?.first(where: { $0.name == "key" })?.value?
                      .trimmingCharacters(in: .whitespacesAndNewlines),
                  !queryKey.isEmpty
            else {
                throw S3SyncKeyError.invalidFormat
            }
            keyString = queryKey
        } else {
            keyString = trimmed
        }

        let encodedBody: String
        if keyString.hasPrefix(syncKeyPrefix) {
            encodedBody = String(keyString.dropFirst(syncKeyPrefix.count))
        } else if let colonIndex = keyString.firstIndex(of: ":"),
                  keyString.hasPrefix("ttsync") {
            let versionStart = keyString.index(keyString.startIndex, offsetBy: "ttsync".count)
            let versionString = String(keyString[versionStart..<colonIndex])
            if let version = Int(versionString), version != 1 {
                throw S3SyncKeyError.unsupportedVersion(version)
            }
            throw S3SyncKeyError.invalidFormat
        } else {
            throw S3SyncKeyError.invalidFormat
        }

        guard !encodedBody.isEmpty, let data = decodeBase64URL(encodedBody) else {
            throw S3SyncKeyError.invalidFormat
        }

        let header: SyncKeyHeader
        do {
            header = try JSONDecoder().decode(SyncKeyHeader.self, from: data)
        } catch {
            throw S3SyncKeyError.invalidFormat
        }
        guard header.v == 1 else {
            throw S3SyncKeyError.unsupportedVersion(header.v)
        }

        let payload: SyncKeyPayloadV1
        do {
            payload = try JSONDecoder().decode(SyncKeyPayloadV1.self, from: data)
        } catch {
            throw S3SyncKeyError.invalidFormat
        }

        guard let preset = S3ProviderPreset(rawValue: payload.p),
              let addressingStyle = S3AddressingStyle(rawValue: payload.s)
        else {
            throw S3SyncKeyError.invalidFormat
        }

        let config = S3SyncConfig(
            preset: preset,
            endpoint: payload.e,
            region: payload.r,
            bucket: payload.b,
            prefix: payload.x,
            addressingStyle: addressingStyle,
            accessKeyID: payload.k,
            secretAccessKey: payload.sk
        )
        guard config.isComplete else {
            throw S3SyncKeyError.incompleteConfig
        }
        return config
    }

    // MARK: - Private

    private struct NormalizedFields {
        let preset: S3ProviderPreset
        let endpoint: String
        let region: String
        let bucket: String
        let prefix: String
        let addressingStyle: S3AddressingStyle
        let accessKeyID: String
        let secretAccessKey: String
    }

    private init(raw: NormalizedFields) {
        self.preset = raw.preset
        self.endpoint = raw.endpoint
        self.region = raw.region
        self.bucket = raw.bucket
        self.prefix = raw.prefix
        self.addressingStyle = raw.addressingStyle
        self.accessKeyID = raw.accessKeyID
        self.secretAccessKey = raw.secretAccessKey
    }

    private static func normalizeFields(
        preset: S3ProviderPreset,
        endpoint: String,
        region: String,
        bucket: String,
        prefix: String,
        explicitAddressingStyle: S3AddressingStyle?,
        accessKeyID: String,
        secretAccessKey: String
    ) -> NormalizedFields {
        var cleanEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        var cleanRegion = region.trimmingCharacters(in: .whitespacesAndNewlines)
        var cleanBucket = bucket.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPrefix = normalizePrefix(prefix)
        let cleanAccessKey = accessKeyID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSecretKey = secretAccessKey.trimmingCharacters(in: .whitespacesAndNewlines)

        if !cleanEndpoint.isEmpty && !cleanEndpoint.contains("://") {
            cleanEndpoint = "https://" + cleanEndpoint
        }

        var resolvedHost = ""
        if !cleanEndpoint.isEmpty, var components = URLComponents(string: cleanEndpoint) {
            if let scheme = components.scheme {
                components.scheme = scheme.lowercased()
            }

            let pathSegments = components.path.split(separator: "/").map(String.init)
            if cleanBucket.isEmpty && pathSegments.count == 1 {
                cleanBucket = pathSegments[0]
                components.path = ""
            } else if components.path == "/" {
                components.path = ""
            } else if components.path.hasSuffix("/") {
                var trimmedPath = components.path
                while trimmedPath.hasSuffix("/") {
                    trimmedPath.removeLast()
                }
                components.path = trimmedPath
            }

            if !cleanBucket.isEmpty, let host = components.host {
                let bucketPrefix = cleanBucket.lowercased() + "."
                if host.lowercased().hasPrefix(bucketPrefix) {
                    let stripped = String(host.dropFirst(bucketPrefix.count))
                    if !stripped.isEmpty {
                        components.host = stripped
                    }
                }
            }

            resolvedHost = components.host?.lowercased() ?? ""
            if let rebuilt = components.string {
                cleanEndpoint = rebuilt
            }
        }

        let resolvedAddressingStyle: S3AddressingStyle
        if let explicitAddressingStyle {
            resolvedAddressingStyle = explicitAddressingStyle
        } else if preset == .custom,
                  resolvedHost.hasSuffix(".amazonaws.com")
                    || resolvedHost.hasSuffix(".aliyuncs.com")
                    || resolvedHost.hasSuffix(".myqcloud.com") {
            resolvedAddressingStyle = .virtualHosted
        } else {
            resolvedAddressingStyle = preset.defaultAddressingStyle
        }

        if cleanRegion.isEmpty {
            cleanRegion = inferRegion(preset: preset, lowercasedHost: resolvedHost)
        }

        return NormalizedFields(
            preset: preset,
            endpoint: cleanEndpoint,
            region: cleanRegion,
            bucket: cleanBucket,
            prefix: cleanPrefix,
            addressingStyle: resolvedAddressingStyle,
            accessKeyID: cleanAccessKey,
            secretAccessKey: cleanSecretKey
        )
    }

    private static func normalizePrefix(_ raw: String) -> String {
        var result = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while result.hasPrefix("/") {
            result.removeFirst()
        }
        while result.hasSuffix("/") {
            result.removeLast()
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func inferRegion(preset: S3ProviderPreset, lowercasedHost: String) -> String {
        let labels = lowercasedHost.split(separator: ".").map(String.init)
        switch preset {
        case .cloudflareR2:
            return "auto"
        case .aliyunOSS:
            if let ossLabel = labels.first(where: { $0.hasPrefix("oss-") && $0.count > 4 }) {
                return ossLabel
            }
            return "auto"
        case .tencentCOS:
            if labels.count >= 4,
               labels[labels.count - 2] == "myqcloud",
               labels[labels.count - 1] == "com",
               labels[labels.count - 4] == "cos",
               !labels[labels.count - 3].isEmpty {
                return labels[labels.count - 3]
            }
            return "auto"
        case .backblazeB2:
            if labels.count >= 4,
               labels[labels.count - 2] == "backblazeb2",
               labels[labels.count - 1] == "com",
               labels[labels.count - 4] == "s3",
               !labels[labels.count - 3].isEmpty {
                return labels[labels.count - 3]
            }
            return "us-east-1"
        case .custom:
            if labels.count >= 4,
               labels[labels.count - 2] == "amazonaws",
               labels[labels.count - 1] == "com",
               labels[labels.count - 4] == "s3",
               !labels[labels.count - 3].isEmpty {
                return labels[labels.count - 3]
            }
            return "us-east-1"
        }
    }

    private static func isLocalOrLANHost(_ rawHost: String) -> Bool {
        let host = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost"
            || host == "::1"
            || host.hasSuffix(".local")
            || host.hasSuffix(".lan")
            || host.hasSuffix(".internal") {
            return true
        }
        // IPv6 private (ULA fc00::/7) or link-local (fe80::/10)
        if host.contains(":") {
            return host.hasPrefix("fc") || host.hasPrefix("fd") || host.hasPrefix("fe80:")
        }
        // IPv4 loopback, RFC 1918 private, link-local, and CGNAT/Tailscale (100.64.0.0/10)
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4,
              let a = UInt8(parts[0]),
              let b = UInt8(parts[1]),
              UInt8(parts[2]) != nil,
              UInt8(parts[3]) != nil
        else {
            return false
        }
        if a == 127 || a == 10 { return true }
        if a == 192 && b == 168 { return true }
        if a == 172 && (16...31).contains(b) { return true }
        if a == 169 && b == 254 { return true }
        if a == 100 && (64...127).contains(b) { return true }
        return false
    }

    private static func decodeBase64URL(_ text: String) -> Data? {
        var base64 = text
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder == 1 {
            return nil
        }
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: base64)
    }

    private struct SyncKeyHeader: Decodable {
        let v: Int
    }

    private struct SyncKeyPayloadV1: Codable {
        let v: Int
        let p: String
        let e: String
        let r: String
        let b: String
        let x: String
        let s: String
        let k: String
        let sk: String
    }
}
