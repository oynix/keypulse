import Foundation

/// GitHub Release 更新信息
public struct AppReleaseInfo: Equatable, Sendable {
    public let version: String
    public let tagName: String
    public let releaseNotes: String
    public let htmlURL: URL
    public let downloadURL: URL?
    public let assetName: String?

    public init(
        version: String,
        tagName: String,
        releaseNotes: String,
        htmlURL: URL,
        downloadURL: URL?,
        assetName: String?
    ) {
        self.version = version
        self.tagName = tagName
        self.releaseNotes = releaseNotes
        self.htmlURL = htmlURL
        self.downloadURL = downloadURL
        self.assetName = assetName
    }
}

public enum UpdateCheckError: LocalizedError, Equatable {
    case invalidResponse
    case httpError(statusCode: Int)
    case decodingFailed
    case noReleaseFound

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "无法解析更新服务器响应"
        case .httpError(let statusCode):
            return "检查更新失败（HTTP \(statusCode)）"
        case .decodingFailed:
            return "更新信息格式异常"
        case .noReleaseFound:
            return "暂未找到已发布的版本"
        }
    }
}

/// 零依赖 GitHub Releases 版本检查器
public enum UpdateChecker {
    public static let defaultRepository = "oynix/keypulse"

    struct GitHubReleasePayload: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadURL: String

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
            }
        }

        let tagName: String
        let body: String?
        let htmlURL: String
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case body
            case htmlURL = "html_url"
            case assets
        }
    }

    /// 去除版本号前导 v/V 和首尾空白
    public static func normalizeVersion(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    /// 语义化版本号比较：remote 是否严格大于 current
    public static func isNewerVersion(_ remote: String, than current: String) -> Bool {
        let remoteParts = versionComponents(remote)
        let currentParts = versionComponents(current)
        let count = max(remoteParts.count, currentParts.count)
        guard count > 0 else { return false }

        for index in 0..<count {
            let r = index < remoteParts.count ? remoteParts[index] : 0
            let c = index < currentParts.count ? currentParts[index] : 0
            if r != c {
                return r > c
            }
        }
        return false
    }

    private static func versionComponents(_ raw: String) -> [Int] {
        let normalized = normalizeVersion(raw)
        // 忽略预发布后缀（如 -beta.1）与构建元数据（如 +123）
        let core = normalized.split(whereSeparator: { $0 == "-" || $0 == "+" }).first.map(String.init) ?? normalized
        return core.split(separator: ".").map { Int($0) ?? 0 }
    }

    /// 根据芯片架构选择最合适的 macOS 应用 zip 安装包（排除浏览器扩展包）
    public static func selectPreferredAsset(
        from assets: [(name: String, url: URL)],
        isARM64: Bool
    ) -> (name: String, url: URL)? {
        let zipAssets = assets.filter {
            let lower = $0.name.lowercased()
            return lower.hasSuffix(".zip") && !lower.contains("extension")
        }
        guard !zipAssets.isEmpty else { return nil }

        if isARM64 {
            if let arm = zipAssets.first(where: { $0.name.lowercased().contains("arm64") }) {
                return arm
            }
            if let universal = zipAssets.first(where: { $0.name.lowercased().contains("universal") }) {
                return universal
            }
        } else {
            if let universal = zipAssets.first(where: { $0.name.lowercased().contains("universal") }) {
                return universal
            }
            if let x86 = zipAssets.first(where: { $0.name.lowercased().contains("x86_64") }) {
                return x86
            }
        }

        return zipAssets.first
    }

    /// 解析 GitHub Release JSON 数据
    public static func parseRelease(data: Data, isARM64: Bool) throws -> AppReleaseInfo {
        let payload: GitHubReleasePayload
        do {
            payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
        } catch {
            throw UpdateCheckError.decodingFailed
        }

        guard let htmlURL = URL(string: payload.htmlURL) else {
            throw UpdateCheckError.decodingFailed
        }

        let mappedAssets: [(name: String, url: URL)] = payload.assets.compactMap { asset in
            guard let url = URL(string: asset.browserDownloadURL) else { return nil }
            return (asset.name, url)
        }
        let preferred = selectPreferredAsset(from: mappedAssets, isARM64: isARM64)

        return AppReleaseInfo(
            version: normalizeVersion(payload.tagName),
            tagName: payload.tagName,
            releaseNotes: (payload.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            htmlURL: htmlURL,
            downloadURL: preferred?.url,
            assetName: preferred?.name
        )
    }

    /// 从 GitHub Releases API 获取最新版本
    public static func fetchLatestRelease(
        repository: String = defaultRepository,
        session: URLSession = .shared
    ) async throws -> AppReleaseInfo {
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else {
            throw UpdateCheckError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Keypulse", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateCheckError.invalidResponse
        }

        if http.statusCode == 404 {
            throw UpdateCheckError.noReleaseFound
        }
        guard (200...299).contains(http.statusCode) else {
            throw UpdateCheckError.httpError(statusCode: http.statusCode)
        }

        #if arch(arm64)
        let isARM64 = true
        #else
        let isARM64 = false
        #endif

        return try parseRelease(data: data, isARM64: isARM64)
    }
}
