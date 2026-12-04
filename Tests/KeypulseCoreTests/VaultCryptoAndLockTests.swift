import XCTest
@testable import KeypulseCore

final class VaultCryptoAndLockTests: XCTestCase {
    func testVaultCryptoEncryptDecryptAndTamperDetection() throws {
        let plaintext = Data("{\"secret\":\"JBSWY3DPEHPK3PXP\",\"password\":\"S3cur3!Pass\"}".utf8)
        let encrypted = try VaultCrypto.encrypt(plaintext: plaintext, password: "my-master-password", iterations: 10_000)

        // 密文中绝不能包含明文片段
        let encryptedString = String(data: encrypted, encoding: .utf8) ?? ""
        XCTAssertFalse(encryptedString.contains("JBSWY3DPEHPK3PXP"))
        XCTAssertFalse(encryptedString.contains("S3cur3!Pass"))

        // 正确密码可完整解密
        let decrypted = try VaultCrypto.decrypt(encryptedData: encrypted, password: "my-master-password")
        XCTAssertEqual(decrypted, plaintext)

        // 错误密码必须失败
        XCTAssertThrowsError(try VaultCrypto.decrypt(encryptedData: encrypted, password: "wrong-password"))
    }

    @MainActor
    func testEncryptedAccountStoreLifecycleAndPasswordChange() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeypulseVaultTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let vaultURL = tempDir.appendingPathComponent("vault.enc")

        // 1. 首次启动：未设置主密码，不可写入
        let store = AccountStore(storageURL: vaultURL, encrypted: true)
        XCTAssertEqual(store.vaultState, .needsSetup)
        XCTAssertThrowsError(try store.add(TOTPAccount(issuer: "GitHub", accountName: "alice", password: "pwd", secret: "JBSWY3DPEHPK3PXP")))

        // 2. 设置主密码后自动解锁并可存密码 + 2FA + 仅密码账号
        try store.setupMasterPassword("pass1234")
        XCTAssertEqual(store.vaultState, .unlocked)

        try store.add(TOTPAccount(
            issuer: "GitHub",
            accountName: "alice@example.com",
            password: "MyGitHubPassword!",
            secret: "JBSWY3DPEHPK3PXP",
            domains: ["github.com"]
        ))
        try store.add(TOTPAccount(
            issuer: "InternalWiki",
            accountName: "alice",
            password: "OnlyPassword123",
            secret: "",
            domains: ["wiki.company.com"]
        ))

        // 验证磁盘加密文件不包含明文密码和密钥
        let onDiskString = try String(contentsOf: vaultURL, encoding: .utf8)
        XCTAssertFalse(onDiskString.contains("MyGitHubPassword!"))
        XCTAssertFalse(onDiskString.contains("JBSWY3DPEHPK3PXP"))
        XCTAssertFalse(onDiskString.contains("OnlyPassword123"))

        // 3. 锁定后内存清空
        store.lock()
        XCTAssertEqual(store.vaultState, .locked)
        XCTAssertTrue(store.accounts.isEmpty)

        // 4. 错误密码无法解锁，正确密码恢复全部数据
        XCTAssertThrowsError(try store.unlock(with: "wrongpass"))
        XCTAssertEqual(store.vaultState, .locked)

        try store.unlock(with: "pass1234")
        XCTAssertEqual(store.vaultState, .unlocked)
        XCTAssertEqual(store.accounts.count, 2)
        XCTAssertEqual(store.accounts[0].password, "MyGitHubPassword!")
        XCTAssertEqual(store.accounts[1].password, "OnlyPassword123")
        XCTAssertFalse(store.accounts[1].hasTOTP)

        // 5. 修改主密码后，旧密码失效、新密码可解锁
        XCTAssertThrowsError(try store.changeMasterPassword(oldPassword: "wrong", newPassword: "newpass5678"))
        try store.changeMasterPassword(oldPassword: "pass1234", newPassword: "newpass5678")

