import Foundation
import AppKit
import KeypulseCore

/// 应用更新管理器：负责启动静默检查、手动检查、下载及自动替换安装
@MainActor
final class UpdateManager: ObservableObject {
    @Published private(set) var isChecking: Bool = false
    @Published private(set) var isDownloading: Bool = false
    @Published private(set) var availableRelease: AppReleaseInfo?
    @Published var showUpdateSheet: Bool = false
    @Published var downloadErrorMessage: String?

    /// 用于向主窗口传递轻提示（如“已是最新版本”或错误信息）
    var onToast: ((String, Bool) -> Void)?

    private var hasCheckedOnLaunch: Bool = false

    var currentVersion: String {
        if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
           !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return UpdateChecker.normalizeVersion(version)
        }
        return "0.0.0"
    }

    var hasAvailableUpdate: Bool {
        availableRelease != nil
    }

    /// 打开主窗口时静默检查一次：有新版本仅记录状态点亮蓝点，不打扰用户
    func checkOnLaunchIfNeeded() {
        guard !hasCheckedOnLaunch else { return }
        hasCheckedOnLaunch = true

        Task {
            await performCheck(silent: true)
        }
    }

    /// 点击工具栏图标：若已检测到新版本直接弹出确认窗口，否则发起在线检查
    func handleToolbarAction() {
        if availableRelease != nil {
            downloadErrorMessage = nil
            showUpdateSheet = true
            return
        }
        checkForUpdatesManually()
    }

    /// 手动触发检查更新（系统菜单或工具栏无蓝点时）
    func checkForUpdatesManually() {
        guard !isChecking, !isDownloading else { return }
        Task {
            await performCheck(silent: false)
        }
    }

    private func performCheck(silent: Bool) async {
        isChecking = true
        defer { isChecking = false }

        do {
            let latest = try await UpdateChecker.fetchLatestRelease()
            if UpdateChecker.isNewerVersion(latest.version, than: currentVersion) {
                availableRelease = latest
                if !silent {
                    downloadErrorMessage = nil
                    showUpdateSheet = true
                }
            } else {
                availableRelease = nil
                if !silent {
                    onToast?("当前已是最新版本（\(currentVersion)）", false)
                }
            }
        } catch {
            if !silent {
                onToast?("检查更新失败：\(error.localizedDescription)", true)
            }
        }
    }

    /// 打开 GitHub Release 页面
    func openReleasePage(for release: AppReleaseInfo) {
        NSWorkspace.shared.open(release.htmlURL)
    }

    /// 下载并安装更新
    func downloadAndInstall(_ release: AppReleaseInfo) {
        guard !isDownloading else { return }

        guard let downloadURL = release.downloadURL else {
            openReleasePage(for: release)
            showUpdateSheet = false
            return
        }

        isDownloading = true
        downloadErrorMessage = nil

        Task {
            do {
                let (tempFileURL, response) = try await URLSession.shared.download(from: downloadURL)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    throw UpdateCheckError.httpError(statusCode: http.statusCode)
                }

                let fileName = release.assetName ?? "Keypulse-\(release.tagName).zip"
                let appBundleURL = Bundle.main.bundleURL
                let canReplaceInPlace = appBundleURL.pathExtension == "app" &&
                    FileManager.default.isWritableFile(atPath: appBundleURL.deletingLastPathComponent().path)

                if canReplaceInPlace {
                    try installAndRelaunch(zipURL: tempFileURL, fileName: fileName, targetAppURL: appBundleURL)
                } else {
                    let savedURL = try saveToDownloads(zipURL: tempFileURL, fileName: fileName)
                    isDownloading = false
                    showUpdateSheet = false
                    NSWorkspace.shared.activateFileViewerSelecting([savedURL])
                    onToast?("已下载 \(fileName) 到「下载」文件夹", false)
                }
            } catch {
                isDownloading = false
                downloadErrorMessage = "下载或安装失败：\(error.localizedDescription)"
            }
        }
    }

    /// 解压 zip 并启动后台替换重启脚本
    private func installAndRelaunch(zipURL: URL, fileName: String, targetAppURL: URL) throws {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("KeypulseUpdate-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)

        let stagedZip = workDir.appendingPathComponent(fileName)
        if fm.fileExists(atPath: stagedZip.path) {
            try fm.removeItem(at: stagedZip)
        }
        try fm.moveItem(at: zipURL, to: stagedZip)

        let extractDir = workDir.appendingPathComponent("extracted", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)

        // 使用与打包对称的 ditto 解压
        let unzipProcess = Process()
        unzipProcess.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzipProcess.arguments = ["-x", "-k", stagedZip.path, extractDir.path]
        try unzipProcess.run()
        unzipProcess.waitUntilExit()

        guard unzipProcess.terminationStatus == 0 else {
            throw NSError(
                domain: "KeypulseUpdate",
                code: Int(unzipProcess.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "解压更新包失败"]
            )
        }

        guard let extractedApp = findAppBundle(in: extractDir) else {
            throw NSError(
                domain: "KeypulseUpdate",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "更新包中未找到 Keypulse.app"]
            )
        }

        // 移除刚下载更新包的 quarantine 属性，避免替换重启后被系统拦截
        let xattrProcess = Process()
        xattrProcess.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        xattrProcess.arguments = ["-dr", "com.apple.quarantine", extractedApp.path]
        try? xattrProcess.run()
        xattrProcess.waitUntilExit()

        let pid = ProcessInfo.processInfo.processIdentifier
        let script = """
        PID="$1"
        NEW_APP="$2"
        TARGET_APP="$3"
        WORK_DIR="$4"
        while kill -0 "$PID" 2>/dev/null; do
            sleep 0.2
        done
        rm -rf "$TARGET_APP"
        mv "$NEW_APP" "$TARGET_APP"
        open "$TARGET_APP"
        rm -rf "$WORK_DIR"
        """

        let updater = Process()
        updater.executableURL = URL(fileURLWithPath: "/bin/sh")
        updater.arguments = ["-c", script, "keypulse-updater", "\(pid)", extractedApp.path, targetAppURL.path, workDir.path]
        try updater.run()

        NSApplication.shared.terminate(nil)
    }

    private func findAppBundle(in directory: URL) -> URL? {
        let fm = FileManager.default
        if let contents = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            if let app = contents.first(where: { $0.pathExtension == "app" }) {
                return app
            }
        }
        return nil
    }

    private func saveToDownloads(zipURL: URL, fileName: String) throws -> URL {
        let fm = FileManager.default
        let downloadsDir = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let destURL = downloadsDir.appendingPathComponent(fileName)
        if fm.fileExists(atPath: destURL.path) {
            try fm.removeItem(at: destURL)
        }
        try fm.moveItem(at: zipURL, to: destURL)
        return destURL
    }
}
