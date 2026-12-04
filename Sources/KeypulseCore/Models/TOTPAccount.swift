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

/// 保险库条目类型
public enum VaultItemType: String, Codable, CaseIterable, Identifiable, Sendable {
    case login
    case secureNote

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .login: return "登录账号"
        case .secureNote: return "安全笔记"
        }
    }
}

/// 单个保险库条目数据模型（支持登录账号/2FA 与加密安全笔记）
public struct TOTPAccount: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    /// 条目类型（默认登录账号，向后兼容旧版数据）
    public var itemType: VaultItemType
    /// 服务提供商 / 发行方（安全笔记模式下作为标题）
    public var issuer: String
    /// 账户名 / 邮箱 / 备注
    public var accountName: String
    /// 登录密码（可选，与 2FA 密钥一起加密保存在本地保险库）
    public var password: String
    /// Base32 编码的密钥（规范化存储：大写、去除空格和连字符；纯密码或安全笔记条目可为空）
    public var secret: String
    /// 保密纯文本内容（用于安全笔记，如 Recovery Codes、密钥备忘等）
    public var notes: String
    /// 哈希算法（默认 SHA1）
    public var algorithm: TOTPAlgorithm
    /// 验证码位数（常见 6 或 8 位）
    public var digits: Int
    /// 刷新周期（秒，常见 30 秒）
    public var period: Int
    /// 自定义关联域名列表（用于浏览器扩展精确匹配，不在主窗口卡片展示）
    public var domains: [String]
    /// 创建时间
    public var createdAt: Date
    /// 最后修改时间
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        itemType: VaultItemType = .login,
        issuer: String,
        accountName: String = "",
        password: String = "",
        secret: String = "",
        notes: String = "",
        algorithm: TOTPAlgorithm = .sha1,
        digits: Int = 6,
        period: Int = 30,
        domains: [String] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.itemType = itemType
        self.issuer = issuer.trimmingCharacters(in: .whitespacesAndNewlines)
        self.accountName = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.password = password
        self.secret = Base32.normalize(secret)
        self.notes = notes
        self.algorithm = algorithm
        self.digits = digits
        self.period = period
        self.domains = Self.normalizeDomains(domains)
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, itemType, issuer, accountName, password, secret, notes, algorithm, digits, period, domains, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.itemType = try container.decodeIfPresent(VaultItemType.self, forKey: .itemType) ?? .login
        self.issuer = try container.decode(String.self, forKey: .issuer)
        self.accountName = try container.decodeIfPresent(String.self, forKey: .accountName) ?? ""
        self.password = try container.decodeIfPresent(String.self, forKey: .password) ?? ""
        self.secret = try container.decodeIfPresent(String.self, forKey: .secret) ?? ""
        self.notes = try container.decodeIfPresent(String.self, forKey: .notes) ?? ""
        self.algorithm = try container.decodeIfPresent(TOTPAlgorithm.self, forKey: .algorithm) ?? .sha1
        self.digits = try container.decodeIfPresent(Int.self, forKey: .digits) ?? 6
        self.period = try container.decodeIfPresent(Int.self, forKey: .period) ?? 30
        let rawDomains = try container.decodeIfPresent([String].self, forKey: .domains) ?? []
        self.domains = Self.normalizeDomains(rawDomains)
        self.createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    /// 是否为安全笔记条目
    public var isSecureNote: Bool {
        itemType == .secureNote
    }

    /// 是否配置了 2FA 密钥（仅登录账号类型有效）
    public var hasTOTP: Bool {
        itemType == .login && !secret.isEmpty
    }

    /// 是否配置了登录密码（仅登录账号类型有效）
    public var hasPassword: Bool {
        itemType == .login && !password.isEmpty
    }

    /// 是否包含非空保密笔记文本
    public var hasNotes: Bool {
        !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 解析逗号、分号、空格或换行分隔的域名文本
    public static func parseDomains(from text: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",，;；\n\r\t ")
        let rawParts = text.components(separatedBy: separators)
        return normalizeDomains(rawParts)
    }

    /// 归一化域名列表：去除协议、路径、端口、前导通配符，转小写并去重
    public static func normalizeDomains(_ rawList: [String]) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []

        for raw in rawList {
            var item = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !item.isEmpty else { continue }

            if item.contains("://"), let url = URL(string: item), let host = url.host {
                item = host.lowercased()
            } else {
                if let slashIndex = item.firstIndex(of: "/") {
                    item = String(item[..<slashIndex])
                }
                if let colonIndex = item.firstIndex(of: ":") {
                    item = String(item[..<colonIndex])
                }
            }

            if item.hasPrefix("*.") {
                item = String(item.dropFirst(2))
            }
            item = item.trimmingCharacters(in: CharacterSet(charactersIn: ". "))

            guard !item.isEmpty, seen.insert(item).inserted else { continue }
            result.append(item)
        }
        return result
    }

    /// 展示标题：优先使用发行方，若为空则回退到账户名
    public var displayTitle: String {
        if !issuer.isEmpty {
            return issuer
        }
        return accountName.isEmpty ? "未命名账号" : accountName
    }

    /// 展示副标题（安全笔记绝不在主窗口卡片上泄露正文）
    public var displaySubtitle: String {
        if isSecureNote {
            return ""
        }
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
