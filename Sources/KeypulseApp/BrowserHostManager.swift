import Foundation
import AppKit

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

    @Published private(set) var extensionIDs: [String] = []
    @Published var enabledBrowsers: Set<SupportedBrowser> = []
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
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("Keypulse", isDirectory: true)
            .appendingPathComponent("KeypulseNativeHost")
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
                if enabledBrowsers.contains(browser) {
                    try fm.createDirectory(at: browser.nativeMessagingDirectory, withIntermediateDirectories: true)
                    try data.write(to: browser.manifestURL, options: .atomic)
                } else if fm.fileExists(atPath: browser.manifestURL.path) {
                    try? fm.removeItem(at: browser.manifestURL)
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
