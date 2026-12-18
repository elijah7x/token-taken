import CryptoKit
import Foundation

public struct S3ListedObject: Hashable, Sendable {
    public let key: String
    public let lastModified: Date?

    public init(key: String, lastModified: Date? = nil) {
        self.key = key
        self.lastModified = lastModified
    }
}

public enum S3ClientError: Error, Sendable, Equatable {
    case invalidConfig(String)
    case notFound
    case bucketNotFound
    case unauthorized(String)
    case httpStatus(Int, String)
    case network(String)
    case invalidResponse

    public var userFacingSummary: String {
        switch self {
        case .invalidConfig(let reason):
            let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Invalid S3 configuration" : "Invalid S3 configuration: \(trimmed)"
        case .notFound:
            return "Object not found"
        case .bucketNotFound:
            return "S3 bucket not found"
        case .unauthorized(let code):
            return code.isEmpty ? "S3 authentication failed" : "S3 authentication failed (\(code))"
        case .httpStatus(let status, let code):
            return code.isEmpty ? "S3 request failed (HTTP \(status))" : "S3 request failed (HTTP \(status): \(code))"
        case .network(let reason):
            let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Network error" : "Network error: \(trimmed)"
        case .invalidResponse:
            return "Invalid response from S3 server"
        }
    }
}

public final class S3ObjectClient: Sendable {
    public typealias HTTPTransport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    public let config: S3SyncConfig

    private let transport: HTTPTransport
    private let ownedSession: URLSession?
    private let nowProvider: @Sendable () -> Date
    private let clockSkewOffset = LockedTimeOffset(0)

    private static let emptyPayloadSHA256 =
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    private static let clockSkewThreshold: TimeInterval = 300

