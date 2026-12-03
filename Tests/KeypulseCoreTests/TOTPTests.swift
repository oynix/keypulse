import XCTest
@testable import KeypulseCore

final class TOTPTests: XCTestCase {
    // RFC 6238 Appendix B 官方测试向量
    func testRFC6238VectorsSHA1() {
        let secret = Data("12345678901234567890".utf8)
        let vectors: [(TimeInterval, String)] = [
            (59, "94287082"),
            (1111111109, "07081804"),
            (1111111111, "14050471"),
            (1234567890, "89005924"),
            (2000000000, "69279037"),
            (20000000000, "65353130")
        ]

        for (timestamp, expected) in vectors {
            let code = TOTPGenerator.generateCode(
                secretData: secret,
                algorithm: .sha1,
                digits: 8,
                period: 30,
                at: Date(timeIntervalSince1970: timestamp)
            )
            XCTAssertEqual(code, expected, "SHA1 mismatch at timestamp \(timestamp)")
        }
    }

    func testRFC6238VectorsSHA256() {
        let secret = Data("12345678901234567890123456789012".utf8)
        let vectors: [(TimeInterval, String)] = [
            (59, "46119246"),
            (1111111109, "68084774"),
            (1111111111, "67062674"),
            (1234567890, "91819424"),
            (2000000000, "90698825"),
            (20000000000, "77737706")
        ]

        for (timestamp, expected) in vectors {
            let code = TOTPGenerator.generateCode(
                secretData: secret,
                algorithm: .sha256,
                digits: 8,
                period: 30,
                at: Date(timeIntervalSince1970: timestamp)
            )
            XCTAssertEqual(code, expected, "SHA256 mismatch at timestamp \(timestamp)")
        }
    }

    func testRFC6238VectorsSHA512() {
        let secret = Data("1234567890123456789012345678901234567890123456789012345678901234".utf8)
        let vectors: [(TimeInterval, String)] = [
            (59, "90693936"),
            (1111111109, "25091201"),
            (1111111111, "99943326"),
            (1234567890, "93441116"),
            (2000000000, "38618901"),
            (20000000000, "47863826")
        ]

        for (timestamp, expected) in vectors {
            let code = TOTPGenerator.generateCode(
                secretData: secret,
                algorithm: .sha512,
                digits: 8,
                period: 30,
                at: Date(timeIntervalSince1970: timestamp)
            )
            XCTAssertEqual(code, expected, "SHA512 mismatch at timestamp \(timestamp)")
        }
    }

    func testBase32DecodeAndNormalize() throws {
        let decoded = try Base32.decode("jbsw y3dp-ehpk 3pxp")
        let expected = Data([0x48, 0x65, 0x6C, 0x6C, 0x6F, 0x21, 0xDE, 0xAD, 0xBE, 0xEF])
        XCTAssertEqual(decoded, expected)
        XCTAssertThrowsError(try Base32.decode("INVALID_CHAR!"))
    }

    func testOTPAuthURIParseAndRoundTrip() throws {
        let uri = "otpauth://totp/GitHub:alice%40example.com?secret=JBSWY3DPEHPK3PXP&issuer=GitHub&algorithm=SHA256&digits=8&period=60"
        let account = try OTPAuthURIParser.parse(uri)
        XCTAssertEqual(account.issuer, "GitHub")
        XCTAssertEqual(account.accountName, "alice@example.com")
        XCTAssertEqual(account.secret, "JBSWY3DPEHPK3PXP")
        XCTAssertEqual(account.algorithm, .sha256)
        XCTAssertEqual(account.digits, 8)
        XCTAssertEqual(account.period, 60)

        let regenerated = OTPAuthURIParser.makeURI(for: account)
        let reparsed = try OTPAuthURIParser.parse(regenerated)
        XCTAssertEqual(reparsed.issuer, account.issuer)
        XCTAssertEqual(reparsed.accountName, account.accountName)
        XCTAssertEqual(reparsed.secret, account.secret)
        XCTAssertEqual(reparsed.algorithm, account.algorithm)
        XCTAssertEqual(reparsed.digits, account.digits)
        XCTAssertEqual(reparsed.period, account.period)
    }

    @MainActor
    func testAccountStoreCRUDAndJSONExportImport() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeypulseTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storageURL = tempDir.appendingPathComponent("accounts.json")
        let store = AccountStore(storageURL: storageURL)

        // 1. 添加
        let acc = TOTPAccount(
            issuer: "GitHub",
            accountName: "dev@example.com",
            secret: "JBSWY3DPEHPK3PXP"
        )
        try store.add(acc)
        XCTAssertEqual(store.accounts.count, 1)

