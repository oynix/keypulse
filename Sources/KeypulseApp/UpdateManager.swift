import Foundation
import AppKit
import KeypulseCore

/// 应用更新管理器：负责启动静默检查、手动检查、可取消的带进度下载及自动替换安装
@MainActor
final class UpdateManager: ObservableObject {
    @Published private(set) var isChecking: Bool = false
    @Published private(set) var isDownloading: Bool = false
    @Published private(set) var downloadProgress: Double?
    @Published private(set) var downloadStatusText: String = ""
    @Published private(set) var availableRelease: AppReleaseInfo?
    @Published var showUpdateSheet: Bool = false
    @Published var downloadErrorMessage: String?
    @Published var checkFeedbackMessage: String?
    @Published var checkFeedbackIsError: Bool = false

    /// 用于向主窗口传递轻提示（如“已是最新版本”或错误信息）
    var onToast: ((String, Bool) -> Void)?

    private var hasCheckedOnLaunch: Bool = false
    private var activeDownloadSession: URLSession?
    private var activeDownloadTask: URLSessionDownloadTask?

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
            await performCheck(silent: true, fromSettings: false)
        }
    }

    /// 手动触发检查更新（系统菜单或设置弹窗）
    func checkForUpdatesManually(fromSettings: Bool = false) {
        guard !isChecking, !isDownloading else { return }
        checkFeedbackMessage = nil
        checkFeedbackIsError = false
        Task {
            await performCheck(silent: false, fromSettings: fromSettings)
        }
    }

    private func performCheck(silent: Bool, fromSettings: Bool) async {
        isChecking = true
        defer { isChecking = false }

        do {
            let latest = try await UpdateChecker.fetchLatestRelease()
            if UpdateChecker.isNewerVersion(latest.version, than: currentVersion) {
                availableRelease = latest
                checkFeedbackMessage = nil
                checkFeedbackIsError = false
                if !silent {
                    downloadErrorMessage = nil
                    showUpdateSheet = true
                }
            } else {
                availableRelease = nil
                if !silent {
                    let message = "当前已是最新版本（\(currentVersion)）"
                    checkFeedbackMessage = message
                    checkFeedbackIsError = false
                    if !fromSettings {
                        onToast?(message, false)
                    }
                }
            }
        } catch {
            if !silent {
                let message = "检查更新失败：\(error.localizedDescription)"
                checkFeedbackMessage = message
                checkFeedbackIsError = true
                if !fromSettings {
                    onToast?(message, true)
                }
            }
        }
    }

    /// 打开 GitHub Release 页面
    func openReleasePage(for release: AppReleaseInfo) {
        NSWorkspace.shared.open(release.htmlURL)
    }

    /// 取消当前正在进行的下载任务
    func cancelDownload() {
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        activeDownloadSession?.invalidateAndCancel()
        activeDownloadSession = nil
        isDownloading = false
        downloadProgress = nil
        downloadStatusText = ""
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
        downloadProgress = nil
        downloadStatusText = "正在连接下载服务器..."
        downloadErrorMessage = nil

        let fileName = release.assetName ?? "Keypulse-\(release.tagName).zip"

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 300

        let delegate = DownloadSessionDelegate(
            onProgress: { [weak self] bytesWritten, totalBytes in
                Task { @MainActor [weak self] in
                    guard let self, self.isDownloading else { return }
                    if totalBytes > 0 {
                        let ratio = min(max(Double(bytesWritten) / Double(totalBytes), 0), 1)
                        self.downloadProgress = ratio
                        let percent = Int((ratio * 100).rounded())
                        self.downloadStatusText = "正在下载 \(percent)%（\(Self.formatByteCount(bytesWritten)) / \(Self.formatByteCount(totalBytes))）"
                    } else {
                        self.downloadProgress = nil
                        self.downloadStatusText = "正在下载（已接收 \(Self.formatByteCount(bytesWritten))）..."
                    }
                }
            },
            onCompletion: { [weak self] result in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.activeDownloadTask = nil
                    self.activeDownloadSession?.finishTasksAndInvalidate()
                    self.activeDownloadSession = nil

                    switch result {
                    case .success(let stagedZipURL):
                        await self.handleDownloadedPackage(stagedZipURL: stagedZipURL, fileName: fileName)
                    case .failure(let error):
                        let nsError = error as NSError
                        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                            // 用户主动取消，不显示报错
                            self.isDownloading = false
                            self.downloadProgress = nil
                            self.downloadStatusText = ""
                            return
                        }
                        self.isDownloading = false
                        self.downloadProgress = nil
                        self.downloadStatusText = ""
                        self.downloadErrorMessage = "下载失败：\(error.localizedDescription)（可点击左下角前往浏览器下载）"
                    }
                }
            }
        )

        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        var request = URLRequest(url: downloadURL)
        request.setValue("Keypulse", forHTTPHeaderField: "User-Agent")

        let task = session.downloadTask(with: request)
        activeDownloadSession = session
        activeDownloadTask = task
        task.resume()
    }

    private func handleDownloadedPackage(stagedZipURL: URL, fileName: String) async {
        downloadProgress = 1.0
        downloadStatusText = "正在解压并准备安装..."

        let appBundleURL = Bundle.main.bundleURL
        let canReplaceInPlace = appBundleURL.pathExtension == "app" &&
            FileManager.default.isWritableFile(atPath: appBundleURL.deletingLastPathComponent().path)

        if canReplaceInPlace {
            do {
                let prepared = try await Task.detached(priority: .userInitiated) {
                    try Self.extractAndPrepareApp(zipURL: stagedZipURL)
                }.value

                try launchUpdaterAndTerminate(
                    extractedApp: prepared.extractedApp,
                    targetAppURL: appBundleURL,
                    workDir: prepared.workDir
                )
            } catch {
                isDownloading = false
                downloadProgress = nil
                downloadStatusText = ""
                downloadErrorMessage = "安装失败：\(error.localizedDescription)"
            }
        } else {
            do {
                let savedURL = try await Task.detached(priority: .userInitiated) {
                    try Self.saveToDownloads(zipURL: stagedZipURL, fileName: fileName)
                }.value
                isDownloading = false
                downloadProgress = nil
                downloadStatusText = ""
                showUpdateSheet = false
                NSWorkspace.shared.activateFileViewerSelecting([savedURL])
                onToast?("已下载 \(fileName) 到「下载」文件夹", false)
            } catch {
                isDownloading = false
                downloadProgress = nil
                downloadStatusText = ""
                downloadErrorMessage = "保存更新包失败：\(error.localizedDescription)"
            }
        }
    }

    /// 在后台线程解压 zip 并清除 quarantine 属性
    private nonisolated static func extractAndPrepareApp(zipURL: URL) throws -> (extractedApp: URL, workDir: URL) {
        let fm = FileManager.default
        let workDir = zipURL.deletingLastPathComponent()
        let extractDir = workDir.appendingPathComponent("extracted", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)

        let unzipProcess = Process()
        unzipProcess.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzipProcess.arguments = ["-x", "-k", zipURL.path, extractDir.path]
        unzipProcess.standardInput = FileHandle.nullDevice
        unzipProcess.standardOutput = FileHandle.nullDevice
        unzipProcess.standardError = FileHandle.nullDevice
        try unzipProcess.run()
        unzipProcess.waitUntilExit()

        guard unzipProcess.terminationStatus == 0 else {
            throw NSError(
                domain: "KeypulseUpdate",
                code: Int(unzipProcess.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "解压更新包失败"]
            )
        }

        let contents = (try? fm.contentsOfDirectory(at: extractDir, includingPropertiesForKeys: nil)) ?? []
        guard let extractedApp = contents.first(where: { $0.pathExtension == "app" }) else {
            throw NSError(
                domain: "KeypulseUpdate",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "更新包中未找到 Keypulse.app"]
            )
        }

        let xattrProcess = Process()
        xattrProcess.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        xattrProcess.arguments = ["-dr", "com.apple.quarantine", extractedApp.path]
        xattrProcess.standardInput = FileHandle.nullDevice
        xattrProcess.standardOutput = FileHandle.nullDevice
        xattrProcess.standardError = FileHandle.nullDevice
        try? xattrProcess.run()
        xattrProcess.waitUntilExit()

        return (extractedApp, workDir)
    }

    private func launchUpdaterAndTerminate(extractedApp: URL, targetAppURL: URL, workDir: URL) throws {
        let pid = ProcessInfo.processInfo.processIdentifier
        let script = """
        PID="$1"
        NEW_APP="$2"
        TARGET_APP="$3"
        WORK_DIR="$4"
        COUNT=0
        while kill -0 "$PID" 2>/dev/null && [ "$COUNT" -lt 50 ]; do
            sleep 0.2
            COUNT=$((COUNT + 1))
        done
        rm -rf "$TARGET_APP"
        mv "$NEW_APP" "$TARGET_APP"
        open "$TARGET_APP"
        rm -rf "$WORK_DIR"
        """

        let updater = Process()
        updater.executableURL = URL(fileURLWithPath: "/bin/sh")
        updater.arguments = ["-c", script, "keypulse-updater", "\(pid)", extractedApp.path, targetAppURL.path, workDir.path]
        updater.standardInput = FileHandle.nullDevice
        updater.standardOutput = FileHandle.nullDevice
        updater.standardError = FileHandle.nullDevice
        try updater.run()

        showUpdateSheet = false
        DispatchQueue.main.async {
            NSApplication.shared.terminate(nil)
        }
    }

    private nonisolated static func saveToDownloads(zipURL: URL, fileName: String) throws -> URL {
        let fm = FileManager.default
        let downloadsDir = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let destURL = downloadsDir.appendingPathComponent(fileName)
        if fm.fileExists(atPath: destURL.path) {
            try fm.removeItem(at: destURL)
        }
        try fm.moveItem(at: zipURL, to: destURL)
        let workDir = zipURL.deletingLastPathComponent()
        try? fm.removeItem(at: workDir)
        return destURL
    }

    private static func formatByteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// 负责在下载完成回调内立即把临时文件移入工作目录，并回传进度
private final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate {
    private let onProgress: (Int64, Int64) -> Void
    private let onCompletion: (Result<URL, Error>) -> Void
    private var stagedFileURL: URL?

    init(
        onProgress: @escaping (Int64, Int64) -> Void,
        onCompletion: @escaping (Result<URL, Error>) -> Void
    ) {
        self.onProgress = onProgress
        self.onCompletion = onCompletion
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            stagedFileURL = nil
            return
        }

        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("KeypulseUpdate-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
            let dest = workDir.appendingPathComponent("update.zip")
            try fm.moveItem(at: location, to: dest)
            stagedFileURL = dest
        } catch {
            stagedFileURL = nil
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            onCompletion(.failure(error))
            return
        }
        if let http = task.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            onCompletion(.failure(UpdateCheckError.httpError(statusCode: http.statusCode)))
            return
        }
        if let stagedFileURL {
            onCompletion(.success(stagedFileURL))
        } else {
            onCompletion(.failure(UpdateCheckError.invalidResponse))
        }
    }
}
