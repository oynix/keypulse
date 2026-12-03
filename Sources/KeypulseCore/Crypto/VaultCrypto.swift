import Foundation
import CryptoKit
import CommonCrypto

/// 加密保险库磁盘存储结构（AES-256-GCM + PBKDF2-HMAC-SHA256）
public struct EncryptedVaultEnvelope: Codable, Equatable {
    public let version: Int
    public let iterations: Int
    public let salt: String
    public let nonce: String
    public let ciphertext: String
    public let tag: String

    public init(
        version: Int = 1,
        iterations: Int,
        salt: String,
        nonce: String,
        ciphertext: String,
        tag: String
    ) {
        self.version = version
        self.iterations = iterations
        self.salt = salt
        self.nonce = nonce
        self.ciphertext = ciphertext
        self.tag = tag
    }
}

public enum VaultCryptoError: LocalizedError, Equatable {
    case emptyPassword
    case keyDerivationFailed
    case invalidEnvelope
    case invalidPasswordOrCorrupted

    public var errorDescription: String? {
        switch self {
        case .emptyPassword:
            return "主密码不能为空"
        case .keyDerivationFailed:
            return "密钥派生失败"
        case .invalidEnvelope:
            return "加密库格式异常"
        case .invalidPasswordOrCorrupted:
            return "主密码错误或数据已损坏"
        }
    }
}

/// 零第三方依赖本地保险库加解密模块（CryptoKit AES-256-GCM + CommonCrypto PBKDF2）
public enum VaultCrypto {
    public static let defaultIterations: Int = 200_000
    private static let saltLength: Int = 32
    private static let keyLength: Int = 32

    public static func randomBytes(count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        guard status == errSecSuccess else {
            throw VaultCryptoError.keyDerivationFailed
        }
        return Data(bytes)
    }

    /// 使用 PBKDF2-HMAC-SHA256 从主密码与随机盐派生 256 位对称密钥
    public static func deriveKey(password: String, salt: Data, iterations: Int = defaultIterations) throws -> SymmetricKey {
        guard !password.isEmpty else {
            throw VaultCryptoError.emptyPassword
        }
        let passwordData = Data(password.utf8)
        var derivedBytes = [UInt8](repeating: 0, count: keyLength)

        let status = derivedBytes.withUnsafeMutableBytes { derivedRaw in
            salt.withUnsafeBytes { saltRaw in
                passwordData.withUnsafeBytes { passwordRaw in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordRaw.baseAddress?.assumingMemoryBound(to: Int8.self),
                        passwordData.count,
                        saltRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(iterations),
                        derivedRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        keyLength
                    )
                }
            }
        }

        guard status == kCCSuccess else {
            throw VaultCryptoError.keyDerivationFailed
        }
        return SymmetricKey(data: Data(derivedBytes))
    }

    /// 加密明文数据为 JSON 封装的 AES-256-GCM 密文
    public static func encrypt(plaintext: Data, password: String, iterations: Int = defaultIterations) throws -> Data {
        let salt = try randomBytes(count: saltLength)
        let key = try deriveKey(password: password, salt: salt, iterations: iterations)
        let sealedBox = try AES.GCM.seal(plaintext, using: key)

        let envelope = EncryptedVaultEnvelope(
            version: 1,
            iterations: iterations,
            salt: salt.base64EncodedString(),
            nonce: Data(sealedBox.nonce).base64EncodedString(),
            ciphertext: sealedBox.ciphertext.base64EncodedString(),
            tag: sealedBox.tag.base64EncodedString()
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(envelope)
    }

    /// 使用主密码解密 JSON 封装的 AES-256-GCM 密文
    public static func decrypt(encryptedData: Data, password: String) throws -> Data {
        guard !password.isEmpty else {
            throw VaultCryptoError.emptyPassword
        }
        let envelope: EncryptedVaultEnvelope
        do {
            envelope = try JSONDecoder().decode(EncryptedVaultEnvelope.self, from: encryptedData)
        } catch {
            throw VaultCryptoError.invalidEnvelope
        }

        guard let salt = Data(base64Encoded: envelope.salt),
              let nonceData = Data(base64Encoded: envelope.nonce),
              let ciphertext = Data(base64Encoded: envelope.ciphertext),
              let tag = Data(base64Encoded: envelope.tag) else {
            throw VaultCryptoError.invalidEnvelope
        }

        let key = try deriveKey(password: password, salt: salt, iterations: max(envelope.iterations, 10_000))
        do {
            let nonce = try AES.GCM.Nonce(data: nonceData)
            let sealedBox = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            return try AES.GCM.open(sealedBox, using: key)
        } catch {
            throw VaultCryptoError.invalidPasswordOrCorrupted
        }
    }
}
