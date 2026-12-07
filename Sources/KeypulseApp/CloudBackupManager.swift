import Foundation
import Security
import KeypulseCore

/// 管理 S3 兼容云端加密备份配置（Secret Key 存于 macOS Keychain）、自动上传与安全恢复
@MainActor
final class CloudBackupManager: ObservableObject {
    private static let keychainService = "com.authenticator.keypulse.s3"
    private static let keychainAccount = "s3-secret-access-key"

    private enum DefaultsKey {
        static let endpoint = "Keypulse.s3.endpoint"
        static let region = "Keypulse.s3.region"
        static let bucket = "Keypulse.s3.bucket"
        static let objectKey = "Keypulse.s3.objectKey"
        static let accessKeyID = "Keypulse.s3.accessKeyID"
        static let usePathStyle = "Keypulse.s3.usePathStyle"
        static let autoBackup = "Keypulse.s3.autoBackup"
        static let lastBackupDate = "Keypulse.s3.lastBackupDate"
        static let lastSyncedETag = "Keypulse.s3.lastSyncedETag"
    }

    @Published var config: S3BackupConfig
    @Published private(set) var isBusy: Bool = false
    @Published private(set) var isRefreshingRemoteStatus: Bool = false
    @Published private(set) var lastBackupDate: Date?
    @Published private(set) var lastSyncedETag: String?
    @Published private(set) var remoteMetadata: S3ObjectMetadata?
    @Published var feedbackMessage: String?
    @Published var feedbackIsError: Bool = false

    /// 当云端备份使用了不同的主密码时，暂存密文与元数据并提示用户输入云端主密码
    @Published var pendingRestoreEncryptedData: Data?
    private var pendingRestoreMetadata: S3ObjectMetadata?
    @Published var showRestorePasswordPrompt: Bool = false

    private var autoBackupTask: Task<Void, Never>?

    init() {
        let ud = UserDefaults.standard
        let usePathStyle = ud.object(forKey: DefaultsKey.usePathStyle) as? Bool ?? true
        self.config = S3BackupConfig(
            endpoint: ud.string(forKey: DefaultsKey.endpoint) ?? "",
            region: ud.string(forKey: DefaultsKey.region) ?? "auto",
            bucket: ud.string(forKey: DefaultsKey.bucket) ?? "",
            objectKey: ud.string(forKey: DefaultsKey.objectKey) ?? "keypulse/vault.enc",
            accessKeyID: ud.string(forKey: DefaultsKey.accessKeyID) ?? "",
            secretAccessKey: Self.loadSecretFromKeychain() ?? "",
            usePathStyle: usePathStyle,
            autoBackup: ud.bool(forKey: DefaultsKey.autoBackup)
        )
        if let ts = ud.object(forKey: DefaultsKey.lastBackupDate) as? Double {
            self.lastBackupDate = Date(timeIntervalSince1970: ts)
        }
        self.lastSyncedETag = ud.string(forKey: DefaultsKey.lastSyncedETag)
    }

    var isConfigured: Bool {
        config.isConfigured
    }

