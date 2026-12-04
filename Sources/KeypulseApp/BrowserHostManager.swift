import Foundation
import AppKit
import KeypulseCore

/// 支持 Chromium Native Messaging 的浏览器类型
enum SupportedBrowser: String, CaseIterable, Identifiable {
    case chrome
    case arc
    case edge
    case brave

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .chrome: return "Google Chrome"
        case .arc: return "Arc"
        case .edge: return "Microsoft Edge"
        case .brave: return "Brave"
        }
    }

    var nativeMessagingDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        switch self {
        case .chrome:
            return appSupport.appendingPathComponent("Google/Chrome/NativeMessagingHosts", isDirectory: true)
        case .arc:
            return appSupport.appendingPathComponent("Arc/User Data/NativeMessagingHosts", isDirectory: true)
        case .edge:
            return appSupport.appendingPathComponent("Microsoft Edge/NativeMessagingHosts", isDirectory: true)
        case .brave:
            return appSupport.appendingPathComponent("BraveSoftware/Brave-Browser/NativeMessagingHosts", isDirectory: true)
        }
    }

    var manifestURL: URL {
        nativeMessagingDirectory.appendingPathComponent("\(BrowserHostManager.hostName).json")
    }

    /// 检测用户机器上是否安装了该浏览器的配置目录
    var isInstalledOnMachine: Bool {
        FileManager.default.fileExists(atPath: nativeMessagingDirectory.deletingLastPathComponent().path)
    }
}

/// 管理 Chromium 浏览器 Native Messaging Host 配置与已授权扩展 ID
@MainActor
final class BrowserHostManager: ObservableObject {
    nonisolated static let hostName = "com.authenticator.keypulse.host"
    /// 与 BrowserExtension/manifest.json 中固定 RSA 公钥对应的永久扩展 ID
    nonisolated static let builtInExtensionID = "gamokokbpjgncdglljajggkbnmpmfpel"

    @Published private(set) var extensionIDs: [String] = []
    @Published var enabledBrowsers: Set<SupportedBrowser> = []
    @Published private(set) var isPreparingExtension: Bool = false
    @Published var feedbackMessage: String?
    @Published var feedbackIsError: Bool = false

    private struct HostManifest: Codable {
        let name: String
        let description: String
        let path: String
        let type: String
        let allowed_origins: [String]
    }

    private var installedHostBinaryURL: URL {
        AccountStore.defaultDataDirectory()
            .appendingPathComponent("KeypulseNativeHost")
    }

    /// 浏览器插件固定存放目录：~/Library/Application Support/Keypulse/BrowserExtension
    var installedExtensionDirectoryURL: URL {
        AccountStore.defaultDataDirectory()
            .appendingPathComponent("BrowserExtension", isDirectory: true)
    }

    /// 查找打包在 Keypulse.app/Contents/Resources/BrowserExtension 中的内置插件目录
    private var bundledExtensionDirectoryURL: URL? {
        guard let resourceURL = Bundle.main.resourceURL else { return nil }
        let candidate = resourceURL.appendingPathComponent("BrowserExtension", isDirectory: true)
        let manifest = candidate.appendingPathComponent("manifest.json")
        return FileManager.default.fileExists(atPath: manifest.path) ? candidate : nil
    }

    /// 查找可用于部署的 KeypulseNativeHost 源文件
    var sourceHostBinaryURL: URL? {
        let fm = FileManager.default
        // 1. 优先使用打包在 Keypulse.app/Contents/MacOS/KeypulseNativeHost 内的二进制
        if let bundleExecutableDir = Bundle.main.executableURL?.deletingLastPathComponent() {
            let bundled = bundleExecutableDir.appendingPathComponent("KeypulseNativeHost")
            if fm.isExecutableFile(atPath: bundled.path) {
                return bundled
            }
        }
        // 2. 兜底：已安装到 Application Support 的二进制
        if fm.isExecutableFile(atPath: installedHostBinaryURL.path) {
            return installedHostBinaryURL
        }
        return nil
    }

