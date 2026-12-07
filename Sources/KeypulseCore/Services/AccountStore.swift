import Foundation
import Combine

/// 本地保险库锁定状态
public enum VaultState: Equatable, Sendable {
    /// 尚未设置主密码，不可提供服务
    case needsSetup
    /// 已锁定，需输入主密码或 Touch ID 解锁
    case locked
    /// 已解锁，正常提供服务
    case unlocked
}

public enum AccountStoreError: LocalizedError, Equatable {
    case vaultLocked
    case emptyCredentials
    case invalidOldPassword
    case passwordTooShort

    public var errorDescription: String? {
        switch self {
        case .vaultLocked:
            return "保险库处于锁定状态，请先解锁"
        case .emptyCredentials:
            return "请至少填写登录密码或 2FA 密钥"
        case .invalidOldPassword:
            return "当前主密码不正确"
        case .passwordTooShort:
            return "主密码长度不能少于 4 位"
        }
    }
}

/// 负责账号（用户名 / 密码 / TOTP 2FA）的加密持久化、锁定状态管理以及 JSON 导入/导出
@MainActor
public final class AccountStore: ObservableObject {
    @Published public private(set) var accounts: [TOTPAccount] = []
    @Published public private(set) var vaultState: VaultState = .needsSetup
    @Published public var lastErrorMessage: String?

    /// 每次加密库成功写入磁盘后回调最新密文数据（用于自动云端备份）
    public var onEncryptedVaultSaved: ((Data) -> Void)?

    private let storageURL: URL
    private let legacyPlaintextURL: URL?
    private let encryptedMode: Bool
    private var activeMasterPassword: String?
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public struct ImportResult: Equatable {
        public let importedCount: Int
        public let skippedCount: Int
    }

    /// - Parameters:
    ///   - storageURL: 指定存储路径；传入自定义路径时若 `encrypted == false` 则按明文 JSON 模式运行（便于单元测试）
    ///   - encrypted: 是否启用 AES-256-GCM 加密保险库模式（App 运行时始终为 `true`）
    ///   - legacyPlaintextURL: 可选的旧版明文迁移路径；仅在使用默认存储路径时自动迁移，避免单元测试触碰真实用户数据
    public init(storageURL: URL? = nil, encrypted: Bool = false, legacyPlaintextURL: URL? = nil) {
        let useEncrypted = encrypted || storageURL == nil
        self.encryptedMode = useEncrypted
        self.storageURL = storageURL ?? (useEncrypted ? Self.defaultVaultURL() : Self.defaultStorageURL())
        if let explicitLegacy = legacyPlaintextURL {
            self.legacyPlaintextURL = explicitLegacy
        } else {
            self.legacyPlaintextURL = (useEncrypted && storageURL == nil) ? Self.defaultStorageURL() : nil
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder

        if useEncrypted {
            if FileManager.default.fileExists(atPath: self.storageURL.path) {
                self.vaultState = .locked
            } else {
                self.vaultState = .needsSetup
            }
            self.accounts = []
        } else {
            self.vaultState = .unlocked
            loadPlaintextFromDisk()
        }
    }

    /// 默认加密库路径：~/Library/Application Support/Keypulse/vault.enc
    public nonisolated static func defaultVaultURL() -> URL {
        defaultDataDirectory().appendingPathComponent("vault.enc")
    }

    /// 默认数据目录：~/Library/Application Support/Keypulse/
    public nonisolated static func defaultDataDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Keypulse", isDirectory: true)
    }

    /// 旧版明文路径：~/Library/Application Support/Keypulse/accounts.json
    public nonisolated static func defaultStorageURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let newURL = appSupport
            .appendingPathComponent("Keypulse", isDirectory: true)
            .appendingPathComponent("accounts.json")
        let legacyURL = appSupport
            .appendingPathComponent("MacAuthenticator", isDirectory: true)
            .appendingPathComponent("accounts.json")

