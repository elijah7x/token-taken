import CommonCrypto
import Foundation
import Security

/// Decrypts Cursor 3.35+ Electron `safeStorage` access tokens stored in `state.vscdb`.
///
/// Electron on macOS encrypts strings with AES-128-CBC (PKCS7 padding, 16-byte IV of `0x20`),
/// deriving the 16-byte key via PBKDF2-HMAC-SHA1 (`saltysalt`, 1003 iterations) from the
/// `Cursor Safe Storage` Keychain generic password, and prefixes the ciphertext with ASCII `v10`.
/// Cursor then base64-encodes that payload and stores it under the `cursor-safe-storage:v1:` prefix.
///
/// No password, derived key, ciphertext, or decrypted token is ever included in an error or log.
public enum CursorSafeStorage: Sendable {
    public typealias PasswordProvider = @Sendable () throws -> Data

    public static let prefix = "cursor-safe-storage:v1:"

    private static let keychainService = "Cursor Safe Storage"
    private static let versionHeader = Data("v10".utf8)
    private static let pbkdf2Salt = Array("saltysalt".utf8)
    private static let pbkdf2Iterations: UInt32 = 1003
    private static let aesIV = [UInt8](repeating: 0x20, count: Int(kCCBlockSizeAES128))

    public enum Error: Swift.Error, LocalizedError, Equatable, Sendable {
        case keychainDeclined
        case keychainItemNotFound
        case keychainFailure(OSStatus)
        case invalidFormat
        case decryptionFailed

        public var errorDescription: String? {
            switch self {
            case .keychainDeclined:
                "Keychain access to Cursor's sign-in was declined"
            case .keychainItemNotFound:
                "Cursor Safe Storage Keychain item was not found"
            case .keychainFailure(let status):
                "Could not read Cursor Safe Storage from Keychain (OSStatus \(status))"
            case .invalidFormat:
                "Encrypted Cursor access token has an unsupported format"
            case .decryptionFailed:
                "Could not decrypt Cursor access token"
            }
        }
    }

    /// Reads the `Cursor Safe Storage` generic password item from the user's macOS Keychain.
    public static func liveKeychainPassword() throws -> Data {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, !data.isEmpty else {
                throw Error.keychainFailure(errSecDecode)
            }
            return data
        case errSecUserCanceled, errSecAuthFailed:
            throw Error.keychainDeclined
        // A locked keychain (screen locked, right after wake) is transient, not a user decline.
        case errSecInteractionNotAllowed:
            throw Error.keychainFailure(status)
        case errSecItemNotFound:
            throw Error.keychainItemNotFound
        default:
            throw Error.keychainFailure(status)
        }
    }

    /// Decrypts a `cursor-safe-storage:v1:` value using the given Keychain password bytes.
    public static func decrypt(_ stored: String, password: Data) throws -> String {
        guard stored.hasPrefix(prefix) else {
            throw Error.invalidFormat
        }
        let encoded = String(stored.dropFirst(prefix.count))
        guard !encoded.isEmpty, let payload = Data(base64Encoded: encoded) else {
            throw Error.invalidFormat
        }
        guard payload.count > versionHeader.count,
              payload.prefix(versionHeader.count) == versionHeader else {
            throw Error.invalidFormat
        }
        let ciphertext = Array(payload.dropFirst(versionHeader.count))
        guard !ciphertext.isEmpty, ciphertext.count % Int(kCCBlockSizeAES128) == 0 else {
            throw Error.invalidFormat
        }

        var key = try deriveKey(password: password)
        defer { zeroBytes(&key) }

        var plaintext = try crypt(
            operation: CCOperation(kCCDecrypt),
            input: ciphertext,
            key: key
        )
        defer { zeroBytes(&plaintext) }

        guard let token = String(bytes: plaintext, encoding: .utf8) else {
            throw Error.decryptionFailed
        }
        return token
    }

    /// Encrypts a plaintext token into the `cursor-safe-storage:v1:` format. Used only by tests.
    static func encrypt(_ token: String, password: Data) throws -> String {
        var key = try deriveKey(password: password)
        defer { zeroBytes(&key) }

        let plaintext = Array(token.utf8)
        let ciphertext = try crypt(
            operation: CCOperation(kCCEncrypt),
            input: plaintext,
            key: key
        )
        var payload = versionHeader
        payload.append(contentsOf: ciphertext)
        return prefix + payload.base64EncodedString()
    }

    private static func deriveKey(password: Data) throws -> [UInt8] {
        guard !password.isEmpty else {
            throw Error.decryptionFailed
        }
        var passwordChars = password.map { Int8(bitPattern: $0) }
        defer {
            for index in passwordChars.indices {
                passwordChars[index] = 0
            }
        }
        var key = [UInt8](repeating: 0, count: Int(kCCKeySizeAES128))
        let status: Int32 = passwordChars.withUnsafeBufferPointer { passwordBuffer in
            pbkdf2Salt.withUnsafeBufferPointer { saltBuffer in
                key.withUnsafeMutableBufferPointer { keyBuffer in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBuffer.baseAddress,
                        passwordBuffer.count,
                        saltBuffer.baseAddress,
                        saltBuffer.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1),
                        pbkdf2Iterations,
                        keyBuffer.baseAddress,
                        keyBuffer.count
                    )
                }
            }
        }
        guard status == CCCryptorStatus(kCCSuccess) else {
            zeroBytes(&key)
            throw Error.decryptionFailed
        }
        return key
    }

    private static func crypt(
        operation: CCOperation,
        input: [UInt8],
        key: [UInt8]
    ) throws -> [UInt8] {
        let outputCapacity = input.count + Int(kCCBlockSizeAES128)
        var output = [UInt8](repeating: 0, count: outputCapacity)
        var outputLength = 0

        let status: CCCryptorStatus = key.withUnsafeBytes { keyBuffer in
            aesIV.withUnsafeBytes { ivBuffer in
                input.withUnsafeBytes { inputBuffer in
                    output.withUnsafeMutableBytes { outputBuffer in
                        CCCrypt(
                            operation,
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBuffer.baseAddress,
                            keyBuffer.count,
                            ivBuffer.baseAddress,
                            inputBuffer.baseAddress ?? ivBuffer.baseAddress,
                            inputBuffer.count,
                            outputBuffer.baseAddress,
                            outputBuffer.count,
                            &outputLength
                        )
                    }
                }
            }
        }
        guard status == CCCryptorStatus(kCCSuccess),
              outputLength >= 0,
              outputLength <= output.count else {
            zeroBytes(&output)
            throw Error.decryptionFailed
        }
        if outputLength == output.count {
            return output
        }
        let result = Array(output.prefix(outputLength))
        zeroBytes(&output)
        return result
    }

    private static func zeroBytes(_ bytes: inout [UInt8]) {
        for index in bytes.indices {
            bytes[index] = 0
        }
    }
}
