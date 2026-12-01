import Foundation

/// TOTP 哈希算法类型（遵循 RFC 6238）
public enum TOTPAlgorithm: String, Codable, CaseIterable, Identifiable, Sendable {
    case sha1 = "SHA1"
    case sha256 = "SHA256"
    case sha512 = "SHA512"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sha1: return "SHA-1（默认）"
        case .sha256: return "SHA-256"
        case .sha512: return "SHA-512"
        }
    }
}

/// 单个 TOTP 验证器账号数据模型
public struct TOTPAccount: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    /// 服务提供商 / 发行方（如 GitHub、Google、AWS）
    public var issuer: String
    /// 账户名 / 邮箱 / 备注
    public var accountName: String
    /// Base32 编码的密钥（规范化存储：大写、去除空格和连字符）
    public var secret: String
    /// 哈希算法（默认 SHA1）
    public var algorithm: TOTPAlgorithm
    /// 验证码位数（常见 6 或 8 位）
    public var digits: Int
    /// 刷新周期（秒，常见 30 秒）
    public var period: Int
    /// 创建时间
    public var createdAt: Date
    /// 最后修改时间
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        issuer: String,
        accountName: String,
        secret: String,
        algorithm: TOTPAlgorithm = .sha1,
        digits: Int = 6,
        period: Int = 30,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.issuer = issuer.trimmingCharacters(in: .whitespacesAndNewlines)
        self.accountName = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.secret = Base32.normalize(secret)
        self.algorithm = algorithm
        self.digits = digits
        self.period = period
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// 展示标题：优先使用发行方，若为空则回退到账户名
    public var displayTitle: String {
        if !issuer.isEmpty {
            return issuer
        }
        return accountName.isEmpty ? "未命名账号" : accountName
    }

    /// 展示副标题
    public var displaySubtitle: String {
        if !issuer.isEmpty && !accountName.isEmpty {
            return accountName
        }
        return ""
    }
}

/// JSON 导出/导入包装结构
public struct TOTPExportPayload: Codable, Equatable {
    public let version: Int
    public let exportedAt: Date
    public let accounts: [TOTPAccount]

    public init(version: Int = 1, exportedAt: Date = Date(), accounts: [TOTPAccount]) {
        self.version = version
        self.exportedAt = exportedAt
        self.accounts = accounts
    }
}