        let fm = FileManager.default
        if !fm.fileExists(atPath: newURL.path), fm.fileExists(atPath: legacyURL.path) {
            let newDir = newURL.deletingLastPathComponent()
            try? fm.createDirectory(at: newDir, withIntermediateDirectories: true)
            try? fm.copyItem(at: legacyURL, to: newURL)
        }
        return newURL
    }

    /// 是否存在待迁移的旧版明文 accounts.json
    public var hasLegacyPlaintextAccounts: Bool {
        guard encryptedMode, let legacyURL = legacyPlaintextURL else { return false }
        return FileManager.default.fileExists(atPath: legacyURL.path)
    }

    // MARK: - 主密码与锁定 / 解锁

    /// 首次设置主密码，创建加密库并自动加密迁移旧版明文 accounts.json
    public func setupMasterPassword(_ password: String) throws {
        guard password.count >= 4 else {
            throw AccountStoreError.passwordTooShort
        }

        var migratedAccounts: [TOTPAccount] = []
        if let legacyURL = legacyPlaintextURL, FileManager.default.fileExists(atPath: legacyURL.path) {
            if let data = try? Data(contentsOf: legacyURL) {
                if let payload = try? decoder.decode(TOTPExportPayload.self, from: data) {
                    migratedAccounts = payload.accounts
                } else if let list = try? decoder.decode([TOTPAccount].self, from: data) {
                    migratedAccounts = list
                }
            }
        }

        self.accounts = migratedAccounts
        self.activeMasterPassword = password
        self.vaultState = .unlocked
        try saveToDisk()

        // 加密库落盘成功后，安全移除旧版明文 JSON 文件
        if let legacyURL = legacyPlaintextURL, FileManager.default.fileExists(atPath: legacyURL.path) {
            try? FileManager.default.removeItem(at: legacyURL)
        }
    }

    /// 使用主密码解锁加密库
    public func unlock(with password: String) throws {
        guard encryptedMode else {
            vaultState = .unlocked
            return
        }
        guard FileManager.default.fileExists(atPath: storageURL.path) else {
            vaultState = .needsSetup
            return
        }

        let encryptedData = try Data(contentsOf: storageURL)
        let plaintext = try VaultCrypto.decrypt(encryptedData: encryptedData, password: password)

        let loadedAccounts: [TOTPAccount]
        if let payload = try? decoder.decode(TOTPExportPayload.self, from: plaintext) {
            loadedAccounts = payload.accounts
        } else {
            loadedAccounts = try decoder.decode([TOTPAccount].self, from: plaintext)
        }

        self.accounts = loadedAccounts
        self.activeMasterPassword = password
        self.vaultState = .unlocked
        self.lastErrorMessage = nil
    }

    /// 立即锁定保险库并清空内存中的明文数据
    public func lock() {
        guard encryptedMode else { return }
        self.accounts = []
        self.activeMasterPassword = nil
        if FileManager.default.fileExists(atPath: storageURL.path) {
            self.vaultState = .locked
        } else {
            self.vaultState = .needsSetup
        }
    }

    /// 通过验证旧主密码修改主密码
    public func changeMasterPassword(oldPassword: String, newPassword: String) throws {
        guard vaultState == .unlocked else {
            throw AccountStoreError.vaultLocked
        }
        guard newPassword.count >= 4 else {
            throw AccountStoreError.passwordTooShort
        }
        guard let currentPassword = activeMasterPassword, currentPassword == oldPassword else {
            throw AccountStoreError.invalidOldPassword
        }
        self.activeMasterPassword = newPassword
        try saveToDisk()
    }

    /// 通过 Touch ID 验证通过后直接修改主密码
    public func changeMasterPasswordAfterBiometricAuth(newPassword: String) throws {
        guard vaultState == .unlocked else {
            throw AccountStoreError.vaultLocked
        }
        guard newPassword.count >= 4 else {
            throw AccountStoreError.passwordTooShort
        }
        self.activeMasterPassword = newPassword
        try saveToDisk()
    }

    // MARK: - CRUD 操作

    /// 添加新条目（支持登录账号/2FA 与安全笔记）
    public func add(_ account: TOTPAccount) throws {
        guard vaultState == .unlocked else {
            throw AccountStoreError.vaultLocked
        }
        var newAccount = account
        if account.isSecureNote {
            guard !account.issuer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  account.hasNotes else {
                throw AccountStoreError.emptyCredentials
            }
            newAccount.secret = ""
            newAccount.password = ""
            newAccount.domains = []
        } else {
            let normalizedSecret = Base32.normalize(account.secret)
            if !normalizedSecret.isEmpty {
                _ = try Base32.decode(normalizedSecret)
            }
            guard !normalizedSecret.isEmpty || !account.password.isEmpty else {
                throw AccountStoreError.emptyCredentials
            }
            newAccount.secret = normalizedSecret
        }

        newAccount.createdAt = Date()
        newAccount.updatedAt = Date()
        accounts.append(newAccount)
        try saveToDisk()
    }

    /// 修改已有条目
    public func update(_ account: TOTPAccount) throws {
        guard vaultState == .unlocked else {
            throw AccountStoreError.vaultLocked
        }
        var updated = account
        if account.isSecureNote {
            guard !account.issuer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  account.hasNotes else {
                throw AccountStoreError.emptyCredentials
            }
            updated.secret = ""
            updated.password = ""
            updated.domains = []
        } else {
            let normalizedSecret = Base32.normalize(account.secret)
            if !normalizedSecret.isEmpty {
                _ = try Base32.decode(normalizedSecret)
            }
            guard !normalizedSecret.isEmpty || !account.password.isEmpty else {
                throw AccountStoreError.emptyCredentials
            }
            updated.secret = normalizedSecret
        }
        guard let index = accounts.firstIndex(where: { $0.id == account.id }) else {
            return
        }
        updated.createdAt = accounts[index].createdAt
        updated.updatedAt = Date()
        accounts[index] = updated
        try saveToDisk()
    }

    /// 删除账号
    public func delete(_ account: TOTPAccount) {
        guard vaultState == .unlocked else { return }
        accounts.removeAll { $0.id == account.id }
        do {
            try saveToDisk()
        } catch {
            lastErrorMessage = "保存失败：\(error.localizedDescription)"
        }
    }

    /// 按拖拽手势调整账号顺序并持久化
    public func move(fromIndex sourceIndex: Int, toIndex destinationIndex: Int, persist: Bool = true) {
        guard vaultState == .unlocked else { return }
        guard accounts.indices.contains(sourceIndex) else { return }
        let clampedDestination = max(0, min(destinationIndex, accounts.count - 1))
        guard sourceIndex != clampedDestination else { return }

        let moved = accounts.remove(at: sourceIndex)
        accounts.insert(moved, at: clampedDestination)
        if persist {
            do {
                try saveToDisk()
            } catch {
                lastErrorMessage = "保存排序失败：\(error.localizedDescription)"
            }
        }
    }

    /// 将指定账号移动到目标账号所在位置并持久化
    public func move(accountID: UUID, toTargetID targetID: UUID) {
        guard let sourceIndex = accounts.firstIndex(where: { $0.id == accountID }),
              let targetIndex = accounts.firstIndex(where: { $0.id == targetID }) else {
            return
        }
        move(fromIndex: sourceIndex, toIndex: targetIndex, persist: true)
    }

    // MARK: - JSON 导出与导入

    /// 导出全部账号为格式化 JSON 数据
    public func exportJSONData() throws -> Data {
        guard vaultState == .unlocked else {
            throw AccountStoreError.vaultLocked
        }
        let payload = TOTPExportPayload(accounts: accounts)
        return try encoder.encode(payload)
    }

    /// 导出到指定文件 URL
    public func exportJSON(to url: URL) throws {
        let data = try exportJSONData()
        try data.write(to: url, options: .atomic)
    }

    /// 从 JSON 数据导入账号（支持包装格式与纯数组格式，自动去重）
    @discardableResult
    public func importJSON(from data: Data) throws -> ImportResult {
        guard vaultState == .unlocked else {
            throw AccountStoreError.vaultLocked
        }
        let incoming: [TOTPAccount]
        if let payload = try? decoder.decode(TOTPExportPayload.self, from: data) {
            incoming = payload.accounts
        } else {
            incoming = try decoder.decode([TOTPAccount].self, from: data)
        }

        var importedCount = 0
        var skippedCount = 0

        for item in incoming {
            var cleanItem = item
            if item.isSecureNote {
                guard !item.issuer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, item.hasNotes else {
                    skippedCount += 1
                    continue
                }
                cleanItem.secret = ""
                cleanItem.password = ""
                cleanItem.domains = []
            } else {
                let normalizedSecret = Base32.normalize(item.secret)
                if !normalizedSecret.isEmpty {
                    guard Base32.isValid(normalizedSecret) else {
                        skippedCount += 1
                        continue
                    }
                }
                guard !normalizedSecret.isEmpty || !item.password.isEmpty else {
                    skippedCount += 1
                    continue
                }
                cleanItem.secret = normalizedSecret
            }

            let alreadyExists = accounts.contains { existing in
                existing.id == cleanItem.id ||
                (existing.itemType == cleanItem.itemType &&
                 existing.secret == cleanItem.secret &&
                 existing.password == cleanItem.password &&
                 existing.notes == cleanItem.notes &&
                 existing.issuer.caseInsensitiveCompare(cleanItem.issuer) == .orderedSame &&
                 existing.accountName.caseInsensitiveCompare(cleanItem.accountName) == .orderedSame)
            }

            if alreadyExists {
                skippedCount += 1
            } else {
                accounts.append(cleanItem)
                importedCount += 1
            }
        }

        if importedCount > 0 {
            try saveToDisk()
        }

        return ImportResult(importedCount: importedCount, skippedCount: skippedCount)
    }

    /// 从 JSON 文件路径导入账号
    @discardableResult
    public func importJSON(from url: URL) throws -> ImportResult {
        let data = try Data(contentsOf: url)
        return try importJSON(from: data)
    }

    // MARK: - 持久化

    private func loadPlaintextFromDisk() {
        guard FileManager.default.fileExists(atPath: storageURL.path) else {
            return
        }
        do {
            let data = try Data(contentsOf: storageURL)
            if let payload = try? decoder.decode(TOTPExportPayload.self, from: data) {
                self.accounts = payload.accounts
            } else {
                self.accounts = try decoder.decode([TOTPAccount].self, from: data)
            }
        } catch {
            self.lastErrorMessage = "读取本地账号数据失败：\(error.localizedDescription)"
        }
    }

    private func saveToDisk() throws {
        let directory = storageURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let plaintext = try exportJSONData()
        let dataToWrite: Data
        if encryptedMode {
            guard let password = activeMasterPassword else {
                throw AccountStoreError.vaultLocked
            }
            dataToWrite = try VaultCrypto.encrypt(plaintext: plaintext, password: password)
        } else {
            dataToWrite = plaintext
        }
        try dataToWrite.write(to: storageURL, options: .atomic)
        // 限制文件权限为仅当前用户可读写 (0600)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storageURL.path)
        if encryptedMode {
            onEncryptedVaultSaved?(dataToWrite)
        }
    }

    // MARK: - 加密备份读取与安全恢复

    /// 读取当前磁盘上的加密保险库密文（仅加密模式可用）
    public func readEncryptedVaultData() throws -> Data {
        guard encryptedMode, vaultState == .unlocked else {
            throw AccountStoreError.vaultLocked
        }
        if !FileManager.default.fileExists(atPath: storageURL.path) {
            try saveToDisk()
        }
        return try Data(contentsOf: storageURL)
    }

    /// 先校验并解密云端加密备份，验证无损后再覆盖本地加密库并刷新内存数据
    @discardableResult
    public func restoreEncryptedVault(from encryptedData: Data, password: String? = nil) throws -> Int {
        guard encryptedMode else {
            throw AccountStoreError.vaultLocked
        }
        guard let decryptPassword = password ?? activeMasterPassword, !decryptPassword.isEmpty else {
            throw VaultCryptoError.emptyPassword
        }

        // 先试解密并解析，确保云端备份完整且密码正确，再落盘覆盖本地文件
        let plaintext = try VaultCrypto.decrypt(encryptedData: encryptedData, password: decryptPassword)
        let restoredAccounts: [TOTPAccount]
        if let payload = try? decoder.decode(TOTPExportPayload.self, from: plaintext) {
            restoredAccounts = payload.accounts
        } else {
            restoredAccounts = try decoder.decode([TOTPAccount].self, from: plaintext)
        }

        let directory = storageURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try encryptedData.write(to: storageURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storageURL.path)

        self.accounts = restoredAccounts
        self.activeMasterPassword = decryptPassword
        self.vaultState = .unlocked
        self.lastErrorMessage = nil
        return restoredAccounts.count
    }
}
