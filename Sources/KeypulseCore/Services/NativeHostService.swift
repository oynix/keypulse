import Foundation

/// 浏览器扩展请求模型（通过 Chromium Native Messaging 传入）
public struct NativeHostRequest: Codable, Equatable, Sendable {
    /// 支持动作："ping" | "query"（2FA 验证码）| "query_credentials"（严格域名匹配账密）| "unlock"（唤出主窗口解锁）
    public let action: String
    public let host: String?
    public let query: String?

    public init(action: String, host: String? = nil, query: String? = nil) {
        self.action = action
        self.host = host
        self.query = query
    }
}

/// 返回给浏览器扩展的脱敏 2FA 验证码条目（严禁包含 secret 或 password）
public struct NativeHostAccountItem: Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let code: String
    public let formattedCode: String
    public let remaining: Int
    public let period: Int
    public let matched: Bool

    public init(
        id: String,
        title: String,
        subtitle: String,
        code: String,
        formattedCode: String,
        remaining: Int,
        period: Int,
        matched: Bool
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.code = code
        self.formattedCode = formattedCode
        self.remaining = remaining
        self.period = period
        self.matched = matched
    }
}

/// 返回给浏览器扩展的严格域名匹配账密条目（仅限主应用已解锁且域名严格命中）
public struct NativeHostCredentialItem: Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let username: String
    public let password: String
    public let hasTOTP: Bool
    /// 若该账号同时配置了 2FA，随凭据返回当前周期的一次性动态码供填充账密后自动复制（严禁返回 secret）
    public let totpCode: String?
    public let formattedTOTPCode: String?

    public init(
        id: String,
        title: String,
        username: String,
        password: String,
        hasTOTP: Bool,
        totpCode: String? = nil,
        formattedTOTPCode: String? = nil
    ) {
        self.id = id
        self.title = title
        self.username = username
        self.password = password
        self.hasTOTP = hasTOTP
        self.totpCode = totpCode
        self.formattedTOTPCode = formattedTOTPCode
    }
}

/// 返回给浏览器扩展的响应模型
public struct NativeHostResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    /// 主应用当前状态："unlocked" | "locked" | "needs_setup"
    public let state: String?
    public let items: [NativeHostAccountItem]?
    public let credentials: [NativeHostCredentialItem]?
    public let matchedCount: Int?
    public let error: String?

    public init(
        ok: Bool,
        state: String? = nil,
        items: [NativeHostAccountItem]? = nil,
        credentials: [NativeHostCredentialItem]? = nil,
        matchedCount: Int? = nil,
        error: String? = nil
    ) {
        self.ok = ok
        self.state = state
        self.items = items
        self.credentials = credentials
        self.matchedCount = matchedCount
        self.error = error
    }
}

/// 域名匹配与 Native Messaging 协议服务
public enum NativeHostService {
    private static let ignoredSubdomains: Set<String> = [
        "www", "m", "mobile", "login", "signin", "auth", "sso", "oauth",
        "account", "accounts", "id", "passport", "console", "portal",
        "app", "web", "my", "secure", "verify", "2fa", "mfa", "dash", "dashboard"
    ]

    private static let ignoredTLDs: Set<String> = [
        "com", "net", "org", "io", "co", "cn", "jp", "uk", "de", "fr",
        "us", "ca", "au", "hk", "tw", "sg", "dev", "app", "ai", "cloud",
        "edu", "gov", "me", "tv", "cc", "xyz", "top", "info", "biz"
    ]

    /// 归一化页面 host（去端口、去空白、小写）
    public static func normalizeHost(_ host: String) -> String {
        host
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(separator: ":")
            .first
            .map(String.init) ?? ""
    }

    /// 从页面域名提取有意义的品牌/站点关键词（例如 console.aws.amazon.com -> ["aws", "amazon"]）
    public static func extractDomainKeywords(from host: String) -> [String] {
        let cleaned = normalizeHost(host)
        guard !cleaned.isEmpty else { return [] }

        let labels = cleaned.split(separator: ".").map(String.init)
        guard !labels.isEmpty else { return [] }

        var keywords: [String] = []
        for label in labels {
            if label.count < 2 { continue }
            if ignoredSubdomains.contains(label) || ignoredTLDs.contains(label) { continue }
            if !keywords.contains(label) {
                keywords.append(label)
            }
        }

        if keywords.isEmpty, labels.count >= 2 {
            let fallback = labels[labels.count - 2]
            if fallback.count >= 2 {
                keywords.append(fallback)
            }
        }
        return keywords
    }

    /// 严格域名匹配（仅用于用户名与密码自动填充）：必须命中账号显式配置的 domains（精确或合法子域）
    public static func matchesStrictHost(_ account: TOTPAccount, host: String) -> Bool {
        let normalizedHost = normalizeHost(host)
        guard !normalizedHost.isEmpty, !account.domains.isEmpty else { return false }

        for configuredDomain in account.domains {
            let domain = configuredDomain.lowercased()
            if normalizedHost == domain || normalizedHost.hasSuffix("." + domain) {
                return true
            }
        }
        return false
    }

    /// 2FA 域名匹配：若账号已配置自定义域名，仅严格按配置域名匹配；未配置时回退 issuer/accountName 关键词
    public static func matchesHost(_ account: TOTPAccount, host: String) -> Bool {
        if !account.domains.isEmpty {
            return matchesStrictHost(account, host: host)
        }

        let normalizedHost = normalizeHost(host)
        guard !normalizedHost.isEmpty else { return false }

        let keywords = extractDomainKeywords(from: normalizedHost)
        guard !keywords.isEmpty else { return false }

        let fields = [
            normalizeForMatching(account.issuer),
            normalizeForMatching(account.accountName)
        ].filter { !$0.isEmpty }

        for keyword in keywords {
            let normalizedKeyword = normalizeForMatching(keyword)
            guard normalizedKeyword.count >= 2 else { continue }
            if fields.contains(where: { $0.contains(normalizedKeyword) }) {
                return true
            }
        }
        return false
    }

