import Foundation

/// 解析与生成 otpauth://totp/... 标准 URI
public enum OTPAuthURIParser {
    public enum ParseError: LocalizedError, Equatable {
        case invalidURL
        case unsupportedScheme(String)
        case unsupportedType(String)
        case missingSecret
        case invalidSecret(String)

        public var errorDescription: String? {
            switch self {
            case .invalidURL:
                return "无效的 otpauth:// 链接格式"
            case .unsupportedScheme(let scheme):
                return "不支持的协议：\(scheme)（应为 otpauth）"
            case .unsupportedType(let type):
                return "暂不支持的验证类型：\(type)（仅支持 totp）"
            case .missingSecret:
                return "链接中缺少 secret 参数"
            case .invalidSecret(let reason):
                return "链接中的密钥无效：\(reason)"
            }
        }
    }

    /// 解析形如 `otpauth://totp/GitHub:alice@example.com?secret=JBSWY3DPEHPK3PXP&issuer=GitHub&algorithm=SHA1&digits=6&period=30` 的链接
    public static func parse(_ uriString: String) throws -> TOTPAccount {
        let trimmed = uriString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed) else {
            throw ParseError.invalidURL
        }

        guard let scheme = components.scheme?.lowercased(), scheme == "otpauth" else {
            throw ParseError.unsupportedScheme(components.scheme ?? "")
        }

        guard let host = components.host?.lowercased(), host == "totp" else {
            throw ParseError.unsupportedType(components.host ?? "")
        }

        let queryItems = components.queryItems ?? []
        func queryValue(_ name: String) -> String? {
            queryItems.first { $0.name.lowercased() == name.lowercased() }?.value
        }

        guard let rawSecret = queryValue("secret"), !rawSecret.isEmpty else {
            throw ParseError.missingSecret
        }

        do {
            _ = try Base32.decode(rawSecret)
        } catch {
            throw ParseError.invalidSecret(error.localizedDescription)
        }

        // 解析路径 label，例如 "/GitHub:alice@example.com" 或 "/alice@example.com"
        var rawPath = components.path
        if rawPath.hasPrefix("/") {
            rawPath.removeFirst()
        }
        let decodedLabel = rawPath.removingPercentEncoding ?? rawPath

        var labelIssuer = ""
        var accountName = decodedLabel
        if let colonIndex = decodedLabel.firstIndex(of: ":") {
            labelIssuer = String(decodedLabel[..<colonIndex]).trimmingCharacters(in: .whitespaces)
            accountName = String(decodedLabel[decodedLabel.index(after: colonIndex)...]).trimmingCharacters(in: .whitespaces)
        }

        let queryIssuer = queryValue("issuer")?.trimmingCharacters(in: .whitespaces) ?? ""
        let issuer = !queryIssuer.isEmpty ? queryIssuer : labelIssuer

        let algorithm: TOTPAlgorithm
        if let algoRaw = queryValue("algorithm")?.uppercased(),
           let parsedAlgo = TOTPAlgorithm(rawValue: algoRaw) {
            algorithm = parsedAlgo
        } else {
            algorithm = .sha1
        }

        let digits: Int
        if let digitsRaw = queryValue("digits"), let d = Int(digitsRaw), (6...8).contains(d) {
            digits = d
        } else {
            digits = 6
        }

        let period: Int
        if let periodRaw = queryValue("period"), let p = Int(periodRaw), p > 0 {
            period = p
        } else {
            period = 30
        }

        return TOTPAccount(
            issuer: issuer,
            accountName: accountName,
            secret: rawSecret,
            algorithm: algorithm,
            digits: digits,
            period: period
        )
    }

    /// 将账号转换为标准的 otpauth://totp/... 链接
    public static func makeURI(for account: TOTPAccount) -> String {
        var components = URLComponents()
        components.scheme = "otpauth"
        components.host = "totp"

        let label: String
        if !account.issuer.isEmpty && !account.accountName.isEmpty {
            label = "\(account.issuer):\(account.accountName)"
        } else if !account.issuer.isEmpty {
            label = account.issuer
        } else {
            label = account.accountName
        }
        components.path = "/\(label)"

        var items: [URLQueryItem] = [
            URLQueryItem(name: "secret", value: account.secret)
        ]
        if !account.issuer.isEmpty {
            items.append(URLQueryItem(name: "issuer", value: account.issuer))
        }
        items.append(URLQueryItem(name: "algorithm", value: account.algorithm.rawValue))
        items.append(URLQueryItem(name: "digits", value: String(account.digits)))
        items.append(URLQueryItem(name: "period", value: String(account.period)))
        components.queryItems = items

        return components.string ?? ""
    }
}