    /// 优先展示实时查到的云端最新修改时间；未查询到时回退展示本机上次备份时间
    var formattedLatestBackupTime: String? {
        let displayDate = remoteMetadata?.lastModifiedDate ?? lastBackupDate
        guard let displayDate else { return nil }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: displayDate)
    }

    /// 检测云端是否存在其他设备上传的新备份（ETag 与本机上次同步记录不同）
    var hasNewerRemoteBackup: Bool {
        guard let meta = remoteMetadata, meta.exists else { return false }
        if let remoteETag = meta.eTag, !remoteETag.isEmpty {
            if let syncedETag = lastSyncedETag, !syncedETag.isEmpty {
                return remoteETag != syncedETag
            }
            // 本机尚未同步过 ETag，但云端已有备份（例如换了新 Mac 首次配置 S3）
            return true
        }
        if let remoteDate = meta.lastModifiedDate {
            guard let localDate = lastBackupDate else { return true }
            return remoteDate.timeIntervalSince(localDate) > 5
        }
        return false
    }

    /// 打开设置弹窗时静默向 S3 发送 HEAD 请求，实时获取云端最新备份时间与 ETag
    func refreshRemoteStatus() {
        guard config.isConfigured, !isRefreshingRemoteStatus else { return }
        isRefreshingRemoteStatus = true
        let currentConfig = config

        Task {
            if let meta = try? await S3BackupService.testConnection(config: currentConfig) {
                remoteMetadata = meta
            }
            isRefreshingRemoteStatus = false
        }
    }

    /// 保存 S3 配置（Secret Key 安全存入 macOS Keychain）
    func saveConfig(_ newConfig: S3BackupConfig) {
        let normalized = S3BackupConfig(
            endpoint: newConfig.endpoint,
            region: newConfig.region,
            bucket: newConfig.bucket,
            objectKey: newConfig.objectKey,
            accessKeyID: newConfig.accessKeyID,
            secretAccessKey: newConfig.secretAccessKey,
            usePathStyle: newConfig.usePathStyle,
            autoBackup: newConfig.autoBackup
        )
        self.config = normalized

        let ud = UserDefaults.standard
        ud.set(normalized.endpoint, forKey: DefaultsKey.endpoint)
        ud.set(normalized.region, forKey: DefaultsKey.region)
        ud.set(normalized.bucket, forKey: DefaultsKey.bucket)
        ud.set(normalized.normalizedObjectKey, forKey: DefaultsKey.objectKey)
        ud.set(normalized.accessKeyID, forKey: DefaultsKey.accessKeyID)
        ud.set(normalized.usePathStyle, forKey: DefaultsKey.usePathStyle)
        ud.set(normalized.autoBackup, forKey: DefaultsKey.autoBackup)

        if normalized.secretAccessKey.isEmpty {
            Self.deleteSecretFromKeychain()
        } else {
            Self.saveSecretToKeychain(normalized.secretAccessKey)
        }
    }

    /// 测试连接并保存配置
    func saveAndTestConnection(_ draft: S3BackupConfig) {
        saveConfig(draft)
        guard config.isConfigured else {
            showFeedback("请先完整填写 Endpoint、Bucket、Access Key 与 Secret Key", isError: true)
            return
        }

        isBusy = true
        feedbackMessage = nil
        let currentConfig = config

        Task {
            do {
                let meta = try await S3BackupService.testConnection(config: currentConfig)
                remoteMetadata = meta
                if meta.exists {
                    let sizeText = meta.contentLength.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""
                    showFeedback("连接成功！云端已存在加密备份\(sizeText.isEmpty ? "" : "（\(sizeText)）")", isError: false)
                } else {
                    showFeedback("连接成功！存储桶可正常访问（云端尚无备份文件）", isError: false)
                }
            } catch {
                showFeedback(error.localizedDescription, isError: true)
            }
            isBusy = false
        }
    }

    /// 立即上传本地加密库 vault.enc 到 S3
    func backupNow(store: AccountStore) {
        guard config.isConfigured else {
            showFeedback("请先配置 S3 连接信息", isError: true)
            return
        }
        guard !isBusy else { return }

        let encryptedData: Data
        do {
            encryptedData = try store.readEncryptedVaultData()
        } catch {
            showFeedback("读取本地加密库失败：\(error.localizedDescription)", isError: true)
            return
        }

        isBusy = true
        feedbackMessage = nil
        let currentConfig = config

        Task {
            do {
                let result = try await S3BackupService.uploadVaultWithSnapshot(
                    encryptedData: encryptedData,
                    config: currentConfig
                )
                recordSyncSuccess(eTag: result.eTag, remoteDate: Date(), size: Int64(encryptedData.count))
                showFeedback("已上传最新备份与历史快照（\(result.snapshotKey)）", isError: false)
            } catch {
                showFeedback("备份失败：\(error.localizedDescription)", isError: true)
            }
            isBusy = false
        }
    }

    /// 本地 vault.enc 保存后触发后台静默自动备份（防抖 1.5s，每次上传最新覆盖版 + 时间戳历史快照）
    func scheduleAutoBackupIfNeeded(encryptedData: Data) {
        guard config.autoBackup, config.isConfigured else { return }
        let currentConfig = config

        autoBackupTask?.cancel()
        autoBackupTask = Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            do {
                let result = try await S3BackupService.uploadVaultWithSnapshot(
                    encryptedData: encryptedData,
                    config: currentConfig
                )
                recordSyncSuccess(eTag: result.eTag, remoteDate: Date(), size: Int64(encryptedData.count))
            } catch {
                // 静默自动备份失败时不弹窗打扰，仅记录到设置页状态栏
                feedbackMessage = "自动备份失败：\(error.localizedDescription)"
                feedbackIsError = true
            }
        }
    }

    /// 从 S3 下载加密备份并优先用当前会话主密码尝试安全恢复
    func restoreFromCloud(store: AccountStore, biometricManager: BiometricAuthManager) {
        guard config.isConfigured else {
            showFeedback("请先配置 S3 连接信息", isError: true)
            return
        }
        guard !isBusy else { return }

        isBusy = true
        feedbackMessage = nil
        let currentConfig = config

        Task {
            do {
                let downloadResult = try await S3BackupService.downloadVaultWithMetadata(config: currentConfig)
                do {
                    let count = try store.restoreEncryptedVault(from: downloadResult.data, password: nil)
                    recordSyncSuccess(
                        eTag: downloadResult.metadata.eTag,
                        remoteDate: downloadResult.metadata.lastModifiedDate ?? Date(),
                        size: downloadResult.metadata.contentLength
                    )
                    showFeedback("已从云端安全恢复 \(count) 条加密记录", isError: false)
                } catch VaultCryptoError.invalidPasswordOrCorrupted {
                    // 云端备份使用了不同的主密码：引导用户输入云端备份对应的主密码
                    pendingRestoreEncryptedData = downloadResult.data
                    pendingRestoreMetadata = downloadResult.metadata
                    showRestorePasswordPrompt = true
                    showFeedback("云端备份使用了不同的主密码，请输入该备份对应的主密码以完成恢复", isError: true)
                }
            } catch {
                showFeedback("拉取云端备份失败：\(error.localizedDescription)", isError: true)
            }
            isBusy = false
        }
    }

    /// 使用用户输入的云端备份主密码完成恢复
    func confirmRestoreWithPassword(
        _ password: String,
        store: AccountStore,
        biometricManager: BiometricAuthManager
    ) {
        guard let encryptedData = pendingRestoreEncryptedData else {
            showRestorePasswordPrompt = false
            return
        }
        do {
            let count = try store.restoreEncryptedVault(from: encryptedData, password: password)
            biometricManager.syncPasswordIfEnabled(password)
            recordSyncSuccess(
                eTag: pendingRestoreMetadata?.eTag,
                remoteDate: pendingRestoreMetadata?.lastModifiedDate ?? Date(),
                size: pendingRestoreMetadata?.contentLength
            )
            pendingRestoreEncryptedData = nil
            pendingRestoreMetadata = nil
            showRestorePasswordPrompt = false
            showFeedback("已验证主密码并从云端恢复 \(count) 条记录", isError: false)
        } catch {
            showFeedback("恢复失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func recordSyncSuccess(eTag: String?, remoteDate: Date, size: Int64?) {
        lastBackupDate = remoteDate
        UserDefaults.standard.set(remoteDate.timeIntervalSince1970, forKey: DefaultsKey.lastBackupDate)
        if let eTag, !eTag.isEmpty {
            lastSyncedETag = eTag
            UserDefaults.standard.set(eTag, forKey: DefaultsKey.lastSyncedETag)
        }
        remoteMetadata = S3ObjectMetadata(
            exists: true,
            contentLength: size,
            lastModified: nil,
            lastModifiedDate: remoteDate,
            eTag: eTag ?? remoteMetadata?.eTag
        )
    }

    private func showFeedback(_ message: String, isError: Bool) {
        feedbackMessage = message
        feedbackIsError = isError
    }

    // MARK: - Keychain

    private static func saveSecretToKeychain(_ secret: String) {
        let data = Data(secret.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        SecItemDelete(query as CFDictionary)

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(addQuery as CFDictionary, nil)
    }

    private static func loadSecretFromKeychain() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private static func deleteSecretFromKeychain() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        SecItemDelete(query as CFDictionary)
    }
}
