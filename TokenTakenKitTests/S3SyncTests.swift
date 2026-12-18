import CryptoKit
import XCTest
@testable import TokenTakenKit

final class S3SyncTests: XCTestCase {
    private var directory: URL!
    private let local = Device(id: "device-a", name: "Desk Mac")
    private let other = Device(id: "device-b", name: "Travel Mac")
    private let account = Device(
        id: "account-cursor-0123456789abcdef0123456789abcdef",
        name: "Cursor (account)",
        kind: .account
    )
    private let accountShortID = "0123456789abcdef0123456789abcdef"
    private var now: Date { ISO8601DateFormatter().date(from: "2026-11-09T10:30:00Z")! }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: - Fixtures

    private func baseConfig(
        preset: S3ProviderPreset = .cloudflareR2,
        endpoint: String = "https://acct123.r2.cloudflarestorage.com",
        region: String = "",
        bucket: String = "usage-bucket",
        prefix: String = S3SyncConfig.defaultObjectPrefix,
        addressingStyle: S3AddressingStyle? = nil,
        accessKeyID: String = "AKIAEXAMPLE123",
        secretAccessKey: String = "secret-key-example-456"
    ) -> S3SyncConfig {
        S3SyncConfig(
            preset: preset,
            endpoint: endpoint,
            region: region,
            bucket: bucket,
            prefix: prefix,
            addressingStyle: addressingStyle,
            accessKeyID: accessKeyID,
            secretAccessKey: secretAccessKey
        )
    }

    private func record(
        deviceID: String,
        source: String = "claude",
        day: String = "2026-11-09",
        model: String = "model-a",
        input: Int64 = 100
    ) -> UsageRecord {
        UsageRecord(
            day: day,
            timeZoneID: "Asia/Shanghai",
            deviceID: deviceID,
            sourceID: source,
            modelID: model,
            rawModelID: "Raw-" + model,
            counts: TokenCounts(input: input, cacheRead: 20, cacheWrite: 10, output: 30, reasoning: 5, uncategorized: 7),
            eventCount: 3
        )
    }

    private func hour(deviceID: String, source: String = "claude", offset: Int = 0) -> HourlyUsage {
        let start = Calendar.current.dateInterval(of: .hour, for: now)!.start
        return HourlyUsage(
            hourStart: start.addingTimeInterval(Double(offset) * 3_600),
            deviceID: deviceID,
            sourceID: source,
            counts: TokenCounts(input: 2, output: 3, uncategorized: 1),
            eventCount: 2,
            reasoningKnown: false
        )
    }

    private func makeClient(
        config: S3SyncConfig? = nil,
        bucket: MockS3Bucket,
        clock: @escaping @Sendable () -> Date = { ISO8601DateFormatter().date(from: "2026-11-09T10:30:00Z")! }
    ) -> S3ObjectClient {
        let resolved = config ?? baseConfig()
        return S3ObjectClient(config: resolved, now: clock, transport: bucket.makeTransport(for: resolved))
    }

    // MARK: - 1. Preset & URL Smart Normalization

    func testProviderPresetsDefaultsAndPlaceholders() {
        XCTAssertEqual(S3ProviderPreset.cloudflareR2.defaultAddressingStyle, .path)
        XCTAssertEqual(S3ProviderPreset.aliyunOSS.defaultAddressingStyle, .virtualHosted)
        XCTAssertEqual(S3ProviderPreset.tencentCOS.defaultAddressingStyle, .virtualHosted)
        XCTAssertEqual(S3ProviderPreset.backblazeB2.defaultAddressingStyle, .path)
        XCTAssertEqual(S3ProviderPreset.custom.defaultAddressingStyle, .path)

        XCTAssertEqual(S3ProviderPreset.cloudflareR2.endpointPlaceholder, "https://<account-id>.r2.cloudflarestorage.com")
        XCTAssertEqual(S3ProviderPreset.aliyunOSS.endpointPlaceholder, "https://oss-cn-hangzhou.aliyuncs.com")
        XCTAssertEqual(S3ProviderPreset.tencentCOS.endpointPlaceholder, "https://cos.ap-shanghai.myqcloud.com")
        XCTAssertEqual(S3ProviderPreset.backblazeB2.endpointPlaceholder, "https://s3.us-west-004.backblazeb2.com")
        XCTAssertEqual(S3ProviderPreset.custom.endpointPlaceholder, "https://s3.us-east-1.amazonaws.com")
    }

    func testSmartNormalizationSchemePathBucketHostAndPrefix() {
        // Auto-prepend https://, extract single-segment bucket from path when empty, trim prefix slashes
        let r2 = S3SyncConfig(
            preset: .cloudflareR2,
            endpoint: "  acct123.r2.cloudflarestorage.com/my-bucket/  ",
            region: "",
            bucket: " ",
            prefix: " /token-taken/ ",
            accessKeyID: " key ",
            secretAccessKey: " secret "
        )
        XCTAssertEqual(r2.endpoint, "https://acct123.r2.cloudflarestorage.com")
        XCTAssertEqual(r2.bucket, "my-bucket")
        XCTAssertEqual(r2.region, "auto")
        XCTAssertEqual(r2.prefix, "token-taken")
        XCTAssertEqual(r2.addressingStyle, .path)
        XCTAssertEqual(r2.accessKeyID, "key")
        XCTAssertEqual(r2.secretAccessKey, "secret")
        XCTAssertEqual(r2.endpointHost, "acct123.r2.cloudflarestorage.com")
        XCTAssertEqual(r2.displaySummary, "my-bucket · acct123.r2.cloudflarestorage.com")
        XCTAssertTrue(r2.isComplete)

        // Strip leading '<bucket>.' case-insensitively on virtual-hosted endpoints and infer region
        let aliyun = S3SyncConfig(
            preset: .aliyunOSS,
            endpoint: "https://My-Bucket.oss-cn-hangzhou.aliyuncs.com/",
            bucket: "my-bucket",
            prefix: "///",
            accessKeyID: "ak",
            secretAccessKey: "sk"
        )
        XCTAssertEqual(aliyun.endpoint, "https://oss-cn-hangzhou.aliyuncs.com")
        XCTAssertEqual(aliyun.region, "oss-cn-hangzhou")
        XCTAssertEqual(aliyun.addressingStyle, .virtualHosted)
        XCTAssertEqual(aliyun.prefix, "")

        let tencent = S3SyncConfig(
            preset: .tencentCOS,
            endpoint: "https://my-bucket-1250000000.cos.ap-shanghai.myqcloud.com",
            bucket: "my-bucket-1250000000",
            accessKeyID: "ak",
            secretAccessKey: "sk"
        )
        XCTAssertEqual(tencent.endpoint, "https://cos.ap-shanghai.myqcloud.com")
        XCTAssertEqual(tencent.region, "ap-shanghai")
        XCTAssertEqual(tencent.addressingStyle, .virtualHosted)

        let b2 = S3SyncConfig(
            preset: .backblazeB2,
            endpoint: "s3.us-west-004.backblazeb2.com",
            bucket: "b2-bucket",
            accessKeyID: "ak",
            secretAccessKey: "sk"
        )
        XCTAssertEqual(b2.endpoint, "https://s3.us-west-004.backblazeb2.com")
        XCTAssertEqual(b2.region, "us-west-004")
        XCTAssertEqual(b2.addressingStyle, .path)

        // Custom auto-picks virtualHosted for amazonaws/aliyuncs/myqcloud and infers AWS region
        let customAWS = S3SyncConfig(
            preset: .custom,
            endpoint: "https://s3.ap-northeast-1.amazonaws.com",
            bucket: "aws-bucket",
            accessKeyID: "ak",
            secretAccessKey: "sk"
        )
        XCTAssertEqual(customAWS.addressingStyle, .virtualHosted)
        XCTAssertEqual(customAWS.region, "ap-northeast-1")

        let customExplicitPath = S3SyncConfig(
            preset: .custom,
            endpoint: "https://s3.us-west-2.amazonaws.com",
            bucket: "aws-bucket",
            addressingStyle: .path,
            accessKeyID: "ak",
            secretAccessKey: "sk"
        )
        XCTAssertEqual(customExplicitPath.addressingStyle, .path)
        XCTAssertEqual(customExplicitPath.normalized().addressingStyle, .path)

        let customMinIO = S3SyncConfig(
            preset: .custom,
            endpoint: "http://192.168.1.20:9000",
            bucket: "minio-bucket",
            accessKeyID: "ak",
            secretAccessKey: "sk"
        )
        XCTAssertEqual(customMinIO.addressingStyle, .path)
        XCTAssertEqual(customMinIO.region, "us-east-1")
        XCTAssertTrue(customMinIO.isComplete)
    }

    func testIsCompleteValidatesSchemeAndLocalLANRules() {
        XCTAssertTrue(baseConfig(endpoint: "https://example.com").isComplete)
        XCTAssertTrue(baseConfig(endpoint: "http://localhost:9000").isComplete)
        XCTAssertTrue(baseConfig(endpoint: "http://127.0.0.1:9000").isComplete)
        XCTAssertTrue(baseConfig(endpoint: "http://10.0.0.5:9000").isComplete)
        XCTAssertTrue(baseConfig(endpoint: "http://172.16.0.5:9000").isComplete)
        XCTAssertTrue(baseConfig(endpoint: "http://192.168.1.5:9000").isComplete)
        XCTAssertTrue(baseConfig(endpoint: "http://nas.local:9000").isComplete)

        XCTAssertFalse(baseConfig(endpoint: "http://s3.amazonaws.com").isComplete)
        XCTAssertFalse(baseConfig(endpoint: "http://172.32.0.1:9000").isComplete)
        XCTAssertFalse(baseConfig(endpoint: "ftp://example.com").isComplete)
        XCTAssertFalse(baseConfig(endpoint: "").isComplete)
        XCTAssertFalse(baseConfig(bucket: "").isComplete)
        XCTAssertFalse(baseConfig(accessKeyID: "").isComplete)
        XCTAssertFalse(baseConfig(secretAccessKey: "").isComplete)
    }

    // MARK: - 2. SyncKey Codec

    func testSyncKeyRoundTripsRawAndDeepLink() throws {
        let original = baseConfig(
            preset: .aliyunOSS,
            endpoint: "https://oss-cn-hangzhou.aliyuncs.com",
            region: "oss-cn-hangzhou",
            bucket: "team-bucket",
            prefix: "custom/prefix",
            addressingStyle: .virtualHosted,
            accessKeyID: "LTAI5tExampleKey",
            secretAccessKey: "SuperSecret+/=Key!"
        )
        let encoded = try original.encodedSyncKey()
        XCTAssertTrue(encoded.hasPrefix(S3SyncConfig.syncKeyPrefix))
        let body = String(encoded.dropFirst(S3SyncConfig.syncKeyPrefix.count))
        XCTAssertFalse(body.contains("+"))
        XCTAssertFalse(body.contains("/"))
        XCTAssertFalse(body.contains("="))

        let decodedRaw = try S3SyncConfig.decodeSyncKey("  \(encoded)\n ")
        XCTAssertEqual(decodedRaw, original)

        let deepLink = "tokentaken://sync?key=\(encoded)"
        let decodedLink = try S3SyncConfig.decodeSyncKey(deepLink)
        XCTAssertEqual(decodedLink, original)
    }