    static func makeSessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        return configuration
    }

    public convenience init(config: S3SyncConfig, transport: HTTPTransport? = nil) {
        self.init(config: config, now: { Date() }, transport: transport)
    }

    init(
        config: S3SyncConfig,
        now: @escaping @Sendable () -> Date,
        transport: HTTPTransport? = nil
    ) {
        self.config = config.normalized()
        self.nowProvider = now
        if let transport {
            self.ownedSession = nil
            self.transport = transport
        } else {
            let session = URLSession(configuration: Self.makeSessionConfiguration())
            self.ownedSession = session
            self.transport = { request in
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw S3ClientError.invalidResponse
                }
                return (data, http)
            }
        }
    }

    deinit {
        ownedSession?.finishTasksAndInvalidate()
    }

    // MARK: - Object API

    public func getObject(_ relativePath: String) async throws -> Data {
        let key = try joinedObjectKey(for: relativePath)
        return try await send(method: "GET", key: key, queryItems: [], body: nil, contentType: nil)
    }

    public func putObject(
        _ data: Data,
        to relativePath: String,
        contentType: String = "application/json",
        metadata: [String: String] = [:]
    ) async throws {
        let key = try joinedObjectKey(for: relativePath)
        var normalizedMeta: [String: String] = [:]
        for (rawKey, rawValue) in metadata {
            let metaKey = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let metaValue = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !metaKey.isEmpty, !metaValue.isEmpty else { continue }
            normalizedMeta["x-amz-meta-\(metaKey)"] = metaValue
        }
        let extraHeaders = normalizedMeta.sorted { $0.key < $1.key }
        _ = try await send(
            method: "PUT",
            key: key,
            queryItems: [],
            body: data,
            contentType: contentType,
            extraHeaders: extraHeaders
        )
    }

    public func verifyObjectSHA256(_ expectedHex: String, at relativePath: String) async -> Bool {
        let normalizedExpected = expectedHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedExpected.isEmpty, let key = try? joinedObjectKey(for: relativePath) else {
            return false
        }
        do {
            let (_, response) = try await sendReturningResponse(
                method: "HEAD",
                key: key,
                queryItems: [],
                body: nil,
                contentType: nil,
                extraHeaders: []
            )
            if let metaHash = response.value(forHTTPHeaderField: "x-amz-meta-sha256")?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased(),
               !metaHash.isEmpty {
                return metaHash == normalizedExpected
            }
        } catch S3ClientError.notFound, S3ClientError.bucketNotFound {
            return false
        } catch S3ClientError.httpStatus(let statusCode, _) where statusCode == 405 || statusCode == 501 {
            // Fall through to GET when HEAD is unsupported by a custom S3 endpoint.
        } catch {
            return false
        }

        guard let data = try? await getObject(relativePath) else {
            return false
        }
        return Self.sha256Hex(data) == normalizedExpected
    }

    public func deleteObject(_ relativePath: String) async throws {
        let key = try joinedObjectKey(for: relativePath)
        do {
            _ = try await send(method: "DELETE", key: key, queryItems: [], body: nil, contentType: nil)
        } catch S3ClientError.notFound {
            return
        }
    }

    public func listKeys(
        prefix relativePrefix: String,
        delimiter: String? = nil
    ) async throws -> (keys: [String], commonPrefixes: [String]) {
        let listed = try await listObjects(prefix: relativePrefix, delimiter: delimiter)
        return (keys: listed.objects.map(\.key), commonPrefixes: listed.commonPrefixes)
    }

    public func listObjects(
        prefix relativePrefix: String,
        delimiter: String? = nil
    ) async throws -> (objects: [S3ListedObject], commonPrefixes: [String]) {
        let fullPrefix = joinedListPrefix(for: relativePrefix)
        var allObjects: [S3ListedObject] = []
        var allCommonPrefixes: [String] = []
        var continuationToken: String?
        var seenTokens = Set<String>()

        while true {
            var queryItems: [(String, String)] = [("list-type", "2")]
            if !fullPrefix.isEmpty {
                queryItems.append(("prefix", fullPrefix))
            }
            if let delimiter, !delimiter.isEmpty {
                queryItems.append(("delimiter", delimiter))
            }
            if let continuationToken, !continuationToken.isEmpty {
                queryItems.append(("continuation-token", continuationToken))
            }

            let data = try await send(method: "GET", key: nil, queryItems: queryItems, body: nil, contentType: nil)
            let page = try ListObjectsXMLParser.parse(data)

            for item in page.objects {
                if let stripped = stripConfiguredPrefix(item.key), !stripped.isEmpty {
                    allObjects.append(S3ListedObject(key: stripped, lastModified: item.lastModified))
                }
            }
            for commonPrefix in page.commonPrefixes {
                if let stripped = stripConfiguredPrefix(commonPrefix), !stripped.isEmpty {
                    allCommonPrefixes.append(stripped)
                }
            }

            guard page.isTruncated,
                  let nextToken = page.nextContinuationToken,
                  !nextToken.isEmpty,
                  seenTokens.insert(nextToken).inserted
            else {
                break
            }
            continuationToken = nextToken
        }

        return (objects: allObjects, commonPrefixes: allCommonPrefixes)
    }

    public func probeConnection() async throws {
        _ = try await listKeys(prefix: "v1/devices/", delimiter: "/")
        let probePath = "v1/.probe-\(UUID().uuidString.lowercased())"
        let payload = Data("{\"probe\":true}".utf8)
        try await putObject(payload, to: probePath, contentType: "application/json")
        let fetched: Data
        do {
            fetched = try await getObject(probePath)
        } catch {
            try? await deleteObject(probePath)
            throw error
        }
        guard fetched == payload else {
            try? await deleteObject(probePath)
            throw S3ClientError.invalidResponse
        }
        try await deleteObject(probePath)
    }

    public func probeReadOnlyMobileAccess() async throws {
        let reportPrefix = "mobile/v1/"
        let listed = try await listObjects(prefix: reportPrefix)
        let candidate = listed.objects
            .filter { item in
                guard item.key.hasPrefix(reportPrefix) else { return false }
                let filename = item.key.dropFirst(reportPrefix.count)
                return !filename.contains("/")
                    && filename.hasPrefix("report-")
                    && filename.hasSuffix(".json")
                    && filename.count > "report-.json".count
            }
            .sorted { lhs, rhs in
                let leftDate = lhs.lastModified ?? .distantPast
                let rightDate = rhs.lastModified ?? .distantPast
                if leftDate != rightDate {
                    return leftDate > rightDate
                }
                return lhs.key > rhs.key
            }
            .first
        if let candidate {
            do {
                _ = try await getObject(candidate.key)
            } catch S3ClientError.notFound {
                return
            }
        }
    }

    // MARK: - Transport & Clock-Skew Healing

    private func send(
        method: String,
        key: String?,
        queryItems: [(String, String)],
        body: Data?,
        contentType: String?,
        extraHeaders: [(String, String)] = []
    ) async throws -> Data {
        let (data, _) = try await sendReturningResponse(
            method: method,
            key: key,
            queryItems: queryItems,
            body: body,
            contentType: contentType,
            extraHeaders: extraHeaders
        )
        return data
    }

    private func sendReturningResponse(
        method: String,
        key: String?,
        queryItems: [(String, String)],
        body: Data?,
        contentType: String?,
        extraHeaders: [(String, String)]
    ) async throws -> (Data, HTTPURLResponse) {
        guard config.isComplete else {
            throw S3ClientError.invalidConfig("Incomplete settings")
        }

        for attempt in 0..<2 {
            let localNow = nowProvider()
            let usedOffset = clockSkewOffset.get()
            let signingDate = localNow.addingTimeInterval(usedOffset)

            let request = try buildSignedRequest(
                method: method,
                key: key,
                queryItems: queryItems,
                body: body,
                contentType: contentType,
                extraHeaders: extraHeaders,
                date: signingDate
            )

            let data: Data
            let response: HTTPURLResponse
            do {
                (data, response) = try await transport(request)
            } catch let error as S3ClientError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlError as URLError {
                throw S3ClientError.network(Self.safeNetworkReason(for: urlError))
            } catch {
                throw S3ClientError.network("Request failed")
            }

            if (200...299).contains(response.statusCode) {
                return (data, response)
            }

            let errorCode = Self.parseErrorCode(from: data)
            if attempt == 0 && response.statusCode == 403 {
                let headerDate = response.value(forHTTPHeaderField: "Date").flatMap(Self.parseHTTPDate)
                let serverDate = headerDate ?? Self.parseServerTime(from: data)
                let isSkewCode = errorCode == "RequestTimeTooSkewed"
                let isDateSkewed = headerDate.map {
                    abs($0.timeIntervalSince(signingDate)) > Self.clockSkewThreshold
                } ?? false
                if (isSkewCode || isDateSkewed), let serverDate {
                    clockSkewOffset.set(serverDate.timeIntervalSince(nowProvider()))
                    continue
                }
            }

            throw Self.mapError(statusCode: response.statusCode, errorCode: errorCode)
        }

        throw S3ClientError.invalidResponse
    }

    // MARK: - SigV4 Signing

    private func buildSignedRequest(
        method: String,
        key: String?,
        queryItems: [(String, String)],
        body: Data?,
        contentType: String?,
        extraHeaders: [(String, String)] = [],
        date: Date
    ) throws -> URLRequest {
        guard var components = URLComponents(string: config.endpoint),
              let scheme = components.scheme?.lowercased(),
              let baseHost = components.host,
              !baseHost.isEmpty
        else {
            throw S3ClientError.invalidConfig("Invalid endpoint URL")
        }

        let basePathSegments = components.path.split(separator: "/").map(String.init)
        let keySegments = key.map { $0.split(separator: "/").map(String.init) } ?? []

        let requestHost: String
        let pathSegments: [String]
        switch config.addressingStyle {
        case .virtualHosted:
            requestHost = "\(config.bucket).\(baseHost)"
            pathSegments = basePathSegments + keySegments
        case .path:
            requestHost = baseHost
            pathSegments = basePathSegments + [config.bucket] + keySegments
        }

        components.scheme = scheme
        components.host = requestHost

        let canonicalURI: String
        if pathSegments.isEmpty {
            canonicalURI = "/"
        } else {
            canonicalURI = "/" + pathSegments.map { Self.uriEncode($0, encodeSlash: true) }.joined(separator: "/")
        }
        components.percentEncodedPath = canonicalURI

        let canonicalQuery = queryItems
            .map { (Self.uriEncode($0.0, encodeSlash: true), Self.uriEncode($0.1, encodeSlash: true)) }
            .sorted { lhs, rhs in
                if lhs.0 != rhs.0 { return lhs.0 < rhs.0 }
                return lhs.1 < rhs.1
            }
            .map { "\($0.0)=\($0.1)" }
            .joined(separator: "&")
        components.percentEncodedQuery = canonicalQuery.isEmpty ? nil : canonicalQuery

        guard let url = components.url else {
            throw S3ClientError.invalidConfig("Invalid request URL")
        }

        let hostHeader: String
        if let port = components.port,
           !((scheme == "https" && port == 443) || (scheme == "http" && port == 80)) {
            hostHeader = "\(requestHost.lowercased()):\(port)"
        } else {
            hostHeader = requestHost.lowercased()
        }

        let payloadHash: String
        if let body, !body.isEmpty {
            payloadHash = Self.sha256Hex(body)
        } else {
            payloadHash = Self.emptyPayloadSHA256
        }

        let (amzDate, dateStamp) = Self.sigV4Timestamps(for: date)
        let region = config.region.isEmpty ? "us-east-1" : config.region
        let credentialScope = "\(dateStamp)/\(region)/s3/aws4_request"

        var headerPairs: [(String, String)] = [
            ("host", hostHeader),
            ("x-amz-content-sha256", payloadHash),
            ("x-amz-date", amzDate),
        ]
        if let contentType, !contentType.isEmpty {
            headerPairs.append(("content-type", contentType.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        var sanitizedExtraHeaders: [(String, String)] = []
        for (rawName, rawValue) in extraHeaders {
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !value.isEmpty else { continue }
            headerPairs.append((name, value))
            sanitizedExtraHeaders.append((name, value))
        }
        headerPairs.sort { $0.0 < $1.0 }

        let canonicalHeaders = headerPairs
            .map { "\($0.0):\($0.1)\n" }
            .joined()
        let signedHeaders = headerPairs
            .map(\.0)
            .joined(separator: ";")

        let canonicalRequest = [
            method,
            canonicalURI,
            canonicalQuery,
            canonicalHeaders,
            signedHeaders,
            payloadHash,
        ].joined(separator: "\n")

        let stringToSign = [
            "AWS4-HMAC-SHA256",
            amzDate,
            credentialScope,
            Self.sha256Hex(Data(canonicalRequest.utf8)),
        ].joined(separator: "\n")

        let kDate = Self.hmacSHA256(key: Data(("AWS4" + config.secretAccessKey).utf8), message: dateStamp)
        let kRegion = Self.hmacSHA256(key: kDate, message: region)
        let kService = Self.hmacSHA256(key: kRegion, message: "s3")
        let kSigning = Self.hmacSHA256(key: kService, message: "aws4_request")
        let signature = Self.hexString(Self.hmacSHA256(key: kSigning, message: stringToSign))

        let authorization =
            "AWS4-HMAC-SHA256 Credential=\(config.accessKeyID)/\(credentialScope), " +
            "SignedHeaders=\(signedHeaders), Signature=\(signature)"

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        request.setValue(hostHeader, forHTTPHeaderField: "Host")
        request.setValue(amzDate, forHTTPHeaderField: "x-amz-date")
        request.setValue(payloadHash, forHTTPHeaderField: "x-amz-content-sha256")
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        if let contentType, !contentType.isEmpty {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        for (name, value) in sanitizedExtraHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }
        if let body {
            request.httpBody = body
        }
        return request
    }

    // MARK: - Key & Prefix Helpers

    private func joinedObjectKey(for relativePath: String) throws -> String {
        let segments = relativePath.split(separator: "/").map(String.init)
        guard !segments.isEmpty else {
            throw S3ClientError.invalidConfig("Empty object path")
        }
        let cleanRelative = segments.joined(separator: "/")
        if config.prefix.isEmpty {
            return cleanRelative
        }
        return config.prefix + "/" + cleanRelative
    }

    private func joinedListPrefix(for relativePrefix: String) -> String {
        let hasTrailingSlash = relativePrefix.hasSuffix("/")
        let segments = relativePrefix.split(separator: "/").map(String.init)
        let cleanRelative = segments.joined(separator: "/")

        if config.prefix.isEmpty {
            if cleanRelative.isEmpty {
                return ""
            }
            return hasTrailingSlash ? cleanRelative + "/" : cleanRelative
        }
        if cleanRelative.isEmpty {
            return config.prefix + "/"
        }
        let joined = config.prefix + "/" + cleanRelative
        return hasTrailingSlash ? joined + "/" : joined
    }

    private func stripConfiguredPrefix(_ fullKey: String) -> String? {
        guard !config.prefix.isEmpty else { return fullKey }
        let expectedPrefix = config.prefix + "/"
        guard fullKey.hasPrefix(expectedPrefix) else { return nil }
        return String(fullKey.dropFirst(expectedPrefix.count))
    }

    // MARK: - Crypto & Encoding

    static func uriEncode(_ value: String, encodeSlash: Bool) -> String {
        var encoded = ""
        encoded.reserveCapacity(value.utf8.count)
        for byte in value.utf8 {
            if Self.isUnreservedRFC3986(byte) {
                encoded.append(Character(UnicodeScalar(byte)))
            } else if !encodeSlash && byte == 0x2F {
                encoded.append("/")
            } else {
                encoded.append(String(format: "%%%02X", byte))
            }
        }
        return encoded
    }

    private static func isUnreservedRFC3986(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A) // A-Z
            || (byte >= 0x61 && byte <= 0x7A) // a-z
            || (byte >= 0x30 && byte <= 0x39) // 0-9
            || byte == 0x2D // -
            || byte == 0x5F // _
            || byte == 0x2E // .
            || byte == 0x7E // ~
    }

    private static func sha256Hex(_ data: Data) -> String {
        hexString(SHA256.hash(data: data))
    }

    private static func hmacSHA256(key: Data, message: String) -> Data {
        let symmetricKey = SymmetricKey(data: key)
        let mac = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: symmetricKey)
        return Data(mac)
    }

    private static func hexString<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func sigV4Timestamps(for date: Date) -> (amzDate: String, dateStamp: String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let amzDate = formatter.string(from: date)
        let dateStamp = String(amzDate.prefix(8))
        return (amzDate, dateStamp)
    }

    private static func parseHTTPDate(_ headerValue: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(abbreviation: "GMT") ?? TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: headerValue.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: - Error Mapping & XML Parsing

    private static func mapError(statusCode: Int, errorCode: String) -> S3ClientError {
        if errorCode == "NoSuchBucket" {
            return .bucketNotFound
        }
        switch statusCode {
        case 401, 403:
            return .unauthorized(errorCode)
        case 404:
            return .notFound
        default:
            return .httpStatus(statusCode, errorCode)
        }
    }

    private static func safeNetworkReason(for error: URLError) -> String {
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
            return "Offline"
        case .timedOut:
            return "Timed out"
        case .cannotFindHost, .dnsLookupFailed:
            return "Host not found"
        case .cannotConnectToHost:
            return "Could not connect to server"
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
            return "TLS certificate error"
        case .cancelled:
            return "Cancelled"
        default:
            return "Connection failed"
        }
    }

    private static func parseErrorCode(from data: Data) -> String {
        guard !data.isEmpty, let raw = S3ErrorXMLParser.parseElement("Code", from: data) else {
            return ""
        }
        let filtered = raw.unicodeScalars.filter { scalar in
            CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_"
        }
        return String(String.UnicodeScalarView(filtered.prefix(64)))
    }

    private static func parseServerTime(from data: Data) -> Date? {
        guard !data.isEmpty, let raw = S3ErrorXMLParser.parseElement("ServerTime", from: data) else {
            return nil
        }
        if let date = try? Date(raw, strategy: .iso8601) {
            return date
        }
        return try? Date(raw, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}

// MARK: - Thread-safe Offset Box

private final class LockedTimeOffset: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval

    init(_ value: TimeInterval) {
        self.value = value
    }

    func get() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        value = newValue
    }
}