    private static func normalizeForMatching(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// 根据当前主应用的 VaultState 与内存账号列表处理浏览器扩展请求
    public static func handle(
        request: NativeHostRequest,
        vaultState: VaultState,
        accounts: [TOTPAccount],
        at date: Date = Date()
    ) -> NativeHostResponse {
        switch vaultState {
        case .needsSetup:
            return NativeHostResponse(
                ok: false,
                state: "needs_setup",
                error: "请先在 Keypulse 中设置主密码"
            )
        case .locked:
            return NativeHostResponse(
                ok: false,
                state: "locked",
                error: "Keypulse 已锁定，请先解锁"
            )
        case .unlocked:
            return handleUnlocked(request: request, accounts: accounts, at: date)
        }
    }

    /// 兼容原有单测签名（默认视为已解锁状态）
    public static func handle(
        request: NativeHostRequest,
        accounts: [TOTPAccount],
        at date: Date = Date()
    ) -> NativeHostResponse {
        handleUnlocked(request: request, accounts: accounts, at: date)
    }

    private static func handleUnlocked(
        request: NativeHostRequest,
        accounts: [TOTPAccount],
        at date: Date
    ) -> NativeHostResponse {
        switch request.action {
        case "ping":
            return NativeHostResponse(ok: true, state: "unlocked")

        case "query":
            let host = request.host ?? ""
            let query = (request.query ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

            // 仅返回配置了 2FA 密钥的账号
            let totpAccounts = accounts.filter { $0.hasTOTP }
            let filtered: [TOTPAccount]
            if query.isEmpty {
                filtered = totpAccounts
            } else {
                filtered = totpAccounts.filter { AccountSearchMatcher.matches($0, query: query) }
            }

            var matchedItems: [NativeHostAccountItem] = []
            var otherItems: [NativeHostAccountItem] = []

            for account in filtered {
                // 若账号显式配置了匹配域名，在有页面域名上下文时仅域名匹配才返回
                if !host.isEmpty && !account.domains.isEmpty {
                    guard matchesStrictHost(account, host: host) else {
                        continue
                    }
                }

                let code = (try? TOTPGenerator.generateCode(for: account, at: date)) ?? "------"
                let remaining = TOTPGenerator.remainingSeconds(period: account.period, at: date)
                let isMatched = !host.isEmpty && matchesHost(account, host: host)

                let item = NativeHostAccountItem(
                    id: account.id.uuidString,
                    title: account.displayTitle,
                    subtitle: account.displaySubtitle,
                    code: code,
                    formattedCode: TOTPGenerator.formatCode(code),
                    remaining: remaining,
                    period: account.period,
                    matched: isMatched
                )

                if isMatched {
                    matchedItems.append(item)
                } else {
                    otherItems.append(item)
                }
            }

            // 当存在匹配当前站点的验证码且未手动搜索时，仅返回匹配当前站点的条目，避免混入其他无关站点
            let resultItems: [NativeHostAccountItem]
            if query.isEmpty && !matchedItems.isEmpty {
                resultItems = matchedItems
            } else {
                resultItems = matchedItems + otherItems
            }

            return NativeHostResponse(
                ok: true,
                state: "unlocked",
                items: resultItems,
                matchedCount: matchedItems.count
            )

        case "query_credentials":
            let host = request.host ?? ""
            // 用户名与密码必须严格匹配域名，且仅返回非安全笔记、同时设置了用户名和密码的条目
            let matchedCredentials: [NativeHostCredentialItem] = accounts.compactMap { account in
                guard !account.isSecureNote else { return nil }
                guard matchesStrictHost(account, host: host) else { return nil }
                guard !account.accountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && account.hasPassword else {
                    return nil
                }
                let totpCode: String?
                let formattedTOTPCode: String?
                if account.hasTOTP, let generated = try? TOTPGenerator.generateCode(for: account, at: date) {
                    totpCode = generated
                    formattedTOTPCode = TOTPGenerator.formatCode(generated)
                } else {
                    totpCode = nil
                    formattedTOTPCode = nil
                }

                return NativeHostCredentialItem(
                    id: account.id.uuidString,
                    title: account.displayTitle,
                    username: account.accountName,
                    password: account.password,
                    hasTOTP: account.hasTOTP,
                    totpCode: totpCode,
                    formattedTOTPCode: formattedTOTPCode
                )
            }

            return NativeHostResponse(
                ok: true,
                state: "unlocked",
                credentials: matchedCredentials,
                matchedCount: matchedCredentials.count
            )

        default:
            return NativeHostResponse(ok: false, state: "unlocked", error: "Unsupported action: \(request.action)")
        }
    }

    // MARK: - Chromium Native Messaging 帧编解码（4 字节小端序长度前缀 + UTF-8 JSON）

    public static func encodeFrame(_ payload: Data) -> Data {
        var length = UInt32(payload.count).littleEndian
        var frame = Data(bytes: &length, count: 4)
        frame.append(payload)
        return frame
    }

    public static func decodeFrame(from data: Data) -> Data? {
        guard data.count >= 4 else { return nil }
        let length = data.prefix(4).withUnsafeBytes { rawBuffer -> UInt32 in
            UInt32(littleEndian: rawBuffer.load(as: UInt32.self))
        }
        let expectedTotal = 4 + Int(length)
        guard data.count >= expectedTotal else { return nil }
        return data.subdata(in: 4..<expectedTotal)
    }
}