    func testSyncKeyErrors() throws {
        XCTAssertThrowsError(try S3SyncConfig.decodeSyncKey("   ")) { error in
            XCTAssertEqual(error as? S3SyncKeyError, .empty)
        }
        XCTAssertThrowsError(try S3SyncConfig.decodeSyncKey("not-a-key")) { error in
            XCTAssertEqual(error as? S3SyncKeyError, .invalidFormat)
        }
        XCTAssertThrowsError(try S3SyncConfig.decodeSyncKey("tokentaken://sync?other=1")) { error in
            XCTAssertEqual(error as? S3SyncKeyError, .invalidFormat)
        }
        XCTAssertThrowsError(try S3SyncConfig.decodeSyncKey("ttsync2:eyJ2IjoyfQ")) { error in
            XCTAssertEqual(error as? S3SyncKeyError, .unsupportedVersion(2))
        }

        // JSON v: 2 inside ttsync1: prefix
        let v2JSON = Data(#"{"v":2,"p":"custom","e":"https://example.com","r":"us-east-1","b":"b","x":"","s":"path","k":"k","sk":"sk"}"#.utf8)
        let v2B64 = v2JSON.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        XCTAssertThrowsError(try S3SyncConfig.decodeSyncKey("ttsync1:\(v2B64)")) { error in
            XCTAssertEqual(error as? S3SyncKeyError, .unsupportedVersion(2))
        }

        // Incomplete config on encode and decode
        let incomplete = baseConfig(secretAccessKey: "")
        XCTAssertThrowsError(try incomplete.encodedSyncKey()) { error in
            XCTAssertEqual(error as? S3SyncKeyError, .incompleteConfig)
        }

        let incompleteJSON = Data(#"{"v":1,"p":"custom","e":"http://public.example.com","r":"us-east-1","b":"b","x":"","s":"path","k":"k","sk":"sk"}"#.utf8)
        let incompleteB64 = incompleteJSON.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        XCTAssertThrowsError(try S3SyncConfig.decodeSyncKey("ttsync1:\(incompleteB64)")) { error in
            XCTAssertEqual(error as? S3SyncKeyError, .incompleteConfig)
        }
    }

    // MARK: - 3. SigV4 Header & Query Signing + List Pagination + Probe

    func testSigV4PathStylePutAndVirtualHostedQuerySigning() async throws {
        let fixedDate = ISO8601DateFormatter().date(from: "2026-11-09T10:30:00Z")!

        // Path-style PUT
        let pathBucket = MockS3Bucket()
        let pathConfig = baseConfig(
            preset: .cloudflareR2,
            endpoint: "https://acct123.r2.cloudflarestorage.com",
            bucket: "my-bucket",
            prefix: "token-taken",
            addressingStyle: .path,
            accessKeyID: "AKIA_TEST",
            secretAccessKey: "SECRET_TEST"
        )
        let pathClient = makeClient(config: pathConfig, bucket: pathBucket, clock: { fixedDate })
        let payload = Data(#"{"ok":true}"#.utf8)
        try await pathClient.putObject(payload, to: "v1/devices/device-a/device.json")

        let putReq = try XCTUnwrap(pathBucket.requests.last)
        XCTAssertEqual(putReq.method, "PUT")
        XCTAssertEqual(putReq.url.absoluteString, "https://acct123.r2.cloudflarestorage.com/my-bucket/token-taken/v1/devices/device-a/device.json")
        XCTAssertEqual(putReq.headers["Host"], "acct123.r2.cloudflarestorage.com")
        XCTAssertEqual(putReq.headers["x-amz-date"], "20261109T103000Z")
        let expectedPayloadHash = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(putReq.headers["x-amz-content-sha256"], expectedPayloadHash)

        let putAuth = try XCTUnwrap(putReq.headers["Authorization"])
        let expectedPutSig = expectedSigV4Signature(
            method: "PUT",
            canonicalURI: "/my-bucket/token-taken/v1/devices/device-a/device.json",
            canonicalQuery: "",
            headers: [
                ("content-type", "application/json"),
                ("host", "acct123.r2.cloudflarestorage.com"),
                ("x-amz-content-sha256", expectedPayloadHash),
                ("x-amz-date", "20261109T103000Z"),
            ],
            payloadHash: expectedPayloadHash,
            amzDate: "20261109T103000Z",
            dateStamp: "20261109",
            region: "auto",
            secretKey: "SECRET_TEST"
        )
        XCTAssertEqual(
            putAuth,
            "AWS4-HMAC-SHA256 Credential=AKIA_TEST/20261109/auto/s3/aws4_request, " +
            "SignedHeaders=content-type;host;x-amz-content-sha256;x-amz-date, Signature=\(expectedPutSig)"
        )

        // Virtual-hosted GET listKeys with sorted RFC 3986 query encoding
        let vhBucket = MockS3Bucket()
        let vhConfig = baseConfig(
            preset: .aliyunOSS,
            endpoint: "https://oss-cn-hangzhou.aliyuncs.com",
            bucket: "team-bucket",
            prefix: "token-taken",
            addressingStyle: .virtualHosted,
            accessKeyID: "AKIA_VH",
            secretAccessKey: "SECRET_VH"
        )
        let vhClient = makeClient(config: vhConfig, bucket: vhBucket, clock: { fixedDate })
        _ = try await vhClient.listKeys(prefix: "v1/devices/", delimiter: "/")

        let listReq = try XCTUnwrap(vhBucket.requests.last)
        XCTAssertEqual(listReq.method, "GET")
        XCTAssertEqual(listReq.headers["Host"], "team-bucket.oss-cn-hangzhou.aliyuncs.com")
        XCTAssertEqual(
            listReq.url.absoluteString,
            "https://team-bucket.oss-cn-hangzhou.aliyuncs.com/?delimiter=%2F&list-type=2&prefix=token-taken%2Fv1%2Fdevices%2F"
        )
        let emptyHash = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        XCTAssertEqual(listReq.headers["x-amz-content-sha256"], emptyHash)
        let expectedListSig = expectedSigV4Signature(
            method: "GET",
            canonicalURI: "/",
            canonicalQuery: "delimiter=%2F&list-type=2&prefix=token-taken%2Fv1%2Fdevices%2F",
            headers: [
                ("host", "team-bucket.oss-cn-hangzhou.aliyuncs.com"),
                ("x-amz-content-sha256", emptyHash),
                ("x-amz-date", "20261109T103000Z"),
            ],
            payloadHash: emptyHash,
            amzDate: "20261109T103000Z",
            dateStamp: "20261109",
            region: "oss-cn-hangzhou",
            secretKey: "SECRET_VH"
        )
        XCTAssertEqual(
            listReq.headers["Authorization"],
            "AWS4-HMAC-SHA256 Credential=AKIA_VH/20261109/oss-cn-hangzhou/s3/aws4_request, " +
            "SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=\(expectedListSig)"
        )
    }

    func testListKeysPaginationAndPrefixStrippingAndProbeConnection() async throws {
        let mock = MockS3Bucket(listPageSize: 1)
        mock.setObject(Data("1".utf8), key: "token-taken/mobile/v1/report-a.json")
        mock.setObject(Data("2".utf8), key: "token-taken/mobile/v1/report-b.json")
        mock.setObject(Data("3".utf8), key: "token-taken/v1/devices/device-a/device.json")
        mock.setObject(Data("4".utf8), key: "token-taken/v1/devices/device-b/device.json")

        let client = makeClient(bucket: mock)
        let mobileList = try await client.listKeys(prefix: "mobile/v1/")
        XCTAssertEqual(mobileList.keys, ["mobile/v1/report-a.json", "mobile/v1/report-b.json"])
        XCTAssertTrue(mobileList.commonPrefixes.isEmpty)
        XCTAssertEqual(mock.requests.count, 2) // 2 pages via continuation-token

        let deviceList = try await client.listKeys(prefix: "v1/devices/", delimiter: "/")
        XCTAssertTrue(deviceList.keys.isEmpty)
        XCTAssertEqual(deviceList.commonPrefixes, ["v1/devices/device-a/", "v1/devices/device-b/"])

        mock.clearRequests()
        try await client.probeConnection()
        XCTAssertEqual(mock.requests.map(\.method), ["GET", "GET", "PUT", "GET", "DELETE"])
        // Probe file was cleaned up
        XCTAssertTrue(mock.allKeys.filter { $0.contains(".probe-") }.isEmpty)
    }

    // MARK: - 4. Clock-Skew Auto-Healing & Safe Error Summaries

    func testClockSkew403AutoHealsAndReusesOffsetOnSubsequentRequests() async throws {
        let localClock = ISO8601DateFormatter().date(from: "2026-11-09T10:00:00Z")!
        let serverClock = ISO8601DateFormatter().date(from: "2026-11-09T10:15:00Z")! // +900s ahead
        let serverHTTPDate = "Mon, 09 Nov 2026 10:15:00 GMT"
        let mock = MockS3Bucket()
        mock.setObject(Data("hello".utf8), key: "token-taken/v1/test.json")

        mock.interceptor = { request in
            let amzDate = request.value(forHTTPHeaderField: "x-amz-date") ?? ""
            if amzDate == "20261109T100000Z" {
                let body = Data("<Error><Code>RequestTimeTooSkewed</Code><Message>Clock skew</Message></Error>".utf8)
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 403,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Date": serverHTTPDate]
                )!
                return (body, response)
            }
            return nil
        }

        let client = makeClient(bucket: mock, clock: { localClock })
        let data = try await client.getObject("v1/test.json")
        XCTAssertEqual(data, Data("hello".utf8))
        XCTAssertEqual(mock.requests.count, 2)
        XCTAssertEqual(mock.requests[0].headers["x-amz-date"], "20261109T100000Z")
        XCTAssertEqual(mock.requests[1].headers["x-amz-date"], "20261109T101500Z")

        // Subsequent request reuses the stored offset and succeeds on the first attempt
        mock.clearRequests()
        let second = try await client.getObject("v1/test.json")
        XCTAssertEqual(second, Data("hello".utf8))
        XCTAssertEqual(mock.requests.count, 1)
        XCTAssertEqual(mock.requests[0].headers["x-amz-date"], "20261109T101500Z")

        // Verify serverClock constant matches the retried timestamp
        XCTAssertEqual(serverClock.timeIntervalSince(localClock), 900)
    }

    func testClockSkewHealsOnDateHeaderOffOver300SecondsEvenWithoutSkewCode() async throws {
        let localClock = ISO8601DateFormatter().date(from: "2026-11-09T10:10:00Z")!
        let serverHTTPDate = "Mon, 09 Nov 2026 10:00:00 GMT" // -600s
        let mock = MockS3Bucket()
        mock.setObject(Data("ok".utf8), key: "token-taken/v1/a.json")

        mock.interceptor = { request in
            if request.value(forHTTPHeaderField: "x-amz-date") == "20261109T101000Z" {
                let body = Data("<Error><Code>SignatureDoesNotMatch</Code></Error>".utf8)
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 403,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Date": serverHTTPDate]
                )!
                return (body, response)
            }
            return nil
        }

        let client = makeClient(bucket: mock, clock: { localClock })
        let data = try await client.getObject("v1/a.json")
        XCTAssertEqual(data, Data("ok".utf8))
        XCTAssertEqual(mock.requests.count, 2)
        XCTAssertEqual(mock.requests[1].headers["x-amz-date"], "20261109T100000Z")
    }

    func testAccessDeniedWithoutSkewDoesNotRetryAndSummaryIsSafe() async {
        let localClock = ISO8601DateFormatter().date(from: "2026-11-09T10:00:00Z")!
        let mock = MockS3Bucket()
        mock.interceptor = { request in
            let body = Data("<Error><Code>AccessDenied</Code></Error>".utf8)
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 403,
                httpVersion: "HTTP/1.1",
                headerFields: ["Date": "Mon, 09 Nov 2026 10:00:05 GMT"]
            )!
            return (body, response)
        }

        let config = baseConfig(secretAccessKey: "super-secret-value-xyz")
        let client = makeClient(config: config, bucket: mock, clock: { localClock })
        do {
            _ = try await client.getObject("v1/devices/a/device.json")
            XCTFail("Expected unauthorized error")
        } catch let error as S3ClientError {
            XCTAssertEqual(error, .unauthorized("AccessDenied"))
            XCTAssertEqual(mock.requests.count, 1)
            XCTAssertFalse(error.userFacingSummary.contains("super-secret-value-xyz"))
            XCTAssertFalse(error.userFacingSummary.contains("https://"))
            XCTAssertTrue(error.userFacingSummary.contains("AccessDenied"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - 5. S3CredentialStore (0600 Atomic Persistence)

    func testCredentialStoreSavesWith0600PermissionsLoadsAndRemoves() throws {
        let url = directory.appendingPathComponent("nested/s3-sync.json")
        XCTAssertNil(S3CredentialStore.load(url: url))

        let config = baseConfig(endpoint: "acct123.r2.cloudflarestorage.com/", prefix: "/token-taken/")
        try S3CredentialStore.save(config, url: url)

        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o600)

        let loaded = try XCTUnwrap(S3CredentialStore.load(url: url))
        XCTAssertEqual(loaded, config.normalized())

        // Overwrite after loosening permissions still restores 0600
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        let updated = baseConfig(bucket: "second-bucket")
        try S3CredentialStore.save(updated, url: url)
        let updatedAttrs = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((updatedAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual(S3CredentialStore.load(url: url)?.bucket, "second-bucket")

        try S3CredentialStore.remove(url: url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        // Removing an absent file does not throw
        try S3CredentialStore.remove(url: url)
    }

    // MARK: - 6. S3Sync Write & ReadRemote

    func testS3SyncWriteSkipsUnchangedPayloadsAndWritesManifestLast() async throws {
        let mock = MockS3Bucket()
        let client = makeClient(bucket: mock)
        let accountRecord = record(deviceID: account.id, source: "cursor", day: "2026-11-09", input: 50)
        let store1 = S3FixtureStore(
            devices: [other, account],
            daily: [record(deviceID: other.id, day: "2026-11-09", input: 100), accountRecord],
            hours: [hour(deviceID: other.id)]
        )
        let health = [SourceHealth(sourceID: "cursor", lastSuccess: now, state: .ok)]

        try await S3Sync.write(local: store1, device: other, client: client, appVersion: "0.4.0", health: health, now: now)

        let firstPuts = mock.requests.filter { $0.method == "PUT" }.map { $0.url.path }
        XCTAssertEqual(firstPuts.last?.hasSuffix("/v1/devices/device-b/device.json"), true)
        XCTAssertEqual(firstPuts.count, 5) // usage-2026-11, hourly, account-usage-2026-11, account-hourly, device.json

        // Second write with identical daily & account payloads, changed hourly only
        mock.clearRequests()
        let changedHour = HourlyUsage(
            hourStart: hour(deviceID: other.id).hourStart,
            deviceID: other.id,
            sourceID: "claude",
            counts: TokenCounts(input: 99, output: 11),
            eventCount: 5,
            reasoningKnown: true
        )
        let store2 = S3FixtureStore(
            devices: [other, account],
            daily: [record(deviceID: other.id, day: "2026-11-09", input: 100), accountRecord],
            hours: [changedHour]
        )
        try await S3Sync.write(
            local: store2,
            device: other,
            client: client,
            appVersion: "0.4.0",
            health: health,
            now: now.addingTimeInterval(60)
        )

        let secondPuts = mock.requests.filter { $0.method == "PUT" }.map { $0.url.path }
        XCTAssertEqual(secondPuts.count, 2) // ONLY hourly.json and device.json!
        XCTAssertTrue(secondPuts[0].hasSuffix("/v1/devices/device-b/hourly.json"))
        XCTAssertTrue(secondPuts[1].hasSuffix("/v1/devices/device-b/device.json"))

        // Read back and verify full round-trip
        let remotes = try await S3Sync.readRemote(client: client, excludingDeviceID: local.id, now: now.addingTimeInterval(60))
        let remote = try XCTUnwrap(remotes.first)
        XCTAssertEqual(remote.device, other)
        XCTAssertEqual(remote.daily, [record(deviceID: other.id, day: "2026-11-09", input: 100)])
        XCTAssertEqual(remote.hourly, [changedHour])
        XCTAssertEqual(remote.status.state, .ok)
        XCTAssertEqual(remote.accounts.count, 1)
        XCTAssertEqual(remote.accounts.first?.device, account)
        XCTAssertEqual(remote.accounts.first?.daily, [accountRecord])
    }

    func testS3SyncWriteDeletesSupersededAccountFilesBeforeUpdatingManifest() async throws {
        let mock = MockS3Bucket()
        let client = makeClient(bucket: mock)
        let oldAccount = account
        let newAccount = Device(
            id: "account-cursor-fedcba9876543210fedcba9876543210",
            name: "Cursor (account)",
            kind: .account
        )
        let health = [SourceHealth(sourceID: "cursor", lastSuccess: now, state: .ok)]

        let store1 = S3FixtureStore(
            devices: [other, oldAccount],
            daily: [record(deviceID: other.id), record(deviceID: oldAccount.id, source: "cursor")],
            hours: [hour(deviceID: other.id)]
        )
        try await S3Sync.write(local: store1, device: other, client: client, appVersion: "0.4.0", health: health, now: now)
        XCTAssertNotNil(mock.object(forKey: "token-taken/v1/devices/device-b/account-\(accountShortID)-usage-2026-11.json"))

        mock.clearRequests()
        let store2 = S3FixtureStore(
            devices: [other, newAccount],
            daily: [record(deviceID: other.id), record(deviceID: newAccount.id, source: "cursor")],
            hours: [hour(deviceID: other.id)]
        )
        try await S3Sync.write(
            local: store2,
            device: other,
            client: client,
            appVersion: "0.4.0",
            health: health,
            now: now.addingTimeInterval(60),
            supersededAccountDeviceIDs: [oldAccount.id]
        )

        XCTAssertNil(mock.object(forKey: "token-taken/v1/devices/device-b/account-\(accountShortID)-usage-2026-11.json"))
        XCTAssertNil(mock.object(forKey: "token-taken/v1/devices/device-b/account-\(accountShortID)-hourly.json"))

        let mutations = mock.requests.filter { $0.method == "PUT" || $0.method == "DELETE" }
        XCTAssertEqual(mutations.last?.method, "PUT")
        XCTAssertTrue(mutations.last?.url.path.hasSuffix("/v1/devices/device-b/device.json") == true)
    }

    func testS3SyncWriteProtectsTombstoneUnsupportedSchemaAndTransientGetErrors() async throws {
        let mock = MockS3Bucket()
        let client = makeClient(bucket: mock)
        let store = S3FixtureStore(devices: [other], daily: [record(deviceID: other.id)], hours: [hour(deviceID: other.id)])

        // 1. Tombstoned device rejects write and is excluded from readRemote
        let tombstone = DeviceSyncSnapshot(device: other, appVersion: "0.4.0", lastWriteUTC: now, tombstone: true, files: [:])
        mock.setObject(try SyncSnapshot.encode(tombstone), key: "token-taken/v1/devices/device-b/device.json")

        do {
            try await S3Sync.write(local: store, device: other, client: client, appVersion: "0.4.0", now: now)
            XCTFail("Expected SyncError.tombstoned")
        } catch SyncError.tombstoned {
            // expected
        }
        let remotes = try await S3Sync.readRemote(client: client, excludingDeviceID: local.id, now: now)
        XCTAssertTrue(remotes.isEmpty)

        // 2. Unsupported schemaVersion rejects write
        mock.setObject(Data(#"{"schemaVersion":99}"#.utf8), key: "token-taken/v1/devices/device-b/device.json")
        do {
            try await S3Sync.write(local: store, device: other, client: client, appVersion: "0.4.0", now: now)
            XCTFail("Expected SyncError.unsupportedSchema")
        } catch SyncError.unsupportedSchema {
            // expected
        }

        // 3. 500 error on GET device.json rethrows and never overwrites
        mock.clearRequests()
        mock.interceptor = { request in
            if request.httpMethod == "GET" && request.url!.path.hasSuffix("/device.json") {
                return (
                    Data("<Error><Code>InternalError</Code></Error>".utf8),
                    HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
                )
            }
            return nil
        }
        do {
            try await S3Sync.write(local: store, device: other, client: client, appVersion: "0.4.0", now: now)
            XCTFail("Expected S3ClientError.httpStatus(500)")
        } catch S3ClientError.httpStatus(500, _) {
            XCTAssertTrue(mock.requests.filter { $0.method == "PUT" }.isEmpty)
        }
    }

    func testS3SyncReadRemoteThrowsOnRootListErrorAndReportsHashMismatchAndPartialReasons() async throws {
        let mock = MockS3Bucket()
        let client = makeClient(bucket: mock)

        // Root list error throws
        mock.interceptor = { request in
            return (
                Data("<Error><Code>NoSuchBucket</Code></Error>".utf8),
                HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!
            )
        }
        do {
            _ = try await S3Sync.readRemote(client: client, excludingDeviceID: local.id, now: now)
            XCTFail("Expected bucketNotFound")
        } catch S3ClientError.bucketNotFound {
            // expected
        }
        mock.interceptor = nil

        // Publish valid device with 2 months + account + health
        let rows = [
            record(deviceID: other.id, day: "2026-10-20", input: 50),
            record(deviceID: other.id, day: "2026-11-09", input: 100),
            record(deviceID: account.id, source: "cursor", day: "2026-11-09", input: 30),
        ]
        let store = S3FixtureStore(devices: [other, account], daily: rows, hours: [hour(deviceID: other.id)])
        let health = [
            SourceHealth(sourceID: "claude", lastSuccess: now, skippedRecords: 1, state: .ok),
            SourceHealth(sourceID: "cursor", lastSuccess: now, skippedRecords: 0, state: .ok),
        ]
        try await S3Sync.write(local: store, device: other, client: client, appVersion: "0.4.0", health: health, now: now)

        // Tamper with one monthly file -> SHA-256 mismatch drops ALL daily months, keeps hourly, marks .dailyUnavailable + .sourceSkipped
        mock.setObject(
            try SyncSnapshot.encode(DailySyncSnapshot(records: [record(deviceID: other.id, day: "2026-11-09", input: 999)])),
            key: "token-taken/v1/devices/device-b/usage-2026-11.json"
        )
        // Delete one account file -> marks .accountPending
        mock.removeObject(forKey: "token-taken/v1/devices/device-b/account-\(accountShortID)-usage-2026-11.json")

        let partialSnapshots = try await S3Sync.readRemote(client: client, excludingDeviceID: local.id, now: now)
        let partial = try XCTUnwrap(partialSnapshots.first)
        XCTAssertEqual(partial.status.state, .partial)
        XCTAssertEqual(partial.status.partialReasons, [.dailyUnavailable, .accountPending, .sourceSkipped])
        XCTAssertTrue(partial.daily.isEmpty)
        XCTAssertEqual(partial.hourly, [hour(deviceID: other.id)])
        XCTAssertTrue(partial.accounts.isEmpty)

        // Delete hourly.json too -> both record kinds unavailable -> .unavailable with empty partialReasons
        mock.removeObject(forKey: "token-taken/v1/devices/device-b/hourly.json")
        let unavailableSnapshots = try await S3Sync.readRemote(client: client, excludingDeviceID: local.id, now: now)
        let unavailable = try XCTUnwrap(unavailableSnapshots.first)
        XCTAssertEqual(unavailable.status.state, .unavailable)
        XCTAssertTrue(unavailable.status.partialReasons.isEmpty)
    }

    // MARK: - 7. MobileReportPublisher S3 Publish & Stop

    func testMobileReportPublisherPublishesAndStopsOnS3() async throws {
        let mock = MockS3Bucket()
        let client = makeClient(bucket: mock)
        let zone = TimeZone(identifier: "Asia/Shanghai")!
        let report = MobileReportBuilder.build(
            records: [record(deviceID: local.id, day: "2026-11-09", input: 42)],
            device: local,
            appVersion: "0.4.0",
            generatedAt: now,
            timeZone: zone
        )

        let publishStatus = await MobileReportPublisher.publishToS3(report, client: client, now: now)
        XCTAssertEqual(publishStatus, .published(now))

        let storedData = try XCTUnwrap(mock.object(forKey: "token-taken/mobile/v1/report-device-a.json"))
        XCTAssertEqual(try MobileReport.decode(storedData), report)

        let stopStatus = await MobileReportPublisher.stopOnS3(deviceId: local.id, client: client)
        XCTAssertEqual(stopStatus, .disabled)
        XCTAssertNil(mock.object(forKey: "token-taken/mobile/v1/report-device-a.json"))

        // Idempotent stop when already absent
        let secondStop = await MobileReportPublisher.stopOnS3(deviceId: local.id, client: client)
        XCTAssertEqual(secondStop, .disabled)
    }

    func testMobileReportPublisherS3ValidatesDeviceIDAndSizeBudget() async {
        let mock = MockS3Bucket()
        let client = makeClient(bucket: mock)

        let badDeviceReport = MobileReport(
            generatedAt: now,
            generator: MobileReport.Generator(deviceId: "../escape", displayName: "Bad", appVersion: "0.4.0"),
            timeZoneID: "UTC",
            coverage: MobileReport.Coverage(devices: []),
            totals: MobileReport.Totals(
                today: MobileReport.TokenSummary(total: 0, input: 0, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                last30Days: MobileReport.TokenSummary(total: 0, input: 0, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                thisMonth: MobileReport.TokenSummary(total: 0, input: 0, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                allTime: MobileReport.TokenSummary(total: 0, input: 0, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0)
            ),
            days: [],
            months: [],
            sources: []
        )
        let invalidPublish = await MobileReportPublisher.publishToS3(badDeviceReport, client: client, now: now)
        XCTAssertEqual(invalidPublish, .failed("Invalid device ID"))
        let invalidStop = await MobileReportPublisher.stopOnS3(deviceId: "../escape", client: client)
        XCTAssertEqual(invalidStop, .failed("Invalid device ID"))
        XCTAssertTrue(mock.requests.isEmpty)

        // Exceed 512 KiB encode budget
        let manyDays = (0..<20_000).map { MobileReport.Day(day: String(format: "2026-01-%05d", $0), total: Int64($0)) }
        let oversized = MobileReport(
            generatedAt: now,
            generator: MobileReport.Generator(deviceId: local.id, displayName: local.name, appVersion: "0.4.0"),
            timeZoneID: "UTC",
            coverage: MobileReport.Coverage(devices: []),
            totals: badDeviceReport.totals,
            days: manyDays,
            months: [],
            sources: []
        )
        let oversizedStatus = await MobileReportPublisher.publishToS3(oversized, client: client, now: now)
        XCTAssertEqual(oversizedStatus, .failed("Report exceeds the 512 KB limit"))
        XCTAssertTrue(mock.requests.isEmpty)
    }

    // MARK: - 8. Review Regressions (Interrupted Manifest, Read-Only Mobile Probe, Multi-Slash Prefix)

    func testS3SyncWriteRepairsPayloadAfterFailedManifestAndLocalRevert() async throws {
        let mock = MockS3Bucket()
        let client = makeClient(bucket: mock)
        let health = [SourceHealth(sourceID: "claude", lastSuccess: now, state: .ok)]

        // 1. Initial publish succeeds with input = 100 (hash_A) in both usage-2026-11.json and device.json
        let storeA = S3FixtureStore(
            devices: [other],
            daily: [record(deviceID: other.id, day: "2026-11-09", input: 100)],
            hours: [hour(deviceID: other.id)]
        )
        try await S3Sync.write(local: storeA, device: other, client: client, appVersion: "0.4.0", health: health, now: now)

        // 2. Next publish writes input = 200 (hash_B) to usage-2026-11.json, then fails on PUT device.json
        let storeB = S3FixtureStore(
            devices: [other],
            daily: [record(deviceID: other.id, day: "2026-11-09", input: 200)],
            hours: [hour(deviceID: other.id)]
        )
        mock.interceptor = { request in
            if request.httpMethod == "PUT" && request.url!.path.hasSuffix("/device.json") {
                return (
                    Data("<Error><Code>InternalError</Code></Error>".utf8),
                    HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
                )
            }
            return nil
        }
        do {
            try await S3Sync.write(
                local: storeB,
                device: other,
                client: client,
                appVersion: "0.4.0",
                health: health,
                now: now.addingTimeInterval(30)
            )
            XCTFail("Expected manifest PUT failure")
        } catch S3ClientError.httpStatus(500, _) {
            // expected: usage-2026-11.json now holds hash_B while device.json still references hash_A
        }
        mock.interceptor = nil

        // 3. Local store reverts back to input = 100 (hash_A); write must detect remote mismatch and re-upload usage-2026-11.json
        mock.clearRequests()
        try await S3Sync.write(
            local: storeA,
            device: other,
            client: client,
            appVersion: "0.4.0",
            health: health,
            now: now.addingTimeInterval(60)
        )
        let repairPuts = mock.requests.filter { $0.method == "PUT" }.map { $0.url.path }
        XCTAssertTrue(repairPuts.contains(where: { $0.hasSuffix("/v1/devices/device-b/usage-2026-11.json") }))

        let remotes = try await S3Sync.readRemote(client: client, excludingDeviceID: local.id, now: now.addingTimeInterval(60))
        let repaired = try XCTUnwrap(remotes.first)
        XCTAssertEqual(repaired.status.state, .ok)
        XCTAssertEqual(repaired.daily, [record(deviceID: other.id, day: "2026-11-09", input: 100)])
    }

    func testProbeReadOnlyMobileAccessNeverWritesOrDeletes() async throws {
        let mock = MockS3Bucket()
        // Reject any PUT or DELETE to simulate read-only mobile S3 credentials
        mock.interceptor = { request in
            if request.httpMethod == "PUT" || request.httpMethod == "DELETE" {
                return (
                    Data("<Error><Code>AccessDenied</Code></Error>".utf8),
                    HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!
                )
            }
            return nil
        }
        let client = makeClient(bucket: mock)

        // Empty bucket: succeeds with LIST only
        try await client.probeReadOnlyMobileAccess()
        XCTAssertTrue(mock.requests.allSatisfy { $0.method == "GET" })

        // Populated mobile report: verifies both LIST and GET without writing
        let zone = TimeZone(identifier: "UTC")!
        let report = MobileReportBuilder.build(
            records: [record(deviceID: local.id, day: "2026-11-09", input: 42)],
            device: local,
            appVersion: "0.4.0",
            generatedAt: now,
            timeZone: zone
        )
        mock.setObject(try MobileReport.makeEncoder().encode(report), key: "token-taken/mobile/v1/report-device-a.json")
        mock.clearRequests()

        try await client.probeReadOnlyMobileAccess()
        XCTAssertEqual(mock.requests.count, 2)
        XCTAssertTrue(mock.requests.allSatisfy { $0.method == "GET" })
        XCTAssertTrue(mock.requests.last?.url.path.hasSuffix("/mobile/v1/report-device-a.json") == true)
    }

    func testConsecutiveSlashesInPrefixNormalizeAndRoundTrip() async throws {
        let config = baseConfig(prefix: " //team///usage// ")
        XCTAssertEqual(config.prefix, "team/usage")

        let syncKey = try config.encodedSyncKey()
        let decoded = try S3SyncConfig.decodeSyncKey(syncKey)
        XCTAssertEqual(decoded.prefix, "team/usage")

        let mock = MockS3Bucket()
        let client = makeClient(config: config, bucket: mock)
        let store = S3FixtureStore(
            devices: [other],
            daily: [record(deviceID: other.id, day: "2026-11-09", input: 77)],
            hours: [hour(deviceID: other.id)]
        )
        let health = [SourceHealth(sourceID: "claude", lastSuccess: now, state: .ok)]
        try await S3Sync.write(local: store, device: other, client: client, appVersion: "0.4.0", health: health, now: now)

        let remotes = try await S3Sync.readRemote(client: client, excludingDeviceID: local.id, now: now)
        let remote = try XCTUnwrap(remotes.first)
        XCTAssertEqual(remote.daily, [record(deviceID: other.id, day: "2026-11-09", input: 77)])
    }

    // MARK: - 9. S3RemotePayloadCache & Bounded Concurrency

    func testPayloadCacheSkipsUnchangedPayloadGetsAndClearForcesRefetch() async throws {
        let mock = MockS3Bucket()
        let client = makeClient(bucket: mock)
        let octRecord = record(deviceID: other.id, day: "2026-10-20", input: 40)
        let novRecord = record(deviceID: other.id, day: "2026-11-09", input: 100)
        let deviceHour = hour(deviceID: other.id, offset: -1)
        let accountRecord = record(deviceID: account.id, source: "cursor", day: "2026-11-09", input: 55)
        let accountHour = hour(deviceID: account.id, source: "cursor", offset: -1)
        let store = S3FixtureStore(
            devices: [other, account],
            daily: [octRecord, novRecord, accountRecord],
            hours: [deviceHour, accountHour]
        )
        let health = [
            SourceHealth(sourceID: "claude", lastSuccess: now, state: .ok),
            SourceHealth(sourceID: "cursor", lastSuccess: now, state: .ok),
        ]
        try await S3Sync.write(local: store, device: other, client: client, appVersion: "0.4.0", health: health, now: now)

        let cache = S3RemotePayloadCache()
        mock.clearRequests()

        // First read populates cache with all 5 payload files (2 device months, 1 device hourly, 1 account month, 1 account hourly)
        let firstRemotes = try await S3Sync.readRemote(
            client: client,
            excludingDeviceID: local.id,
            now: now,
            payloadCache: cache
        )
        let first = try XCTUnwrap(firstRemotes.first)
        XCTAssertEqual(first.device, other)
        XCTAssertEqual(first.daily, [octRecord, novRecord])
        XCTAssertEqual(first.hourly, [deviceHour])
        XCTAssertEqual(first.status.state, .ok)
        XCTAssertEqual(first.accounts.count, 1)
        XCTAssertEqual(first.accounts.first?.device, account)
        XCTAssertEqual(first.accounts.first?.daily, [accountRecord])
        XCTAssertEqual(first.accounts.first?.hourly, [accountHour])
        XCTAssertEqual(cache.count, 5)

        let firstGetPaths = mock.requests.filter { $0.method == "GET" }.map { $0.url.path }
        XCTAssertTrue(firstGetPaths.contains(where: { $0.hasSuffix("/v1/devices/device-b/device.json") }))
        XCTAssertTrue(firstGetPaths.contains(where: { $0.hasSuffix("/v1/devices/device-b/usage-2026-10.json") }))
        XCTAssertTrue(firstGetPaths.contains(where: { $0.hasSuffix("/v1/devices/device-b/usage-2026-11.json") }))
        XCTAssertTrue(firstGetPaths.contains(where: { $0.hasSuffix("/v1/devices/device-b/hourly.json") }))
        XCTAssertTrue(firstGetPaths.contains(where: { $0.hasSuffix("/v1/devices/device-b/account-\(accountShortID)-usage-2026-11.json") }))
        XCTAssertTrue(firstGetPaths.contains(where: { $0.hasSuffix("/v1/devices/device-b/account-\(accountShortID)-hourly.json") }))

        // Second read with same cache only performs listKeys + GET device.json and skips all 5 payload GETs
        mock.clearRequests()
        let secondRemotes = try await S3Sync.readRemote(
            client: client,
            excludingDeviceID: local.id,
            now: now,
            payloadCache: cache
        )
        let second = try XCTUnwrap(secondRemotes.first)
        XCTAssertEqual(second.device, other)
        XCTAssertEqual(second.daily, [octRecord, novRecord])
        XCTAssertEqual(second.hourly, [deviceHour])
        XCTAssertEqual(second.status.state, .ok)
        XCTAssertEqual(second.accounts.count, 1)
        XCTAssertEqual(second.accounts.first?.daily, [accountRecord])
        XCTAssertEqual(second.accounts.first?.hourly, [accountHour])

        XCTAssertEqual(mock.requests.count, 2)
        XCTAssertTrue(mock.requests.contains(where: { ($0.url.query ?? "").contains("list-type=2") }))
        XCTAssertTrue(mock.requests.contains(where: { $0.url.path.hasSuffix("/v1/devices/device-b/device.json") }))

        // clear() forces fresh GETs for all 5 payload files
        cache.clear()
        XCTAssertEqual(cache.count, 0)
        mock.clearRequests()
        let thirdRemotes = try await S3Sync.readRemote(
            client: client,
            excludingDeviceID: local.id,
            now: now,
            payloadCache: cache
        )
        XCTAssertEqual(thirdRemotes.first?.daily, [octRecord, novRecord])
        XCTAssertEqual(cache.count, 5)
        let thirdGetPaths = mock.requests.filter { $0.method == "GET" }.map { $0.url.path }
        XCTAssertEqual(mock.requests.count, 7) // list + device.json + 5 payloads
        XCTAssertTrue(thirdGetPaths.contains(where: { $0.hasSuffix("/v1/devices/device-b/usage-2026-10.json") }))
        XCTAssertTrue(thirdGetPaths.contains(where: { $0.hasSuffix("/v1/devices/device-b/usage-2026-11.json") }))
        XCTAssertTrue(thirdGetPaths.contains(where: { $0.hasSuffix("/v1/devices/device-b/hourly.json") }))
        XCTAssertTrue(thirdGetPaths.contains(where: { $0.hasSuffix("/v1/devices/device-b/account-\(accountShortID)-usage-2026-11.json") }))
        XCTAssertTrue(thirdGetPaths.contains(where: { $0.hasSuffix("/v1/devices/device-b/account-\(accountShortID)-hourly.json") }))
    }

    func testPayloadCacheRefetchesChangedHashAndPrunesSupersededHash() async throws {
        let mock = MockS3Bucket()
        let client = makeClient(bucket: mock)
        let octRecord = record(deviceID: other.id, day: "2026-10-20", input: 40)
        let novRecordV1 = record(deviceID: other.id, day: "2026-11-09", input: 100)
        let deviceHour = hour(deviceID: other.id, offset: -1)
        let accountRecordV1 = record(deviceID: account.id, source: "cursor", day: "2026-11-09", input: 50)
        let accountHour = hour(deviceID: account.id, source: "cursor", offset: -1)
        let health = [
            SourceHealth(sourceID: "claude", lastSuccess: now, state: .ok),
            SourceHealth(sourceID: "cursor", lastSuccess: now, state: .ok),
        ]

        let storeV1 = S3FixtureStore(
            devices: [other, account],
            daily: [octRecord, novRecordV1, accountRecordV1],
            hours: [deviceHour, accountHour]
        )
        try await S3Sync.write(local: storeV1, device: other, client: client, appVersion: "0.4.0", health: health, now: now)

        let cache = S3RemotePayloadCache()
        _ = try await S3Sync.readRemote(client: client, excludingDeviceID: local.id, now: now, payloadCache: cache)
        let initialKeys = cache.cachedKeys
        XCTAssertEqual(initialKeys.count, 5)
        let oldNovKey = try XCTUnwrap(initialKeys.first(where: { $0.fileName == "usage-2026-11.json" }))
        let oldAcctNovKey = try XCTUnwrap(initialKeys.first(where: { $0.fileName == "account-\(accountShortID)-usage-2026-11.json" }))
        let unchangedOctKey = try XCTUnwrap(initialKeys.first(where: { $0.fileName == "usage-2026-10.json" }))

        // Update 2026-11 device & account records while leaving 2026-10 and both hourly files unchanged
        let novRecordV2 = record(deviceID: other.id, day: "2026-11-09", input: 250)
        let accountRecordV2 = record(deviceID: account.id, source: "cursor", day: "2026-11-09", input: 85)
        let storeV2 = S3FixtureStore(
            devices: [other, account],
            daily: [octRecord, novRecordV2, accountRecordV2],
            hours: [deviceHour, accountHour]
        )
        try await S3Sync.write(
            local: storeV2,
            device: other,
            client: client,
            appVersion: "0.4.0",
            health: health,
            now: now.addingTimeInterval(60)
        )

        mock.clearRequests()
        let updatedRemotes = try await S3Sync.readRemote(
            client: client,
            excludingDeviceID: local.id,
            now: now.addingTimeInterval(60),
            payloadCache: cache
        )
        let updated = try XCTUnwrap(updatedRemotes.first)
        XCTAssertEqual(updated.daily, [octRecord, novRecordV2])
        XCTAssertEqual(updated.accounts.first?.daily, [accountRecordV2])

        // Only list + device.json + the 2 changed files should be fetched
        let fetchedPaths = mock.requests.map { $0.url.path }
        XCTAssertEqual(mock.requests.count, 4)
        XCTAssertTrue(fetchedPaths.contains(where: { $0.hasSuffix("/v1/devices/device-b/device.json") }))
        XCTAssertTrue(fetchedPaths.contains(where: { $0.hasSuffix("/v1/devices/device-b/usage-2026-11.json") }))
        XCTAssertTrue(fetchedPaths.contains(where: { $0.hasSuffix("/v1/devices/device-b/account-\(accountShortID)-usage-2026-11.json") }))
        XCTAssertFalse(fetchedPaths.contains(where: { $0.hasSuffix("/usage-2026-10.json") }))
        XCTAssertFalse(fetchedPaths.contains(where: { $0.hasSuffix("/hourly.json") }))
        XCTAssertFalse(fetchedPaths.contains(where: { $0.hasSuffix("/account-\(accountShortID)-hourly.json") }))

        // Superseded hashes must be pruned and unchanged hash preserved
        let updatedKeys = cache.cachedKeys
        XCTAssertEqual(updatedKeys.count, 5)
        XCTAssertFalse(updatedKeys.contains(oldNovKey))
        XCTAssertFalse(updatedKeys.contains(oldAcctNovKey))
        XCTAssertTrue(updatedKeys.contains(unchangedOctKey))
    }

    func testPayloadCacheRefiltersHourlyAndAccountHourlyWhenNowAdvancesWithoutRefetching() async throws {
        let mock = MockS3Bucket()
        let client = makeClient(bucket: mock)
        let oldDeviceHour = hour(deviceID: other.id, source: "claude", offset: -46)
        let recentDeviceHour = hour(deviceID: other.id, source: "claude", offset: -1)
        let oldAccountHour = hour(deviceID: account.id, source: "cursor", offset: -46)
        let recentAccountHour = hour(deviceID: account.id, source: "cursor", offset: -1)
        let store = S3FixtureStore(
            devices: [other, account],
            daily: [
                record(deviceID: other.id, day: "2026-11-09", input: 100),
                record(deviceID: account.id, source: "cursor", day: "2026-11-09", input: 50),
            ],
            hours: [oldDeviceHour, recentDeviceHour, oldAccountHour, recentAccountHour]
        )
        let health = [
            SourceHealth(sourceID: "claude", lastSuccess: now, state: .ok),
            SourceHealth(sourceID: "cursor", lastSuccess: now, state: .ok),
        ]
        try await S3Sync.write(local: store, device: other, client: client, appVersion: "0.4.0", health: health, now: now)

        let cache = S3RemotePayloadCache()
        let firstRemotes = try await S3Sync.readRemote(client: client, excludingDeviceID: local.id, now: now, payloadCache: cache)
        let first = try XCTUnwrap(firstRemotes.first)
        XCTAssertEqual(first.hourly, [oldDeviceHour, recentDeviceHour])
        XCTAssertEqual(first.accounts.first?.hourly, [oldAccountHour, recentAccountHour])

        // Advance now by 5 hours: -46h rows are now 51h old (outside 48h), -1h rows are 6h old (still inside)
        let later = now.addingTimeInterval(5 * 3_600)
        mock.clearRequests()
        let secondRemotes = try await S3Sync.readRemote(client: client, excludingDeviceID: local.id, now: later, payloadCache: cache)
        let second = try XCTUnwrap(secondRemotes.first)
        XCTAssertEqual(mock.requests.count, 2) // listKeys + device.json only (cache hit!)
        XCTAssertEqual(second.hourly, [recentDeviceHour])
        XCTAssertEqual(second.accounts.first?.hourly, [recentAccountHour])

        // Advance past 48h for all rows: both drop to empty without re-fetching
        let muchLater = now.addingTimeInterval(60 * 3_600)
        mock.clearRequests()
        let thirdRemotes = try await S3Sync.readRemote(client: client, excludingDeviceID: local.id, now: muchLater, payloadCache: cache)
        let third = try XCTUnwrap(thirdRemotes.first)
        XCTAssertEqual(mock.requests.count, 2)
        XCTAssertTrue(third.hourly.isEmpty)
        XCTAssertTrue(third.accounts.first?.hourly.isEmpty == true)
    }

    func testPayloadCacheTombstoneManifestRemovalUnsupportedSchemaAndTransientFailure() async throws {
        let mock = MockS3Bucket()
        let client = makeClient(bucket: mock)
        let deviceC = Device(id: "device-c", name: "Studio Mac")
        let health = [SourceHealth(sourceID: "claude", lastSuccess: now, state: .ok)]

        let storeB = S3FixtureStore(
            devices: [other],
            daily: [
                record(deviceID: other.id, day: "2026-10-15", input: 10),
                record(deviceID: other.id, day: "2026-11-09", input: 20),
            ],
            hours: [hour(deviceID: other.id)]
        )
        let storeC = S3FixtureStore(
            devices: [deviceC],
            daily: [record(deviceID: deviceC.id, day: "2026-11-09", input: 30)],
            hours: [hour(deviceID: deviceC.id)]
        )
        try await S3Sync.write(local: storeB, device: other, client: client, appVersion: "0.4.0", health: health, now: now)
        try await S3Sync.write(local: storeC, device: deviceC, client: client, appVersion: "0.4.0", health: health, now: now)

        let cache = S3RemotePayloadCache()
        let initial = try await S3Sync.readRemote(client: client, excludingDeviceID: local.id, now: now, payloadCache: cache)
        XCTAssertEqual(initial.map(\.device.id), ["device-b", "device-c"])
        XCTAssertEqual(cache.count, 5) // 3 for device-b, 2 for device-c

        // 1. Transient failure reading device-c/device.json keeps device-c's cached payloads
        mock.interceptor = { request in
            if request.httpMethod == "GET", request.url?.path.hasSuffix("/v1/devices/device-c/device.json") == true {
                return (
                    Data("<Error><Code>InternalError</Code></Error>".utf8),
                    HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
                )
            }
            return nil
        }
        let duringOutage = try await S3Sync.readRemote(client: client, excludingDeviceID: local.id, now: now, payloadCache: cache)
        XCTAssertEqual(duringOutage.first(where: { $0.device.id == "device-c" })?.status.state, .unavailable)
        XCTAssertEqual(cache.cachedKeys.filter { $0.deviceID == "device-c" }.count, 2)

        // Recovery uses retained cache for device-c without re-fetching its payloads
        mock.interceptor = nil
        mock.clearRequests()
        let recovered = try await S3Sync.readRemote(client: client, excludingDeviceID: local.id, now: now, payloadCache: cache)
        XCTAssertEqual(recovered.first(where: { $0.device.id == "device-c" })?.status.state, .ok)
        XCTAssertEqual(mock.requests.count, 3) // listKeys + 2 device.json GETs only

        // 2. Removing 2026-10 from device-b's manifest prunes that file from cache immediately
        let storeBTrimmed = S3FixtureStore(
            devices: [other],
            daily: [record(deviceID: other.id, day: "2026-11-09", input: 20)],
            hours: [hour(deviceID: other.id)]
        )
        try await S3Sync.write(
            local: storeBTrimmed,
            device: other,
            client: client,
            appVersion: "0.4.0",
            health: health,
            now: now.addingTimeInterval(60)
        )
        let afterTrim = try await S3Sync.readRemote(
            client: client,
            excludingDeviceID: local.id,
            now: now.addingTimeInterval(60),
            payloadCache: cache
        )
        XCTAssertEqual(afterTrim.first(where: { $0.device.id == "device-b" })?.daily.map(\.day), ["2026-11-09"])
        XCTAssertFalse(cache.cachedKeys.contains(where: { $0.deviceID == "device-b" && $0.fileName == "usage-2026-10.json" }))

        // 3. Tombstone on device-b takes effect immediately even with warm cache and prunes device-b entries
        let tombstone = DeviceSyncSnapshot(device: other, appVersion: "0.4.0", lastWriteUTC: now, tombstone: true, files: [:])
        mock.setObject(try SyncSnapshot.encode(tombstone), key: "token-taken/v1/devices/device-b/device.json")
        let afterTombstone = try await S3Sync.readRemote(
            client: client,
            excludingDeviceID: local.id,
            now: now.addingTimeInterval(120),
            payloadCache: cache
        )
        XCTAssertEqual(afterTombstone.map(\.device.id), ["device-c"])
        XCTAssertTrue(cache.cachedKeys.filter { $0.deviceID == "device-b" }.isEmpty)

        // 4. Unsupported schemaVersion on device-c takes effect immediately and prunes device-c entries
        mock.setObject(Data(#"{"schemaVersion":99}"#.utf8), key: "token-taken/v1/devices/device-c/device.json")
        let afterUnsupported = try await S3Sync.readRemote(
            client: client,
            excludingDeviceID: local.id,
            now: now.addingTimeInterval(180),
            payloadCache: cache
        )
        XCTAssertTrue(afterUnsupported.isEmpty)
        XCTAssertEqual(cache.count, 0)

        // 5. Removing a device completely from the bucket listing prunes its cache entries
        mock.removeObject(forKey: "token-taken/v1/devices/device-c/device.json")
        try await S3Sync.write(local: storeC, device: deviceC, client: client, appVersion: "0.4.0", health: health, now: now)
        _ = try await S3Sync.readRemote(client: client, excludingDeviceID: local.id, now: now, payloadCache: cache)
        XCTAssertEqual(cache.cachedKeys.filter { $0.deviceID == "device-c" }.count, 2)

        for key in mock.allKeys where key.contains("/v1/devices/device-c/") {
            mock.removeObject(forKey: key)
        }
        let afterRemoval = try await S3Sync.readRemote(client: client, excludingDeviceID: local.id, now: now, payloadCache: cache)
        XCTAssertTrue(afterRemoval.isEmpty)
        XCTAssertEqual(cache.count, 0)
    }

    func testPayloadCacheAccountValidationAndUpfrontWhitelistCheck() async throws {
        let mock = MockS3Bucket()
        let client = makeClient(bucket: mock)
        let accountRecord = record(deviceID: account.id, source: "cursor", day: "2026-11-09", input: 50)
        let store = S3FixtureStore(
            devices: [other, account],
            daily: [record(deviceID: other.id, day: "2026-11-09", input: 100), accountRecord],
            hours: [hour(deviceID: other.id), hour(deviceID: account.id, source: "cursor")]
        )
        let health = [
            SourceHealth(sourceID: "claude", lastSuccess: now, state: .ok),
            SourceHealth(sourceID: "cursor", lastSuccess: now, state: .ok),
        ]
        try await S3Sync.write(local: store, device: other, client: client, appVersion: "0.4.0", health: health, now: now)

        let cache = S3RemotePayloadCache()
        let warmRemotes = try await S3Sync.readRemote(client: client, excludingDeviceID: local.id, now: now, payloadCache: cache)
        let warm = try XCTUnwrap(warmRemotes.first)
        XCTAssertEqual(warm.accounts.count, 1)

        // Rewrite manifest so account publication claims a different deviceId sharing the same 32-hex shortID
        let rawManifest = try XCTUnwrap(mock.object(forKey: "token-taken/v1/devices/device-b/device.json"))
        let manifest = try SyncSnapshot.decode(DeviceSyncSnapshot.self, from: rawManifest)
        let originalPub = try XCTUnwrap(manifest.accounts.first)
        let mismatchedPub = AccountPublication(
            deviceId: "account-other-\(accountShortID)",
            displayName: originalPub.displayName,
            sources: originalPub.sources,
            collectedAtUTC: originalPub.collectedAtUTC,
            files: originalPub.files
        )
        let mismatchedManifest = DeviceSyncSnapshot(
            device: other,
            appVersion: manifest.appVersion,
            lastWriteUTC: manifest.lastWriteUTC,
            files: manifest.files,
            sources: manifest.sources,
            accounts: [mismatchedPub]
        )
        mock.setObject(try SyncSnapshot.encode(mismatchedManifest), key: "token-taken/v1/devices/device-b/device.json")

        mock.clearRequests()
        let afterMismatchRemotes = try await S3Sync.readRemote(client: client, excludingDeviceID: local.id, now: now, payloadCache: cache)
        let afterMismatch = try XCTUnwrap(afterMismatchRemotes.first)
        XCTAssertTrue(afterMismatch.accounts.isEmpty)
        XCTAssertEqual(mock.requests.count, 2) // rejected on cache hit without refetching

        // Upfront filename whitelist check rejects invalid top-level manifest entry before issuing any payload GETs
        var badFiles = manifest.files
        badFiles["../escape.json"] = "0000"
        let badManifest = DeviceSyncSnapshot(
            device: other,
            appVersion: manifest.appVersion,
            lastWriteUTC: manifest.lastWriteUTC,
            files: badFiles,
            sources: manifest.sources,
            accounts: []
        )
        mock.setObject(try SyncSnapshot.encode(badManifest), key: "token-taken/v1/devices/device-b/device.json")

        cache.clear()
        mock.clearRequests()
        let badRemotes = try await S3Sync.readRemote(client: client, excludingDeviceID: local.id, now: now, payloadCache: cache)
        let badSnapshot = try XCTUnwrap(badRemotes.first)
        XCTAssertEqual(badSnapshot.status.state, .unavailable)
        XCTAssertEqual(mock.requests.count, 2) // listKeys + device.json only, zero payload GETs
    }

    func testConcurrentMultiDeviceAndMultiMonthReadsAreDeterministicBoundedAndCancellable() async throws {
        let mock = MockS3Bucket()
        let client = makeClient(bucket: mock)
        let health = [SourceHealth(sourceID: "claude", lastSuccess: now, state: .ok)]

        // 1. Single device with 10 months + hourly: verify bounded file concurrency (<= 6) and sorted daily order
        let tenMonths = (1...10).map { String(format: "2026-%02d-15", $0) }
        let multiMonthRecords = tenMonths.enumerated().map { idx, day in
            record(deviceID: other.id, day: day, input: Int64((idx + 1) * 10))
        }
        let multiMonthStore = S3FixtureStore(
            devices: [other],
            daily: multiMonthRecords,
            hours: [hour(deviceID: other.id)]
        )
        try await S3Sync.write(local: multiMonthStore, device: other, client: client, appVersion: "0.4.0", health: health, now: now)

        let fileTracker = ConcurrencyTracker()
        mock.asyncInterceptor = { request in
            if request.httpMethod == "GET",
               let path = request.url?.path,
               path.hasSuffix(".json"),
               !path.hasSuffix("/device.json") {
                fileTracker.enter()
                defer { fileTracker.exit() }
                // Reverse delay by month name so later months finish before earlier months
                let delayNs: UInt64 = path.contains("usage-2026-0") ? 4_000_000 : 1_000_000
                try await Task.sleep(nanoseconds: delayNs)
            }
            return nil
        }

        let singleDeviceRemotes = try await S3Sync.readRemote(client: client, excludingDeviceID: local.id, now: now)
        let singleRemote = try XCTUnwrap(singleDeviceRemotes.first)
        XCTAssertEqual(singleRemote.daily.map(\.day), tenMonths)
        XCTAssertLessThanOrEqual(fileTracker.maxInFlight, 6)
        mock.asyncInterceptor = nil

        // 2. Six remote devices: verify deterministic sorting by device.id and bounded device concurrency (<= 4)
        let multiMock = MockS3Bucket()
        let multiClient = makeClient(bucket: multiMock)
        let remoteDevices = (1...6).map { Device(id: "device-\($0)", name: "Mac \($0)") }
        for (idx, device) in remoteDevices.enumerated() {
            let deviceStore = S3FixtureStore(
                devices: [device],
                daily: [
                    record(deviceID: device.id, day: "2026-10-10", input: Int64(idx + 1)),
                    record(deviceID: device.id, day: "2026-11-10", input: Int64((idx + 1) * 10)),
                ],
                hours: [hour(deviceID: device.id)]
            )
            try await S3Sync.write(local: deviceStore, device: device, client: multiClient, appVersion: "0.4.0", health: health, now: now)
        }

        let deviceTracker = ConcurrencyTracker()
        multiMock.asyncInterceptor = { request in
            if request.httpMethod == "GET",
               let path = request.url?.path,
               path.hasSuffix("/device.json") {
                deviceTracker.enter()
                defer { deviceTracker.exit() }
                // Make earlier device IDs slower so higher IDs finish first
                let delayMs: UInt64 = path.contains("device-1") || path.contains("device-2") ? 6 : 1
                try await Task.sleep(nanoseconds: delayMs * 1_000_000)
            }
            return nil
        }

        let cache = S3RemotePayloadCache()
        let multiRemotes = try await S3Sync.readRemote(
            client: multiClient,
            excludingDeviceID: local.id,
            now: now,
            payloadCache: cache
        )
        XCTAssertEqual(multiRemotes.map(\.device.id), remoteDevices.map(\.id))
        for remote in multiRemotes {
            XCTAssertEqual(remote.daily.map(\.day), ["2026-10-10", "2026-11-10"])
        }
        XCTAssertLessThanOrEqual(deviceTracker.maxInFlight, 4)

        // 3. Cancellation propagates CancellationError and never prunes existing cache entries
        let warmCount = cache.count
        XCTAssertEqual(warmCount, 18) // 6 devices * (2 months + 1 hourly)
        let (startedStream, startedContinuation) = AsyncStream<Void>.makeStream()
        multiMock.asyncInterceptor = { request in
            if request.httpMethod == "GET", request.url?.path.hasSuffix("/device.json") == true {
                startedContinuation.yield(())
                try await Task.sleep(nanoseconds: 10_000_000_000)
            }
            return nil
        }

        let excludingID = local.id
        let referenceNow = now
        let readTask = Task {
            try await S3Sync.readRemote(
                client: multiClient,
                excludingDeviceID: excludingID,
                now: referenceNow,
                payloadCache: cache
            )
        }
        var iterator = startedStream.makeAsyncIterator()
        _ = await iterator.next()
        readTask.cancel()
        startedContinuation.finish()

        do {
            _ = try await readTask.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // expected
        }
        XCTAssertEqual(cache.count, warmCount)
    }

    func testConcurrentWriteVerifiesUnchangedHashesBoundedAndUploadsManifestStrictlyLast() async throws {
        let mock = MockS3Bucket()
        let client = makeClient(bucket: mock)
        let tenMonths = (1...10).map { String(format: "2026-%02d-15", $0) }
        let deviceRecords = tenMonths.enumerated().map { idx, day in
            record(deviceID: other.id, day: day, input: Int64((idx + 1) * 10))
        }
        let accountRecords = [
            record(deviceID: account.id, source: "cursor", day: "2026-10-15", input: 15),
            record(deviceID: account.id, source: "cursor", day: "2026-11-09", input: 25),
        ]
        let deviceHour = hour(deviceID: other.id, offset: -1)
        let accountHour = hour(deviceID: account.id, source: "cursor", offset: -1)
        let health = [
            SourceHealth(sourceID: "claude", lastSuccess: now, state: .ok),
            SourceHealth(sourceID: "cursor", lastSuccess: now, state: .ok),
        ]

        let storeV1 = S3FixtureStore(
            devices: [other, account],
            daily: deviceRecords + accountRecords,
            hours: [deviceHour, accountHour]
        )

        let putTracker = ConcurrencyTracker()
        mock.asyncInterceptor = { request in
            if request.httpMethod == "PUT" {
                putTracker.enter()
                defer { putTracker.exit() }
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            return nil
        }

        try await S3Sync.write(local: storeV1, device: other, client: client, appVersion: "0.4.0", health: health, now: now)

        let firstPuts = mock.requests.filter { $0.method == "PUT" }.map { $0.url.path }
        XCTAssertEqual(firstPuts.count, 15) // 10 device months + 1 hourly + 2 account months + 1 account hourly + device.json
        XCTAssertTrue(firstPuts.last?.hasSuffix("/v1/devices/device-b/device.json") == true)
        XCTAssertLessThanOrEqual(putTracker.maxInFlight, 6)

        // Second write modifies only 2026-10: unchanged 13 files are HEAD-verified concurrently (<= 6),
        // only usage-2026-10.json and device.json are PUT, with device.json strictly last
        var updatedDeviceRecords = deviceRecords
        updatedDeviceRecords[9] = record(deviceID: other.id, day: "2026-10-15", input: 999)
        let storeV2 = S3FixtureStore(
            devices: [other, account],
            daily: updatedDeviceRecords + accountRecords,
            hours: [deviceHour, accountHour]
        )

        mock.clearRequests()
        let headTracker = ConcurrencyTracker()
        mock.asyncInterceptor = { request in
            if request.httpMethod == "HEAD" {
                headTracker.enter()
                defer { headTracker.exit() }
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            return nil
        }

        try await S3Sync.write(
            local: storeV2,
            device: other,
            client: client,
            appVersion: "0.4.0",
            health: health,
            now: now.addingTimeInterval(60)
        )
        mock.asyncInterceptor = nil

        let heads = mock.requests.filter { $0.method == "HEAD" }
        let secondPuts = mock.requests.filter { $0.method == "PUT" }.map { $0.url.path }
        XCTAssertEqual(heads.count, 13) // 9 unchanged device months + 1 device hourly + 3 unchanged account files
        XCTAssertLessThanOrEqual(headTracker.maxInFlight, 6)
        XCTAssertEqual(secondPuts.count, 2)
        XCTAssertTrue(secondPuts[0].hasSuffix("/v1/devices/device-b/usage-2026-10.json"))
        XCTAssertTrue(secondPuts[1].hasSuffix("/v1/devices/device-b/device.json"))

        let readBackRemotes = try await S3Sync.readRemote(
            client: client,
            excludingDeviceID: local.id,
            now: now.addingTimeInterval(60)
        )
        let readBack = try XCTUnwrap(readBackRemotes.first)
        XCTAssertEqual(readBack.daily, updatedDeviceRecords)
        XCTAssertEqual(readBack.accounts.first?.daily, accountRecords)
    }

    // MARK: - 10. Stored Sync Mode, Defaults Suite & CLI Warning Messages

    func testSyncModeParseStoredAcceptsCanonicalAndLegacyValuesAndRejectsUnknown() {
        XCTAssertEqual(SyncMode.parseStored("off"), .off)
        XCTAssertEqual(SyncMode.parseStored("iCloud"), .iCloud)
        XCTAssertEqual(SyncMode.parseStored("icloud"), .iCloud) // raw-value spelling persisted by earlier builds
        XCTAssertEqual(SyncMode.parseStored("s3"), .s3)
        XCTAssertNil(SyncMode.parseStored(nil))
        XCTAssertNil(SyncMode.parseStored(""))
        XCTAssertNil(SyncMode.parseStored("dropbox"))
    }

    func testSyncModeStoredPreferenceValueRoundTripsThroughParseStored() {
        XCTAssertEqual(SyncMode.off.storedPreferenceValue, "off")
        XCTAssertEqual(SyncMode.iCloud.storedPreferenceValue, "iCloud")
        XCTAssertEqual(SyncMode.s3.storedPreferenceValue, "s3")
        for mode in SyncMode.allCases {
            XCTAssertEqual(SyncMode.parseStored(mode.storedPreferenceValue), mode)
        }
    }

    func testAppDefaultsSuiteNameMatchesTheAppBundleIdentifier() {
        XCTAssertEqual(SyncConfiguration.appDefaultsSuiteName, "io.github.elijah7x.TokenTaken")
    }

    func testCLIWarningMessageIsPrivacySafeForS3ClientErrorsAndUnknownErrors() {
        let network = S3ClientError.network("https://smoke-endpoint.example.com/secret-bucket/key")
        let failures: [S3ClientError] = [
            .unauthorized("AccessDenied"),
            .bucketNotFound,
            .httpStatus(503, "SlowDown"),
            network,
        ]
        for error in failures {
            let message = S3Sync.cliWarningMessage(for: error)
            XCTAssertFalse(message.isEmpty, "\(error)")
            XCTAssertFalse(message.contains("https://"), "\(error): \(message)")
            XCTAssertFalse(message.contains("smoke-endpoint"), "\(error): \(message)")
            XCTAssertFalse(message.contains("secret-bucket"), "\(error): \(message)")
        }
        // The network reason is the one user-facing summary that embeds a URL verbatim; the CLI warning drops it.
        XCTAssertNotEqual(S3Sync.cliWarningMessage(for: network), network.userFacingSummary)

        // Non-S3 failures (an unreadable iCloud file, an unexpected error) still produce a message and
        // never echo the error's own description, which can carry a private path or host.
        let described = NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost, userInfo: [
            NSLocalizedDescriptionKey: "Could not connect to https://smoke-endpoint.example.com/secret-bucket"
        ])
        for error in [SyncError.unavailable, described as any Error] {
            let message = S3Sync.cliWarningMessage(for: error)
            XCTAssertFalse(message.isEmpty)
            XCTAssertFalse(message.contains("smoke-endpoint"), message)
            XCTAssertFalse(message.contains("secret-bucket"), message)
        }
        XCTAssertFalse(S3Sync.cliMissingConfigWarningMessage.isEmpty)
    }

    // MARK: - 11. SyncConfiguration.resolveTransport

    private var productionSupportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Token Taken", isDirectory: true)
    }

    /// A throwaway defaults suite so these tests never read or write the real app settings.
    private func makeDefaults(_ values: [String: Any]) throws -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "TokenTakenTests.S3SyncTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        for (key, value) in values {
            defaults.set(value, forKey: key)
        }
        return (defaults, suiteName)
    }

    /// Payload accessors keep the assertions readable without requiring `Equatable` on the selection.
    /// An outer `nil` means "not that case", so `.iCloud(root: nil)` reads as `.some(nil)` rather than `nil`.
    private func iCloudRoot(of selection: SyncTransportSelection) -> URL?? {
        guard case .iCloud(let root) = selection else { return nil }
        return root
    }

    private func s3Config(of selection: SyncTransportSelection) -> S3SyncConfig?? {
        guard case .s3(let config) = selection else { return nil }
        return config
    }

    private func isTransportOff(_ selection: SyncTransportSelection) -> Bool {
        guard case .off = selection else { return false }
        return true
    }

    func testResolveTransportProductionDirectoryFollowsStoredSyncMode() throws {
        let support = productionSupportDirectory
        let root = directory.appendingPathComponent("icloud-root", isDirectory: true)
        let config = baseConfig()
        let configURL = support.appendingPathComponent("s3-sync.json")

        // s3 loads the credential file from inside the support directory
        let (s3Defaults, s3Suite) = try makeDefaults(["syncMode": "s3"])
        defer { s3Defaults.removePersistentDomain(forName: s3Suite) }
        let s3Selection = SyncConfiguration.resolveTransport(
            supportDirectory: support,
            environment: [:],
            defaults: s3Defaults,
            iCloudRoot: { root },
            loadS3Config: { url in url == configURL ? config : nil }
        )
        XCTAssertEqual(s3Config(of: s3Selection), .some(config))

        // iCloud and the lowercase legacy spelling resolve the iCloud root supplied by the caller
        for raw in ["iCloud", "icloud"] {
            let (defaults, suiteName) = try makeDefaults(["syncMode": raw])
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let selection = SyncConfiguration.resolveTransport(
                supportDirectory: support, environment: [:], defaults: defaults,
                iCloudRoot: { root }, loadS3Config: { _ in config }
            )
            XCTAssertEqual(iCloudRoot(of: selection), .some(root), "syncMode \(raw)")
        }

        // off ignores both the available iCloud root and an s3-sync.json
        let (offDefaults, offSuite) = try makeDefaults(["syncMode": "off"])
        defer { offDefaults.removePersistentDomain(forName: offSuite) }
        let offSelection = SyncConfiguration.resolveTransport(
            supportDirectory: support, environment: [:], defaults: offDefaults,
            iCloudRoot: { root }, loadS3Config: { _ in config }
        )
        XCTAssertTrue(isTransportOff(offSelection))

        // Legacy builds stored only a boolean; enabled maps onto iCloud Drive and disabled stays off
        let (legacyDefaults, legacySuite) = try makeDefaults(["syncEnabled": true])
        defer { legacyDefaults.removePersistentDomain(forName: legacySuite) }
        let legacySelection = SyncConfiguration.resolveTransport(
            supportDirectory: support, environment: [:], defaults: legacyDefaults,
            iCloudRoot: { root }, loadS3Config: { _ in config }
        )
        XCTAssertEqual(iCloudRoot(of: legacySelection), .some(root))

        // Empty, explicitly disabled, or absent defaults keep sync off even when both transports are available
        let (emptyDefaults, emptySuite) = try makeDefaults([:])
        defer { emptyDefaults.removePersistentDomain(forName: emptySuite) }
        let (disabledDefaults, disabledSuite) = try makeDefaults(["syncEnabled": false])
        defer { disabledDefaults.removePersistentDomain(forName: disabledSuite) }
        for defaults in [emptyDefaults, disabledDefaults, nil] {
            let selection = SyncConfiguration.resolveTransport(
                supportDirectory: support, environment: [:], defaults: defaults,
                iCloudRoot: { root }, loadS3Config: { _ in config }
            )
            XCTAssertTrue(isTransportOff(selection))
        }
    }

    func testResolveTransportIsolatedSupportDirectoryIgnoresProductionDefaults() throws {
        let support = directory.appendingPathComponent("isolated-support", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let productionConfigURL = productionSupportDirectory.appendingPathComponent("s3-sync.json")
        let isolatedConfigURL = support.appendingPathComponent("s3-sync.json")
        let config = baseConfig()

        for raw in ["s3", "iCloud"] {
            let (defaults, suiteName) = try makeDefaults(["syncMode": raw, "syncEnabled": true])
            defer { defaults.removePersistentDomain(forName: suiteName) }

            // Without a credential file in the isolated directory the stored preference is ignored and sync stays off,
            // even though production defaults ask for a transport and a production s3-sync.json would be loadable.
            let withoutFile = SyncConfiguration.resolveTransport(
                supportDirectory: support, environment: [:], defaults: defaults,
                iCloudRoot: { nil }, loadS3Config: { url in url == productionConfigURL ? config : nil }
            )
            XCTAssertTrue(isTransportOff(withoutFile), "syncMode \(raw) without s3-sync.json")

            // Only a credential file inside the isolated directory selects the S3 transport, regardless of the stored mode
            try Data("{}".utf8).write(to: isolatedConfigURL)
            defer { try? FileManager.default.removeItem(at: isolatedConfigURL) }
            let withFile = SyncConfiguration.resolveTransport(
                supportDirectory: support, environment: [:], defaults: defaults,
                iCloudRoot: { nil }, loadS3Config: { url in url == isolatedConfigURL ? config : nil }
            )
            XCTAssertEqual(s3Config(of: withFile), .some(config), "syncMode \(raw) with s3-sync.json")
            try? FileManager.default.removeItem(at: isolatedConfigURL)
        }

        // The TOKEN_TAKEN_SUPPORT_DIR override isolates even a URL that happens to be the production path
        let (overrideDefaults, overrideSuite) = try makeDefaults(["syncMode": "s3"])
        defer { overrideDefaults.removePersistentDomain(forName: overrideSuite) }
        let overrideIsolated = SyncConfiguration.resolveTransport(
            supportDirectory: productionSupportDirectory,
            environment: ["TOKEN_TAKEN_SUPPORT_DIR": support.path],
            defaults: overrideDefaults,
            iCloudRoot: { nil },
            loadS3Config: { _ in nil }
        )
        XCTAssertTrue(isTransportOff(overrideIsolated))
    }

    func testResolveTransportSyncRootOverrideAlwaysSelectsICloud() throws {
        let overrideRoot = directory.appendingPathComponent("override-root", isDirectory: true)
        try FileManager.default.createDirectory(at: overrideRoot, withIntermediateDirectories: true)
        let config = baseConfig()

        // Production directory with sync off and no iCloud root from the caller: the override still wins
        let (offDefaults, offSuite) = try makeDefaults(["syncMode": "off"])
        defer { offDefaults.removePersistentDomain(forName: offSuite) }
        let production = SyncConfiguration.resolveTransport(
            supportDirectory: productionSupportDirectory,
            environment: ["TOKEN_TAKEN_SYNC_ROOT": overrideRoot.path],
            defaults: offDefaults,
            iCloudRoot: { nil },
            loadS3Config: { _ in config }
        )
        XCTAssertEqual(iCloudRoot(of: production), .some(overrideRoot))

        // Isolated directory with S3 configured and a credential file present: the override still wins
        let support = directory.appendingPathComponent("isolated-support", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let (s3Defaults, s3Suite) = try makeDefaults(["syncMode": "s3"])
        defer { s3Defaults.removePersistentDomain(forName: s3Suite) }
        let isolated = SyncConfiguration.resolveTransport(
            supportDirectory: support,
            environment: ["TOKEN_TAKEN_SUPPORT_DIR": support.path, "TOKEN_TAKEN_SYNC_ROOT": overrideRoot.path],
            defaults: s3Defaults,
            iCloudRoot: { nil },
            loadS3Config: { _ in config }
        )
        XCTAssertEqual(iCloudRoot(of: isolated), .some(overrideRoot))

        // An empty override is no override at all
        let (emptyDefaults, emptySuite) = try makeDefaults(["syncMode": "off"])
        defer { emptyDefaults.removePersistentDomain(forName: emptySuite) }
        let emptyOverride = SyncConfiguration.resolveTransport(
            supportDirectory: productionSupportDirectory,
            environment: ["TOKEN_TAKEN_SYNC_ROOT": ""],
            defaults: emptyDefaults,
            iCloudRoot: { nil },
            loadS3Config: { _ in config }
        )
        XCTAssertTrue(isTransportOff(emptyOverride))
    }

    // MARK: - 12. SyncConfiguration.loadRemote

    func testLoadRemoteOffAndMissingOrIncompleteS3ConfigNeverMerge() async {
        let bucket = MockS3Bucket()
        let transport = bucket.makeTransport(for: baseConfig())

        let off = await SyncConfiguration.loadRemote(
            selection: .off, excludingDeviceID: local.id, now: now, s3Transport: transport
        )
        XCTAssertFalse(off.merged)
        XCTAssertTrue(off.snapshots.isEmpty)
        XCTAssertNil(off.syncUnavailableMessage)

        // A stored s3 mode without a loadable credential file is a warning, not an error
        let missing = await SyncConfiguration.loadRemote(
            selection: .s3(config: nil), excludingDeviceID: local.id, now: now, s3Transport: transport
        )
        XCTAssertFalse(missing.merged)
        XCTAssertTrue(missing.snapshots.isEmpty)
        XCTAssertEqual(missing.syncUnavailableMessage, S3Sync.cliMissingConfigWarningMessage)

        // Incomplete credentials degrade the same way before any request is signed or sent
        for incomplete in [baseConfig(secretAccessKey: ""), baseConfig(accessKeyID: ""), baseConfig(bucket: "")] {
            let degraded = await SyncConfiguration.loadRemote(
                selection: .s3(config: incomplete), excludingDeviceID: local.id, now: now, s3Transport: transport
            )
            XCTAssertFalse(degraded.merged)
            XCTAssertTrue(degraded.snapshots.isEmpty)
            XCTAssertEqual(degraded.syncUnavailableMessage, S3Sync.cliMissingConfigWarningMessage)
        }
        XCTAssertTrue(bucket.requests.isEmpty)
    }

    func testLoadRemoteS3MergesRemoteDevicesAndExcludesTheLocalDevice() async throws {
        let config = baseConfig()
        let bucket = MockS3Bucket()
        let client = makeClient(config: config, bucket: bucket)
        let health = [SourceHealth(sourceID: "claude", lastSuccess: now, state: .ok)]
        // Both Macs publish; only the other Mac may be merged back.
        try await S3Sync.write(
            local: S3FixtureStore(devices: [other], daily: [record(deviceID: other.id)], hours: [hour(deviceID: other.id)]),
            device: other, client: client, appVersion: "0.4.0", health: health, now: now
        )
        try await S3Sync.write(
            local: S3FixtureStore(devices: [local], daily: [record(deviceID: local.id)], hours: [hour(deviceID: local.id)]),
            device: local, client: client, appVersion: "0.4.0", health: health, now: now
        )

        let result = await SyncConfiguration.loadRemote(
            selection: .s3(config: config), excludingDeviceID: local.id, now: now,
            s3Transport: bucket.makeTransport(for: config)
        )
        XCTAssertTrue(result.merged)
        XCTAssertNil(result.syncUnavailableMessage)
        XCTAssertEqual(result.snapshots.map(\.device.id), [other.id])
        let remote = try XCTUnwrap(result.snapshots.first)
        XCTAssertEqual(remote.device, other)
        XCTAssertEqual(remote.daily, [record(deviceID: other.id)])
        XCTAssertEqual(remote.hourly, [hour(deviceID: other.id)])
        XCTAssertEqual(remote.status.state, .ok)
    }

    func testLoadRemoteS3FailuresDegradeWithPrivacySafeWarnings() async throws {
        let config = baseConfig(
            endpoint: "https://smoke-endpoint.example.com",
            bucket: "secret-bucket",
            accessKeyID: "AKIASECRETACCESSKEY",
            secretAccessKey: "secret-key-value"
        )
        let secrets = [
            "https://", "smoke-endpoint.example.com", "smoke-endpoint", "example.com",
            "secret-bucket", "AKIASECRETACCESSKEY", "secret-key-value",
        ]
        let failures: [S3ClientError] = [
            .unauthorized("AccessDenied"),
            .bucketNotFound,
            .httpStatus(503, "SlowDown"),
            .network("https://smoke-endpoint.example.com/secret-bucket/key"),
        ]
        for error in failures {
            let transport: S3ObjectClient.HTTPTransport = { _ in throw error }
            let result = await SyncConfiguration.loadRemote(
                selection: .s3(config: config), excludingDeviceID: local.id, now: now, s3Transport: transport
            )
            XCTAssertFalse(result.merged, "\(error)")
            XCTAssertTrue(result.snapshots.isEmpty, "\(error)")
            let warning = try XCTUnwrap(result.syncUnavailableMessage, "no warning for \(error)")
            XCTAssertFalse(warning.isEmpty, "\(error)")
            for secret in secrets {
                XCTAssertFalse(warning.contains(secret), "warning for \(error) leaks \(secret): \(warning)")
            }
        }
    }

    func testLoadRemoteICloudMergesOnlyWhenTheDevicesFolderExists() async throws {
        // No root, or a root without v1/devices: nothing to merge, and absence is not a warning
        let emptyRoot = directory.appendingPathComponent("empty-root", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyRoot, withIntermediateDirectories: true)
        for root in [nil, emptyRoot] as [URL?] {
            let absent = await SyncConfiguration.loadRemote(
                selection: .iCloud(root: root), excludingDeviceID: local.id, now: now, s3Transport: nil
            )
            XCTAssertFalse(absent.merged)
            XCTAssertTrue(absent.snapshots.isEmpty)
            XCTAssertNil(absent.syncUnavailableMessage)
        }

        // Both Macs publish into the root; only the other Mac is merged back
        let root = directory.appendingPathComponent("sync-root", isDirectory: true)
        let health = [SourceHealth(sourceID: "claude", lastSuccess: now, state: .ok)]
        try ICloudSync.write(
            local: S3FixtureStore(devices: [other], daily: [record(deviceID: other.id)], hours: [hour(deviceID: other.id)]),
            device: other, root: root, appVersion: "0.4.0", health: health, now: now
        )
        try ICloudSync.write(
            local: S3FixtureStore(devices: [local], daily: [record(deviceID: local.id)], hours: [hour(deviceID: local.id)]),
            device: local, root: root, appVersion: "0.4.0", health: health, now: now
        )
        let merged = await SyncConfiguration.loadRemote(
            selection: .iCloud(root: root), excludingDeviceID: local.id, now: now, s3Transport: nil
        )
        XCTAssertTrue(merged.merged)
        XCTAssertNil(merged.syncUnavailableMessage)
        XCTAssertEqual(merged.snapshots.map(\.device.id), [other.id])
        let remote = try XCTUnwrap(merged.snapshots.first)
        XCTAssertEqual(remote.device, other)
        XCTAssertEqual(remote.daily, [record(deviceID: other.id)])
        XCTAssertEqual(remote.status.state, .ok)
    }

    // MARK: - 13. Regression: S3 URLCache Bypass & RemoteDeviceSnapshot Equality

    func testS3SessionConfigurationDisablesURLCacheAndIgnoresLocalCache() {
        let configuration = S3ObjectClient.makeSessionConfiguration()
        XCTAssertNil(configuration.urlCache)
        XCTAssertEqual(configuration.requestCachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertEqual(configuration.timeoutIntervalForRequest, 30)
        XCTAssertEqual(configuration.timeoutIntervalForResource, 60)
    }

    func testS3SignedRequestsUseReloadIgnoringLocalCachePolicy() async throws {
        let fixedDate = now
        let recorder = CachePolicyRecorder()
        let expectedHash = String(repeating: "a", count: 64)
        let config = baseConfig()
        let client = S3ObjectClient(config: config, now: { fixedDate }, transport: { request in
            recorder.record(request)
            guard let url = request.url else {
                throw S3ClientError.invalidResponse
            }
            let method = request.httpMethod ?? ""
            switch method {
            case "GET" where url.query?.contains("list-type=2") == true:
                let xml = #"<ListBucketResult><IsTruncated>false</IsTruncated></ListBucketResult>"#
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data(xml.utf8), response)
            case "GET":
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data("{}".utf8), response)
            case "HEAD":
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["x-amz-meta-sha256": expectedHash]
                )!
                return (Data(), response)
            case "PUT":
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data(), response)
            case "DELETE":
                let response = HTTPURLResponse(url: url, statusCode: 204, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data(), response)
            default:
                let response = HTTPURLResponse(url: url, statusCode: 405, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data(), response)
            }
        })

        _ = try await client.listKeys(prefix: "v1/devices/")
        _ = try await client.getObject("v1/devices/device-b/device.json")
        // verifyObjectSHA256 issues the HEAD request for the object.
        let verified = await client.verifyObjectSHA256(expectedHash, at: "v1/devices/device-b/device.json")
        XCTAssertTrue(verified)
        try await client.putObject(Data("{}".utf8), to: "v1/devices/device-b/device.json")
        try await client.deleteObject("v1/devices/device-b/device.json")

        XCTAssertEqual(recorder.methods, ["GET", "GET", "HEAD", "PUT", "DELETE"])
        let policies = recorder.policies
        XCTAssertEqual(policies.count, 5)
        XCTAssertTrue(policies.allSatisfy { $0 == .reloadIgnoringLocalCacheData })
    }

    func testS3SessionBypassesHeuristicCacheForUpdatedDeviceManifest() async throws {
        let device = other
        let current = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let oneDayAgo = current.addingTimeInterval(-86_400)
        let twoDaysAgo = current.addingTimeInterval(-2 * 86_400)

        func httpDate(_ date: Date) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
            return formatter.string(from: date)
        }

        func manifestBody(lastWriteUTC: Date) throws -> Data {
            let snapshot = DeviceSyncSnapshot(
                device: device,
                appVersion: "0.4.0",
                lastWriteUTC: lastWriteUTC,
                files: [:]
            )
            return try SyncSnapshot.encode(snapshot)
        }

        // The first 200 is heuristically cacheable: Last-Modified two days old, ETag, no Cache-Control.
        // With a shared/local URLCache and the protocol cache policy, the second GET would be served stale.
        let firstBody = try manifestBody(lastWriteUTC: oneDayAgo)
        let secondBody = try manifestBody(lastWriteUTC: current)
        DeviceManifestURLProtocol.reset(responses: [
            (
                headers: [
                    "Last-Modified": httpDate(twoDaysAgo),
                    "Date": httpDate(current),
                    "ETag": "\"v1\"",
                ],
                body: firstBody
            ),
            (
                headers: [
                    "Last-Modified": httpDate(current),
                    "Date": httpDate(current),
                    "ETag": "\"v2\"",
                ],
                body: secondBody
            ),
        ])

        let configuration = S3ObjectClient.makeSessionConfiguration()
        configuration.protocolClasses = [DeviceManifestURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = S3ObjectClient(config: baseConfig(), now: { current }, transport: { request in
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw S3ClientError.invalidResponse
            }
            return (data, http)
        })

        let firstData = try await client.getObject("v1/devices/device-b/device.json")
        let secondData = try await client.getObject("v1/devices/device-b/device.json")
        session.invalidateAndCancel()

        XCTAssertEqual(DeviceManifestURLProtocol.requestCount, 2)
        let first = try SyncSnapshot.decode(DeviceSyncSnapshot.self, from: firstData)
        let second = try SyncSnapshot.decode(DeviceSyncSnapshot.self, from: secondData)
        XCTAssertEqual(first.lastWriteUTC, oneDayAgo)
        XCTAssertEqual(second.lastWriteUTC, current)
    }

    func testRemoteDeviceSnapshotEquatable() {
        let device = other
        let accountDevice = account
        let baseDaily = [record(deviceID: device.id)]
        let baseHourly = [hour(deviceID: device.id)]
        let baseStatus = RemoteDeviceStatus(
            deviceID: device.id,
            displayName: device.name,
            lastWrite: now,
            state: .ok,
            partialReasons: []
        )
        let baseAccounts = [
            RemoteAccountPublication(
                device: accountDevice,
                publisherID: device.id,
                collectedAt: now,
                daily: [record(deviceID: accountDevice.id, source: "cursor")],
                hourly: [hour(deviceID: accountDevice.id, source: "cursor")]
            )
        ]
        let base = RemoteDeviceSnapshot(
            device: device,
            daily: baseDaily,
            hourly: baseHourly,
            status: baseStatus,
            accounts: baseAccounts
        )
        let identical = RemoteDeviceSnapshot(
            device: device,
            daily: [record(deviceID: device.id)],
            hourly: [hour(deviceID: device.id)],
            status: RemoteDeviceStatus(
                deviceID: device.id,
                displayName: device.name,
                lastWrite: now,
                state: .ok,
                partialReasons: []
            ),
            accounts: [
                RemoteAccountPublication(
                    device: accountDevice,
                    publisherID: device.id,
                    collectedAt: now,
                    daily: [record(deviceID: accountDevice.id, source: "cursor")],
                    hourly: [hour(deviceID: accountDevice.id, source: "cursor")]
                )
            ]
        )
        XCTAssertEqual(base, identical)

        func snapshot(
            status: RemoteDeviceStatus? = nil,
            daily: [UsageRecord]? = nil,
            hourly: [HourlyUsage]? = nil,
            accounts: [RemoteAccountPublication]? = nil
        ) -> RemoteDeviceSnapshot {
            RemoteDeviceSnapshot(
                device: device,
                daily: daily ?? baseDaily,
                hourly: hourly ?? baseHourly,
                status: status ?? baseStatus,
                accounts: accounts ?? baseAccounts
            )
        }

        XCTAssertNotEqual(base, snapshot(status: RemoteDeviceStatus(
            deviceID: device.id,
            displayName: device.name,
            lastWrite: now.addingTimeInterval(60),
            state: .ok,
            partialReasons: []
        )))
        XCTAssertNotEqual(base, snapshot(status: RemoteDeviceStatus(
            deviceID: device.id,
            displayName: device.name,
            lastWrite: now,
            state: .partial,
            partialReasons: []
        )))
        XCTAssertNotEqual(base, snapshot(status: RemoteDeviceStatus(
            deviceID: device.id,
            displayName: device.name,
            lastWrite: now,
            state: .ok,
            partialReasons: [.dailyUnavailable]
        )))
        XCTAssertNotEqual(base, snapshot(daily: [record(deviceID: device.id, input: 999)]))
        XCTAssertNotEqual(base, snapshot(hourly: [hour(deviceID: device.id, offset: -1)]))
        XCTAssertNotEqual(base, snapshot(accounts: []))
        XCTAssertNotEqual(base, snapshot(accounts: [
            RemoteAccountPublication(
                device: accountDevice,
                publisherID: device.id,
                collectedAt: now,
                daily: [record(deviceID: accountDevice.id, source: "cursor", input: 999)],
                hourly: [hour(deviceID: accountDevice.id, source: "cursor")]
            )
        ]))
    }

    // MARK: - SigV4 Test Verification Helper

    private func expectedSigV4Signature(
        method: String,
        canonicalURI: String,
        canonicalQuery: String,
        headers: [(String, String)],
        payloadHash: String,
        amzDate: String,
        dateStamp: String,
        region: String,
        secretKey: String
    ) -> String {
        let sorted = headers.sorted { $0.0 < $1.0 }
        let canonicalHeaders = sorted.map { "\($0.0):\($0.1)\n" }.joined()
        let signedHeaders = sorted.map(\.0).joined(separator: ";")
        let canonicalRequest = [
            method,
            canonicalURI,
            canonicalQuery,
            canonicalHeaders,
            signedHeaders,
            payloadHash,
        ].joined(separator: "\n")
        let scope = "\(dateStamp)/\(region)/s3/aws4_request"
        let canonicalHash = SHA256.hash(data: Data(canonicalRequest.utf8)).map { String(format: "%02x", $0) }.joined()
        let stringToSign = "AWS4-HMAC-SHA256\n\(amzDate)\n\(scope)\n\(canonicalHash)"

        func hmac(_ key: Data, _ msg: String) -> Data {
            Data(HMAC<SHA256>.authenticationCode(for: Data(msg.utf8), using: SymmetricKey(data: key)))
        }
        let kDate = hmac(Data(("AWS4" + secretKey).utf8), dateStamp)
        let kRegion = hmac(kDate, region)
        let kService = hmac(kRegion, "s3")
        let kSigning = hmac(kService, "aws4_request")
        return hmac(kSigning, stringToSign).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Test Doubles

private struct S3FixtureStore: UsageStore {
    let devices: [Device]
    let daily: [UsageRecord]
    let hours: [HourlyUsage]
    func records() -> [UsageRecord] { daily }
    func hourly() -> [HourlyUsage] { hours }
}

private struct RecordedS3Request: Sendable {
    let method: String
    let url: URL
    let headers: [String: String]
    let body: Data?
}

private final class CachePolicyRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recordedMethods: [String] = []
    private var recordedPolicies: [URLRequest.CachePolicy] = []

    func record(_ request: URLRequest) {
        lock.lock()
        defer { lock.unlock() }
        recordedMethods.append(request.httpMethod ?? "")
        recordedPolicies.append(request.cachePolicy)
    }

    var methods: [String] {
        lock.lock()
        defer { lock.unlock() }
        return recordedMethods
    }

    var policies: [URLRequest.CachePolicy] {
        lock.lock()
        defer { lock.unlock() }
        return recordedPolicies
    }
}

private final class DeviceManifestStubState: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var responses: [(headers: [String: String], body: Data)] = []

    func reset(_ responses: [(headers: [String: String], body: Data)]) {
        lock.lock()
        defer { lock.unlock() }
        count = 0
        self.responses = responses
    }

    func nextResponse() -> (headers: [String: String], body: Data)? {
        lock.lock()
        defer { lock.unlock() }
        guard count < responses.count else { return nil }
        let response = responses[count]
        count += 1
        return response
    }

    var requestCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

private final class DeviceManifestURLProtocol: URLProtocol {
    private static let stub = DeviceManifestStubState()

    static func reset(responses: [(headers: [String: String], body: Data)]) {
        DeviceManifestURLProtocol.stub.reset(responses)
    }

    static var requestCount: Int { DeviceManifestURLProtocol.stub.requestCount }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let stubResponse = DeviceManifestURLProtocol.stub.nextResponse() else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: stubResponse.headers
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .allowed)
        client?.urlProtocol(self, didLoad: stubResponse.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class ConcurrencyTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var current = 0
    private var peak = 0

    func enter() {
        lock.lock()
        current += 1
        if current > peak { peak = current }
        lock.unlock()
    }

    func exit() {
        lock.lock()
        current -= 1
        lock.unlock()
    }

    var maxInFlight: Int {
        lock.lock()
        defer { lock.unlock() }
        return peak
    }
}

private final class MockS3Bucket: @unchecked Sendable {
    private let lock = NSLock()
    private var objects: [String: Data] = [:]
    private var objectHeaders: [String: [String: String]] = [:]
    private var recorded: [RecordedS3Request] = []
    private let listPageSize: Int
    var interceptor: (@Sendable (URLRequest) -> (Data, HTTPURLResponse)?)?
    var asyncInterceptor: (@Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)?)?

    init(listPageSize: Int = 1000) {
        self.listPageSize = listPageSize
    }

    var requests: [RecordedS3Request] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    var allKeys: [String] {
        lock.lock()
        defer { lock.unlock() }
        return Array(objects.keys).sorted()
    }

    func clearRequests() {
        lock.lock()
        defer { lock.unlock() }
        recorded.removeAll()
    }

    func setObject(_ data: Data, key: String) {
        lock.lock()
        defer { lock.unlock() }
        objects[key] = data
        objectHeaders.removeValue(forKey: key)
    }

    func object(forKey key: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return objects[key]
    }

    func removeObject(forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        objects.removeValue(forKey: key)
        objectHeaders.removeValue(forKey: key)
    }

    private func handleRequest(_ request: URLRequest, config normalized: S3SyncConfig) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let method = request.httpMethod ?? "GET"
        let record = RecordedS3Request(
            method: method,
            url: url,
            headers: request.allHTTPHeaderFields ?? [:],
            body: request.httpBody
        )
        let (customInterceptor, customAsyncInterceptor): (
            (@Sendable (URLRequest) -> (Data, HTTPURLResponse)?)?,
            (@Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)?)?
        ) = lock.withLock {
            recorded.append(record)
            return (interceptor, asyncInterceptor)
        }

        if let intercepted = try await customAsyncInterceptor?(request) {
            return intercepted
        }
        if let intercepted = customInterceptor?(request) {
            return intercepted
        }

        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        let queryItems = components.queryItems ?? []
        let isListV2 = method == "GET" && queryItems.contains(where: { $0.name == "list-type" && $0.value == "2" })
        if isListV2 {
            let prefix = queryItems.first(where: { $0.name == "prefix" })?.value ?? ""
            let delimiter = queryItems.first(where: { $0.name == "delimiter" })?.value
            let token = queryItems.first(where: { $0.name == "continuation-token" })?.value
            let xml = renderListXML(prefix: prefix, delimiter: delimiter, continuationToken: token)
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (Data(xml.utf8), response)
        }

        let key = extractKey(from: components.path, config: normalized)
        switch method {
        case "GET":
            let (data, headers) = lock.withLock { (objects[key], objectHeaders[key]) }
            if let data {
                return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!)
            }
            let xml = "<Error><Code>NoSuchKey</Code></Error>"
            return (Data(xml.utf8), HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!)
        case "HEAD":
            let (exists, headers) = lock.withLock { (objects[key] != nil, objectHeaders[key]) }
            if exists {
                return (Data(), HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!)
            }
            return (Data(), HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!)
        case "PUT":
            let metaHeaders = (request.allHTTPHeaderFields ?? [:]).filter { $0.key.lowercased().hasPrefix("x-amz-meta-") }
            lock.withLock {
                objects[key] = request.httpBody ?? Data()
                objectHeaders[key] = metaHeaders
            }
            return (Data(), HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        case "DELETE":
            lock.withLock {
                _ = objects.removeValue(forKey: key)
                _ = objectHeaders.removeValue(forKey: key)
            }
            return (Data(), HTTPURLResponse(url: url, statusCode: 204, httpVersion: "HTTP/1.1", headerFields: nil)!)
        default:
            return (Data(), HTTPURLResponse(url: url, statusCode: 405, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }
    }

    func makeTransport(for config: S3SyncConfig) -> S3ObjectClient.HTTPTransport {
        let normalized = config.normalized()
        return { [self] request in
            try await handleRequest(request, config: normalized)
        }
    }

    private func extractKey(from path: String, config: S3SyncConfig) -> String {
        var segments = path.split(separator: "/").map(String.init)
        if config.addressingStyle == .path, segments.first == config.bucket {
            segments.removeFirst()
        }
        return segments.joined(separator: "/")
    }

    private func renderListXML(prefix: String, delimiter: String?, continuationToken: String?) -> String {
        lock.lock()
        let matchingKeys = objects.keys.filter { $0.hasPrefix(prefix) }.sorted()
        lock.unlock()

        var entries: [(isPrefix: Bool, value: String)] = []
        if let delimiter, !delimiter.isEmpty {
            var seenPrefixes = Set<String>()
            for key in matchingKeys {
                let remainder = String(key.dropFirst(prefix.count))
                if let range = remainder.range(of: delimiter) {
                    let commonPrefix = prefix + String(remainder[..<range.upperBound])
                    if seenPrefixes.insert(commonPrefix).inserted {
                        entries.append((true, commonPrefix))
                    }
                } else {
                    entries.append((false, key))
                }
            }
        } else {
            entries = matchingKeys.map { (false, $0) }
        }

        let startIndex = continuationToken.flatMap(Int.init) ?? 0
        let endIndex = min(startIndex + listPageSize, entries.count)
        let pageEntries = startIndex < entries.count ? Array(entries[startIndex..<endIndex]) : []
        let isTruncated = endIndex < entries.count

        var xml = #"<?xml version="1.0" encoding="UTF-8"?><ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">"#
        xml += "<Prefix>\(escapeXML(prefix))</Prefix>"
        xml += "<IsTruncated>\(isTruncated ? "true" : "false")</IsTruncated>"
        if isTruncated {
            xml += "<NextContinuationToken>\(endIndex)</NextContinuationToken>"
        }
        for entry in pageEntries where !entry.isPrefix {
            xml += "<Contents><Key>\(escapeXML(entry.value))</Key></Contents>"
        }
        for entry in pageEntries where entry.isPrefix {
            xml += "<CommonPrefixes><Prefix>\(escapeXML(entry.value))</Prefix></CommonPrefixes>"
        }
        xml += "</ListBucketResult>"
        return xml
    }

    private func escapeXML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