// MARK: - XML Parsers

private struct ListObjectsPage {
    var objects: [S3ListedObject] = []
    var commonPrefixes: [String] = []
    var isTruncated: Bool = false
    var nextContinuationToken: String?
}

private final class ListObjectsXMLParser: NSObject, XMLParserDelegate {
    private var page = ListObjectsPage()
    private var elementStack: [String] = []
    private var currentText = ""
    private var currentContentsKey: String?
    private var currentContentsLastModified: Date?
    private var sawRootElement = false

    private nonisolated(unsafe) static let isoFractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private nonisolated(unsafe) static let isoPlainFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func parse(_ data: Data) throws -> ListObjectsPage {
        let delegate = ListObjectsXMLParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse(), delegate.sawRootElement else {
            throw S3ClientError.invalidResponse
        }
        return delegate.page
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let localName = Self.localName(elementName)
        if localName == "ListBucketResult" {
            sawRootElement = true
        } else if localName == "Contents" {
            currentContentsKey = nil
            currentContentsLastModified = nil
        }
        elementStack.append(localName)
        currentText = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText.append(string)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let localName = Self.localName(elementName)
        let parent = elementStack.count >= 2 ? elementStack[elementStack.count - 2] : nil

        if localName == "Key" && parent == "Contents" {
            currentContentsKey = currentText
        } else if localName == "LastModified" && parent == "Contents" {
            let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            currentContentsLastModified = Self.isoFractionalFormatter.date(from: trimmed)
                ?? Self.isoPlainFormatter.date(from: trimmed)
        } else if localName == "Contents" && parent == "ListBucketResult" {
            if let key = currentContentsKey {
                page.objects.append(S3ListedObject(key: key, lastModified: currentContentsLastModified))
            }
            currentContentsKey = nil
            currentContentsLastModified = nil
        } else if localName == "Prefix" && parent == "CommonPrefixes" {
            page.commonPrefixes.append(currentText)
        } else if localName == "IsTruncated" && parent == "ListBucketResult" {
            page.isTruncated = currentText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true"
        } else if localName == "NextContinuationToken" && parent == "ListBucketResult" {
            let token = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !token.isEmpty {
                page.nextContinuationToken = token
            }
        }

        if !elementStack.isEmpty {
            elementStack.removeLast()
        }
        currentText = ""
    }

    private static func localName(_ name: String) -> String {
        if let colon = name.lastIndex(of: ":") {
            return String(name[name.index(after: colon)...])
        }
        return name
    }
}

private final class S3ErrorXMLParser: NSObject, XMLParserDelegate {
    private let targetElement: String
    private var capturing = false
    private var currentText = ""
    private var capturedValue: String?

    private init(targetElement: String) {
        self.targetElement = targetElement
    }

    static func parseElement(_ element: String, from data: Data) -> String? {
        let delegate = S3ErrorXMLParser(targetElement: element)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else { return nil }
        return delegate.capturedValue?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let localName: String
        if let colon = elementName.lastIndex(of: ":") {
            localName = String(elementName[elementName.index(after: colon)...])
        } else {
            localName = elementName
        }
        if localName == targetElement && capturedValue == nil {
            capturing = true
            currentText = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if capturing {
            currentText.append(string)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        if capturing {
            capturedValue = currentText
            capturing = false
            currentText = ""
        }
    }
}
