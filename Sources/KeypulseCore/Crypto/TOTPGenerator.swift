import Foundation
import CryptoKit

/// 遵循 RFC 6238 / RFC 4226 的 TOTP 一次性验证码生成器
public enum TOTPGenerator {
    public enum GeneratorError: LocalizedError, Equatable {
        case invalidDigits(Int)
        case invalidPeriod(Int)
        case invalidSecret(String)

        public var errorDescription: String? {
            switch self {
            case .invalidDigits(let d):
                return "不支持的验证码位数：\(d)（需在 6 到 8 位之间）"
            case .invalidPeriod(let p):
                return "无效的刷新周期：\(p) 秒（需大于 0）"
            case .invalidSecret(let reason):
                return reason
            }
        }
    }

    /// 为指定账号生成当前时间的 TOTP 验证码
    public static func generateCode(for account: TOTPAccount, at date: Date = Date()) throws -> String {
        try generateCode(
            secretBase32: account.secret,
            algorithm: account.algorithm,
            digits: account.digits,
            period: account.period,
            at: date
        )
    }

    /// 根据参数生成 TOTP 验证码
    public static func generateCode(
        secretBase32: String,
        algorithm: TOTPAlgorithm = .sha1,
        digits: Int = 6,
        period: Int = 30,
        at date: Date = Date()
    ) throws -> String {
        guard (6...8).contains(digits) else {
            throw GeneratorError.invalidDigits(digits)
        }
        guard period > 0 else {
            throw GeneratorError.invalidPeriod(period)
        }

        let secretData: Data
        do {
            secretData = try Base32.decode(secretBase32)
        } catch {
            throw GeneratorError.invalidSecret(error.localizedDescription)
        }

        return generateCode(
            secretData: secretData,
            algorithm: algorithm,
            digits: digits,
            period: period,
            at: date
        )
    }

    /// 直接从原始密钥字节生成 TOTP 验证码（便于 RFC 测试向量验证）
    public static func generateCode(
        secretData: Data,
        algorithm: TOTPAlgorithm = .sha1,
        digits: Int = 6,
        period: Int = 30,
        at date: Date = Date()
    ) -> String {
        let timestamp = max(0, Int64(floor(date.timeIntervalSince1970)))
        let counter = UInt64(timestamp / Int64(period))
        var bigEndianCounter = counter.bigEndian
        let counterData = Data(bytes: &bigEndianCounter, count: MemoryLayout<UInt64>.size)

        let key = SymmetricKey(data: secretData)
        let hashBytes: [UInt8]
        switch algorithm {
        case .sha1:
            let mac = HMAC<Insecure.SHA1>.authenticationCode(for: counterData, using: key)
            hashBytes = Array(mac)
        case .sha256:
            let mac = HMAC<SHA256>.authenticationCode(for: counterData, using: key)
            hashBytes = Array(mac)
        case .sha512:
            let mac = HMAC<SHA512>.authenticationCode(for: counterData, using: key)
            hashBytes = Array(mac)
        }

        // Dynamic Truncation (RFC 4226 Section 5.4)
        let offset = Int(hashBytes[hashBytes.count - 1] & 0x0F)
        let truncatedHash =
            (UInt32(hashBytes[offset] & 0x7F) << 24) |
            (UInt32(hashBytes[offset + 1]) << 16) |
            (UInt32(hashBytes[offset + 2]) << 8) |
            UInt32(hashBytes[offset + 3])

        let modulo = UInt32(pow(10.0, Double(digits)))
        let otp = truncatedHash % modulo
        return String(format: "%0*u", digits, otp)
    }

    /// 计算当前周期剩余秒数（范围：1...period）
    public static func remainingSeconds(period: Int, at date: Date = Date()) -> Int {
        guard period > 0 else { return 0 }
        let elapsed = Int(floor(date.timeIntervalSince1970)) % period
        return period - elapsed
    }

    /// 计算当前周期的剩余进度比例（范围：0.0...1.0，平滑变化）
    public static func remainingProgress(period: Int, at date: Date = Date()) -> Double {
        guard period > 0 else { return 0 }
        let p = Double(period)
        let elapsed = date.timeIntervalSince1970.truncatingRemainder(dividingBy: p)
        let normalizedElapsed = elapsed >= 0 ? elapsed : elapsed + p
        return max(0, min(1, (p - normalizedElapsed) / p))
    }

    /// 将验证码按易读方式分组（例如 6 位显示为 "123 456"，8 位显示为 "1234 5678"）
    public static func formatCode(_ code: String) -> String {
        switch code.count {
        case 6:
            let idx = code.index(code.startIndex, offsetBy: 3)
            return "\(code[..<idx]) \(code[idx...])"
        case 8:
            let idx = code.index(code.startIndex, offsetBy: 4)
            return "\(code[..<idx]) \(code[idx...])"
        default:
            return code
        }
    }
}