    var hasHostBinaryAvailable: Bool {
        sourceHostBinaryURL != nil
    }

    init() {
        reload()
        syncBundledHostBinaryIfNeeded()
        syncBundledExtensionIfInstalled()
    }

    /// 若用户之前已安装浏览器插件，新版 App 启动时自动同步更新该固定目录中的插件文件
    private func syncBundledExtensionIfInstalled() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: installedExtensionDirectoryURL.path),
              let bundled = bundledExtensionDirectoryURL else {
            return
        }
        try? copyExtensionDirectory(from: bundled, to: installedExtensionDirectoryURL)
    }

    /// 准备浏览器插件（优先内置同步，否则自动从 GitHub Release 下载解压）并在 Finder 中选中打开
    func prepareAndRevealBrowserExtension() {
        guard !isPreparingExtension else { return }
        isPreparingExtension = true
        feedbackMessage = nil
        feedbackIsError = false

        let destURL = installedExtensionDirectoryURL

        if let bundled = bundledExtensionDirectoryURL {
            do {
                try copyExtensionDirectory(from: bundled, to: destURL)
                ensureBuiltInExtensionAuthorized()
                isPreparingExtension = false
                NSWorkspace.shared.activateFileViewerSelecting([destURL])
                showFeedback("已准备好插件并自动完成授权，请将 BrowserExtension 拖入浏览器扩展页", isError: false)
                return
            } catch {
                isPreparingExtension = false
                showFeedback("准备插件目录失败：\(error.localizedDescription)", isError: true)
                return
            }
        }

        // 未内置时（如本地开发态），自动从 GitHub 最新 Release 下载扩展压缩包并解压到固定目录
        Task {
            do {
                let zipURL = try await Self.fetchLatestExtensionZipURL()
                let (tempZip, response) = try await URLSession.shared.download(from: zipURL)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    throw UpdateCheckError.httpError(statusCode: http.statusCode)
                }

                try await Task.detached(priority: .userInitiated) {
                    try Self.extractExtensionZip(tempZip, to: destURL)
                }.value

                ensureBuiltInExtensionAuthorized()
                isPreparingExtension = false
                NSWorkspace.shared.activateFileViewerSelecting([destURL])
                showFeedback("已自动下载解压并完成授权，请将 BrowserExtension 拖入浏览器扩展页", isError: false)
            } catch {
                isPreparingExtension = false
                showFeedback("自动下载插件失败：\(error.localizedDescription)", isError: true)
            }
        }
    }

    /// 确保内置固定扩展 ID 已写入浏览器授权清单（开箱即用，无需手动复制粘贴 ID）
    private func ensureBuiltInExtensionAuthorized() {
        if !extensionIDs.contains(Self.builtInExtensionID) {
            extensionIDs.insert(Self.builtInExtensionID, at: 0)
        }
        applyConfiguration(successText: "已自动授权内置扩展 ID（\(Self.builtInExtensionID)）")
    }

    private func copyExtensionDirectory(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.copyItem(at: source, to: destination)
    }

    private nonisolated static func fetchLatestExtensionZipURL() async throws -> URL {
        guard let apiURL = URL(string: "https://api.github.com/repos/\(UpdateChecker.defaultRepository)/releases/latest") else {
            throw UpdateCheckError.invalidResponse
        }
        var request = URLRequest(url: apiURL)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Keypulse", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw UpdateCheckError.invalidResponse
        }

        struct ReleaseAssetPayload: Decodable {
            struct Asset: Decodable {
                let name: String
                let browser_download_url: String
            }
            let assets: [Asset]
        }

        let payload = try JSONDecoder().decode(ReleaseAssetPayload.self, from: data)
        guard let asset = payload.assets.first(where: {
            let lower = $0.name.lowercased()
            return lower.contains("extension") && lower.hasSuffix(".zip")
        }), let url = URL(string: asset.browser_download_url) else {
            throw UpdateCheckError.noReleaseFound
        }
        return url
    }

    private nonisolated static func extractExtensionZip(_ zipURL: URL, to destination: URL) throws {
        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory.appendingPathComponent("KeypulseExt-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: stagingDir) }
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", zipURL.path, stagingDir.path]
        unzip.standardInput = FileHandle.nullDevice
        unzip.standardOutput = FileHandle.nullDevice
        unzip.standardError = FileHandle.nullDevice
        try unzip.run()
        unzip.waitUntilExit()

        guard unzip.terminationStatus == 0 else {
            throw NSError(
                domain: "KeypulseExtension",
                code: Int(unzip.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "解压浏览器插件包失败"]
            )
        }

        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.moveItem(at: stagingDir, to: destination)
    }

    /// 当新版 Keypulse.app 启动且已有扩展授权时，自动把内置的新版 KeypulseNativeHost 同步到 Application Support
    func syncBundledHostBinaryIfNeeded() {
        guard !extensionIDs.isEmpty else { return }
        guard let bundleExecutableDir = Bundle.main.executableURL?.deletingLastPathComponent() else { return }
        let bundled = bundleExecutableDir.appendingPathComponent("KeypulseNativeHost")
        guard FileManager.default.isExecutableFile(atPath: bundled.path) else { return }
        _ = try? ensureInstalledHostBinary(from: bundled)
    }

    /// 从各浏览器的 NativeMessagingHosts 目录读取当前已配置的扩展 ID 和启用状态
    func reload() {
        let fm = FileManager.default
        var foundIDs: [String] = []
        var seen: Set<String> = []
        var enabled: Set<SupportedBrowser> = []

        for browser in SupportedBrowser.allCases {
            let manifestURL = browser.manifestURL
            guard fm.fileExists(atPath: manifestURL.path),
                  let data = try? Data(contentsOf: manifestURL),
                  let manifest = try? JSONDecoder().decode(HostManifest.self, from: data) else {
                continue
            }
            enabled.insert(browser)
            for origin in manifest.allowed_origins {
                let id = Self.cleanExtensionID(origin)
                if !id.isEmpty, seen.insert(id).inserted {
                    foundIDs.append(id)
                }
            }
        }

        // 若尚未配置任何浏览器，默认预勾选 Chrome 和 Arc 方便直接添加
        if enabled.isEmpty {
            enabled = [.chrome, .arc]
        } else if enabled.contains(.chrome) {
            // Arc 底层会自动回退读取 Chrome 的 NativeMessagingHosts 清单
            enabled.insert(.arc)
        }

        self.extensionIDs = foundIDs
        self.enabledBrowsers = enabled
    }

    /// 添加新的浏览器扩展 ID 并同步写入已勾选浏览器的清单
    func addExtensionID(_ rawInput: String) {
        let cleaned = Self.cleanExtensionID(rawInput)
        guard !cleaned.isEmpty else {
            showFeedback("请输入有效的扩展 ID", isError: true)
            return
        }

        // Chromium 扩展 ID 为 32 位 a-p 小写字母（此处放宽为字母数字以兼容特殊开发场景，但做基本长度校验）
        guard cleaned.count >= 16, cleaned.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            showFeedback("扩展 ID 格式不正确（通常为 32 位小写字母）", isError: true)
            return
        }

        if extensionIDs.contains(cleaned) {
            showFeedback("该扩展 ID 已在列表中", isError: false)
            return
        }

        extensionIDs.append(cleaned)
        if enabledBrowsers.isEmpty {
            enabledBrowsers = [.chrome, .arc]
        }
        applyConfiguration(successText: "已添加并同步扩展 ID：\(cleaned)")
    }

    /// 删除指定扩展 ID 并同步更新各浏览器清单
    func removeExtensionID(_ id: String) {
        extensionIDs.removeAll { $0 == id }
        if extensionIDs.isEmpty {
            removeAllManifests()
            showFeedback("已移除全部扩展 ID 并清理浏览器授权", isError: false)
        } else {
            applyConfiguration(successText: "已移除扩展 ID 并更新浏览器配置")
        }
    }

    /// 切换某个浏览器的启用状态
    func setBrowser(_ browser: SupportedBrowser, enabled: Bool) {
        // Chrome 启用时 Arc 会自动复用其授权配置，无法单独关闭
        if browser == .arc && !enabled && enabledBrowsers.contains(.chrome) {
            return
        }

        if enabled {
            enabledBrowsers.insert(browser)
            if browser == .chrome {
                enabledBrowsers.insert(.arc)
            }
        } else {
            enabledBrowsers.remove(browser)
        }
        guard !extensionIDs.isEmpty else { return }
        applyConfiguration(successText: enabled ? "已为 \(browser.displayName) 启用扩展支持" : "已取消 \(browser.displayName) 的扩展授权")
    }

    /// 将当前扩展 ID 列表与浏览器勾选状态同步写入磁盘
    func applyConfiguration(successText: String = "已同步浏览器扩展配置") {
        guard !extensionIDs.isEmpty else {
            removeAllManifests()
            showFeedback("当前未配置扩展 ID，已清理浏览器清单", isError: false)
            return
        }

        guard let sourceURL = sourceHostBinaryURL else {
            showFeedback("未找到 KeypulseNativeHost 可执行文件，请先编译打包 Keypulse.app", isError: true)
            return
        }

        do {
            let hostPath = try ensureInstalledHostBinary(from: sourceURL)
            let manifest = HostManifest(
                name: Self.hostName,
                description: "Keypulse Native Messaging Host for Chromium browsers",
                path: hostPath.path,
                type: "stdio",
                allowed_origins: extensionIDs.map { "chrome-extension://\($0)/" }
            )

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(manifest)

            let fm = FileManager.default
            for browser in SupportedBrowser.allCases {
                let shouldWrite = browser == .chrome || browser == .arc || browser.isInstalledOnMachine
                if shouldWrite {
                    try fm.createDirectory(at: browser.nativeMessagingDirectory, withIntermediateDirectories: true)
                    try data.write(to: browser.manifestURL, options: .atomic)
                }
            }

            showFeedback(successText, isError: false)
        } catch {
            showFeedback("写入浏览器配置失败：\(error.localizedDescription)", isError: true)
        }
    }

    /// 判断某个浏览器目前在磁盘上是否已有清单文件（Arc 会自动复用 Chrome 的清单）
    func isBrowserConfiguredOnDisk(_ browser: SupportedBrowser) -> Bool {
        if FileManager.default.fileExists(atPath: browser.manifestURL.path) {
            return true
        }
        if browser == .arc {
            return FileManager.default.fileExists(atPath: SupportedBrowser.chrome.manifestURL.path)
        }
        return false
    }

    private func ensureInstalledHostBinary(from sourceURL: URL) throws -> URL {
        let fm = FileManager.default
        let destURL = installedHostBinaryURL
        let destDir = destURL.deletingLastPathComponent()
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)

        if sourceURL.standardizedFileURL != destURL.standardizedFileURL {
            if fm.fileExists(atPath: destURL.path) {
                try fm.removeItem(at: destURL)
            }
            try fm.copyItem(at: sourceURL, to: destURL)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destURL.path)
        }
        return destURL
    }

    private func removeAllManifests() {
        let fm = FileManager.default
        for browser in SupportedBrowser.allCases {
            if fm.fileExists(atPath: browser.manifestURL.path) {
                try? fm.removeItem(at: browser.manifestURL)
            }
        }
    }

    private static func cleanExtensionID(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("chrome-extension://") {
            text = String(text.dropFirst("chrome-extension://".count))
        }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        return text.lowercased()
    }

    private func showFeedback(_ message: String, isError: Bool) {
        feedbackMessage = message
        feedbackIsError = isError
    }
}