        store.lock()
        XCTAssertThrowsError(try store.unlock(with: "pass1234"))
        try store.unlock(with: "newpass5678")
        XCTAssertEqual(store.accounts.count, 2)
    }

    func testStrictCredentialMatchingAndLockedStateRejection() {
        let accounts = [
            TOTPAccount(
                issuer: "GitHub",
                accountName: "alice@example.com",
                password: "GitHubSecretPassword",
                secret: "JBSWY3DPEHPK3PXP",
                domains: ["github.com"]
            ),
            TOTPAccount(
                issuer: "Cloudflare",
                accountName: "ops@example.com",
                password: "CFSecretPassword",
                secret: "GEZDGNBVGY3TQOJQ",
                domains: [] // 未显式配置 domains，严禁用于账密自动填充
            ),
            TOTPAccount(
                issuer: "Backblaze",
                accountName: "user@example.com",
                password: "", // 只设置了用户名与域名，未设置密码：账密填充必须跳过
                secret: "JBSWY3DPEHPK3PXP",
                domains: ["backblaze.com"]
            )
        ]

        // 锁定态和未设置密码态必须拒绝返回任何凭据或验证码
        let lockedResp = NativeHostService.handle(
            request: NativeHostRequest(action: "query_credentials", host: "github.com"),
            vaultState: .locked,
            accounts: accounts
        )
        XCTAssertFalse(lockedResp.ok)
        XCTAssertEqual(lockedResp.state, "locked")
        XCTAssertNil(lockedResp.credentials)

        let setupResp = NativeHostService.handle(
            request: NativeHostRequest(action: "ping"),
            vaultState: .needsSetup,
            accounts: accounts
        )
        XCTAssertFalse(setupResp.ok)
        XCTAssertEqual(setupResp.state, "needs_setup")

        // 严格匹配 github.com：仅返回 GitHub，不返回 Cloudflare
        let credResp = NativeHostService.handle(
            request: NativeHostRequest(action: "query_credentials", host: "gist.github.com"),
            vaultState: .unlocked,
            accounts: accounts
        )
        XCTAssertTrue(credResp.ok)
        XCTAssertEqual(credResp.credentials?.count, 1)
        XCTAssertEqual(credResp.credentials?.first?.username, "alice@example.com")
        XCTAssertEqual(credResp.credentials?.first?.password, "GitHubSecretPassword")

        // 未配置 domains 的 Cloudflare 绝不命中账密严格匹配
        let cfResp = NativeHostService.handle(
            request: NativeHostRequest(action: "query_credentials", host: "cloudflare.com"),
            vaultState: .unlocked,
            accounts: accounts
        )
        XCTAssertTrue(cfResp.ok)
        XCTAssertEqual(cfResp.credentials?.count, 0)

        // 钓鱼域名绝不命中
        let phishResp = NativeHostService.handle(
            request: NativeHostRequest(action: "query_credentials", host: "github.com.evil.com"),
            vaultState: .unlocked,
            accounts: accounts
        )
        XCTAssertEqual(phishResp.credentials?.count, 0)

        // 只设置了用户名与域名但未设置密码的账号必须跳过
        let noPasswordResp = NativeHostService.handle(
            request: NativeHostRequest(action: "query_credentials", host: "secure.backblaze.com"),
            vaultState: .unlocked,
            accounts: accounts
        )
        XCTAssertTrue(noPasswordResp.ok)
        XCTAssertEqual(noPasswordResp.credentials?.count, 0)
    }

    @MainActor
    func testSecureNoteEncryptedPersistenceAndBrowserIsolation() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeypulseSecureNoteTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let vaultURL = tempDir.appendingPathComponent("vault.enc")

        let store = AccountStore(storageURL: vaultURL, encrypted: true)
        try store.setupMasterPassword("note-pass-123")

        let recoveryNote = TOTPAccount(
            itemType: .secureNote,
            issuer: "GitHub Recovery Codes",
            notes: "CODE-1111-AAAA\nCODE-2222-BBBB"
        )
        try store.add(recoveryNote)

        // 磁盘加密文件绝不包含明文恢复码
        let diskText = try String(contentsOf: vaultURL, encoding: .utf8)
        XCTAssertFalse(diskText.contains("CODE-1111-AAAA"))
        XCTAssertFalse(diskText.contains("CODE-2222-BBBB"))

        // 锁定再解锁后完整恢复
        store.lock()
        try store.unlock(with: "note-pass-123")
        XCTAssertEqual(store.accounts.count, 1)
        XCTAssertTrue(store.accounts[0].isSecureNote)
        XCTAssertEqual(store.accounts[0].notes, "CODE-1111-AAAA\nCODE-2222-BBBB")
        XCTAssertEqual(store.accounts[0].displaySubtitle, "")

        // 安全笔记绝不通过 NativeHost 返回给浏览器插件（无论 query 还是 query_credentials）
        let totpResp = NativeHostService.handle(
            request: NativeHostRequest(action: "query", host: "github.com", query: "GitHub"),
            vaultState: .unlocked,
            accounts: store.accounts
        )
        XCTAssertEqual(totpResp.items?.count, 0)

        let credResp = NativeHostService.handle(
            request: NativeHostRequest(action: "query_credentials", host: "github.com"),
            vaultState: .unlocked,
            accounts: store.accounts
        )
        XCTAssertEqual(credResp.credentials?.count, 0)
    }
}