        // 2. 修改
        var edited = store.accounts[0]
        edited.issuer = "GitHub Enterprise"
        edited.digits = 8
        try store.update(edited)
        XCTAssertEqual(store.accounts[0].issuer, "GitHub Enterprise")
        XCTAssertEqual(store.accounts[0].digits, 8)

        // 3. 导出 JSON
        let exportURL = tempDir.appendingPathComponent("backup.json")
        try store.exportJSON(to: exportURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: exportURL.path))

        // 4. 在新 Store 中导入 JSON
        let store2 = AccountStore(storageURL: tempDir.appendingPathComponent("accounts2.json"))
        let result1 = try store2.importJSON(from: exportURL)
        XCTAssertEqual(result1.importedCount, 1)
        XCTAssertEqual(result1.skippedCount, 0)
        XCTAssertEqual(store2.accounts[0].issuer, "GitHub Enterprise")

        // 5. 重复导入自动跳过
        let result2 = try store2.importJSON(from: exportURL)
        XCTAssertEqual(result2.importedCount, 0)
        XCTAssertEqual(result2.skippedCount, 1)

        // 6. 删除
        store2.delete(store2.accounts[0])
        XCTAssertTrue(store2.accounts.isEmpty)
    }

    @MainActor
    func testAccountStoreManualReorderPersistence() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeypulseReorderTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storageURL = tempDir.appendingPathComponent("accounts.json")
        let store = AccountStore(storageURL: storageURL)

        let a1 = TOTPAccount(issuer: "First", accountName: "1@test.com", secret: "JBSWY3DPEHPK3PXP")
        let a2 = TOTPAccount(issuer: "Second", accountName: "2@test.com", secret: "JBSWY3DPEHPK3PXQ")
        let a3 = TOTPAccount(issuer: "Third", accountName: "3@test.com", secret: "JBSWY3DPEHPK3PXR")
        try store.add(a1)
        try store.add(a2)
        try store.add(a3)

        // 默认按创建顺序
        XCTAssertEqual(store.accounts.map(\.issuer), ["First", "Second", "Third"])

        // 手动拖拽：将 Third 拖到 First 位置
        store.move(accountID: a3.id, toTargetID: a1.id)
        XCTAssertEqual(store.accounts.map(\.issuer), ["Third", "First", "Second"])

        // 重新从磁盘加载，验证排序已持久化
        let reloadedStore = AccountStore(storageURL: storageURL)
        XCTAssertEqual(reloadedStore.accounts.map(\.issuer), ["Third", "First", "Second"])
    }

    func testPinyinSearchMatching() {
        let tencent = TOTPAccount(
            issuer: "腾讯云",
            accountName: "admin@qq.com",
            secret: "JBSWY3DPEHPK3PXP"
        )
        let aliyun = TOTPAccount(
            issuer: "阿里云 Cloud",
            accountName: "ops@example.com",
            secret: "JBSWY3DPEHPK3PXP"
        )

        // 全拼与前缀匹配
        XCTAssertTrue(AccountSearchMatcher.matches(tencent, query: "teng"))
        XCTAssertTrue(AccountSearchMatcher.matches(tencent, query: "tengxun"))
        XCTAssertTrue(AccountSearchMatcher.matches(tencent, query: "TENGXUNYUN"))
        XCTAssertTrue(AccountSearchMatcher.matches(tencent, query: "xun yun"))

        // 拼音首字母匹配
        XCTAssertTrue(AccountSearchMatcher.matches(tencent, query: "txy"))
        XCTAssertTrue(AccountSearchMatcher.matches(tencent, query: "tx"))

        // 原文与账号名匹配
        XCTAssertTrue(AccountSearchMatcher.matches(tencent, query: "腾讯"))
        XCTAssertTrue(AccountSearchMatcher.matches(tencent, query: "admin"))

        // 中英混合与多词匹配
        XCTAssertTrue(AccountSearchMatcher.matches(aliyun, query: "ali"))
        XCTAssertTrue(AccountSearchMatcher.matches(aliyun, query: "aly"))
        XCTAssertTrue(AccountSearchMatcher.matches(aliyun, query: "alyc"))
        XCTAssertTrue(AccountSearchMatcher.matches(aliyun, query: "cloud"))
        XCTAssertTrue(AccountSearchMatcher.matches(aliyun, query: "aliyuncloud"))
        XCTAssertTrue(AccountSearchMatcher.matches(aliyun, query: "ali cloud"))

        // 不相关关键词不命中
        XCTAssertFalse(AccountSearchMatcher.matches(tencent, query: "baidu"))
        XCTAssertFalse(AccountSearchMatcher.matches(tencent, query: "华为"))
    }
}
