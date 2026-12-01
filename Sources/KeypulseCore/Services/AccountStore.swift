import Foundation
import Combine

/// 负责 TOTP 账号的增删改查、本地自动持久化以及 JSON 导出/导入
@MainActor
public final class AccountStore: ObservableObject {
    @Published public private(set) var accounts: [TOTPAccount] = []
    @Published public var lastErrorMessage: String?

    private let storageURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public struct ImportResult: Equatable {
        public let importedCount: Int
        public let skippedCount: Int
    }

    public init(storageURL: URL? = nil) {
        self.storageURL = storageURL ?? Self.defaultStorageURL()

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder

        loadFromDisk()
    }

    /// 默认本地存储路径：~/Library/Application Support/Keypulse/accounts.json
    /// 若新路径尚无数据而旧版 MacAuthenticator 路径存在数据，则自动无感迁移
    public static func defaultStorageURL() -> URL {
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

    // MARK: - CRUD 操作

    /// 添加新账号
    public func add(_ account: TOTPAccount) throws {
        _ = try Base32.decode(account.secret)
        var newAccount = account
        newAccount.secret = Base32.normalize(account.secret)
        newAccount.createdAt = Date()
        newAccount.updatedAt = Date()
        accounts.append(newAccount)
        try saveToDisk()
    }

    /// 修改已有账号
    public func update(_ account: TOTPAccount) throws {
        _ = try Base32.decode(account.secret)
        guard let index = accounts.firstIndex(where: { $0.id == account.id }) else {
            return
        }
        var updated = account
        updated.secret = Base32.normalize(account.secret)
        updated.createdAt = accounts[index].createdAt
        updated.updatedAt = Date()
        accounts[index] = updated
        try saveToDisk()
    }

    /// 删除指定账号
    public func delete(_ account: TOTPAccount) {
        accounts.removeAll { $0.id == account.id }
        try? saveToDisk()
    }

    /// 批量删除
    public func delete(at offsets: IndexSet) {
        for index in offsets.sorted(by: >) {
            if accounts.indices.contains(index) {
                accounts.remove(at: index)
            }
        }
        try? saveToDisk()
    }

    /// 拖拽排序（按 IndexSet）
    public func move(from source: IndexSet, to destination: Int) {
        var reordered = accounts
        let moving = source.sorted().map { reordered[$0] }
        for index in source.sorted(by: >) {
            reordered.remove(at: index)
        }
        let adjustedDestination = destination - source.filter { $0 < destination }.count
        reordered.insert(contentsOf: moving, at: max(0, min(adjustedDestination, reordered.count)))
        accounts = reordered
        try? saveToDisk()
    }

    /// 拖拽排序（将指定 ID 的账号移动到目标 ID 所在位置，可选是否立即持久化）
    public func move(accountID: UUID, toTargetID targetID: UUID, persist: Bool = true) {
        guard accountID != targetID,
              let fromIndex = accounts.firstIndex(where: { $0.id == accountID }),
              let toIndex = accounts.firstIndex(where: { $0.id == targetID }) else {
            return
        }
        let item = accounts.remove(at: fromIndex)
        accounts.insert(item, at: toIndex)
        if persist {
            try? saveToDisk()
        }
    }

    /// 拖拽排序（按索引交换，拖拽过程中仅更新内存避免高频 I/O 卡顿）
    public func move(fromIndex: Int, toIndex: Int, persist: Bool = true) {
        guard fromIndex != toIndex,
              accounts.indices.contains(fromIndex),
              accounts.indices.contains(toIndex) else {
            return
        }
        let item = accounts.remove(at: fromIndex)
        accounts.insert(item, at: toIndex)
        if persist {
            try? saveToDisk()
        }
    }

    /// 主动将当前排序持久化到磁盘（配合拖拽结束时调用）
    public func persistCurrentOrder() {
        try? saveToDisk()
    }

    // MARK: - JSON 导出与导入

    /// 生成格式化的导出 JSON 数据
    public func exportJSONData() throws -> Data {
        let payload = TOTPExportPayload(version: 1, exportedAt: Date(), accounts: accounts)
        return try encoder.encode(payload)
    }

    /// 导出 JSON 到指定文件路径
    public func exportJSON(to url: URL) throws {
        let data = try exportJSONData()
        try data.write(to: url, options: .atomic)
    }

    /// 从 JSON 数据导入账号（兼容 TOTPExportPayload 格式或纯 [TOTPAccount] 数组）
    @discardableResult
    public func importJSON(from data: Data) throws -> ImportResult {
        let incomingAccounts: [TOTPAccount]
        if let payload = try? decoder.decode(TOTPExportPayload.self, from: data) {
            incomingAccounts = payload.accounts
        } else {
            incomingAccounts = try decoder.decode([TOTPAccount].self, from: data)
        }

        var importedCount = 0
        var skippedCount = 0

        for item in incomingAccounts {
            let normalizedSecret = Base32.normalize(item.secret)
            guard Base32.isValid(normalizedSecret) else {
                skippedCount += 1
                continue
            }

            let alreadyExists = accounts.contains { existing in
                existing.id == item.id ||
                (existing.secret == normalizedSecret &&
                 existing.issuer.caseInsensitiveCompare(item.issuer) == .orderedSame &&
                 existing.accountName.caseInsensitiveCompare(item.accountName) == .orderedSame)
            }

            if alreadyExists {
                skippedCount += 1
            } else {
                var cleanItem = item
                cleanItem.secret = normalizedSecret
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

    private func loadFromDisk() {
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
        let data = try exportJSONData()
        try data.write(to: storageURL, options: .atomic)
        // 限制文件权限为仅当前用户可读写 (0600)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storageURL.path)
    }
}
