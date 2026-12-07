import XCTest
@testable import KeypulseCore

final class S3BackupServiceTests: XCTestCase {
    func testSigV4PathStyleAndVirtualHostStyleSigning() throws {
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000) // 2023-11-14T22:13:20Z

        let pathStyleConfig = S3BackupConfig(
            endpoint: "https://s3.us-west-004.backblazeb2.com",
            region: "us-west-004",
            bucket: "my-keypulse-bucket",
            objectKey: "keypulse/vault.enc",
            accessKeyID: "AKIAIOSFODNN7EXAMPLE",
            secretAccessKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
            usePathStyle: true
        )

        let putBody = Data("encrypted-payload".utf8)
        let req1 = try S3BackupService.makeSignedRequest(
            method: "PUT",
            config: pathStyleConfig,
            body: putBody,
            contentType: "application/octet-stream",
            date: fixedDate
        )

        XCTAssertEqual(req1.url?.absoluteString, "https://s3.us-west-004.backblazeb2.com/my-keypulse-bucket/keypulse/vault.enc")
        XCTAssertEqual(req1.value(forHTTPHeaderField: "Host"), "s3.us-west-004.backblazeb2.com")
        XCTAssertEqual(req1.value(forHTTPHeaderField: "x-amz-date"), "20231114T221320Z")
        XCTAssertEqual(req1.value(forHTTPHeaderField: "x-amz-content-sha256"), S3BackupService.sha256Hex(putBody))

        let authHeader = try XCTUnwrap(req1.value(forHTTPHeaderField: "Authorization"))
        XCTAssertTrue(authHeader.hasPrefix("AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20231114/us-west-004/s3/aws4_request, SignedHeaders=content-type;host;x-amz-content-sha256;x-amz-date, Signature="))

        // Virtual-Hosted Style 检查
        var vhostConfig = pathStyleConfig
        vhostConfig.usePathStyle = false
        let req2 = try S3BackupService.makeSignedRequest(method: "GET", config: vhostConfig, date: fixedDate)
        XCTAssertEqual(req2.url?.absoluteString, "https://my-keypulse-bucket.s3.us-west-004.backblazeb2.com/keypulse/vault.enc")
        XCTAssertEqual(req2.value(forHTTPHeaderField: "Host"), "my-keypulse-bucket.s3.us-west-004.backblazeb2.com")
    }

    func testUploadRejectsPlaintextData() async {
        let config = S3BackupConfig(
            endpoint: "https://example.r2.cloudflarestorage.com",
            region: "auto",
            bucket: "vaults",
            objectKey: "vault.enc",
            accessKeyID: "key",
            secretAccessKey: "secret"
        )
        let plaintext = Data("{\"accounts\":[]}".utf8)

        do {
            try await S3BackupService.uploadVault(encryptedData: plaintext, config: config)
            XCTFail("明文数据必须被拒绝上传")
        } catch let error as S3BackupError {
            XCTAssertEqual(error, .notEncryptedVault)
        } catch {
            XCTFail("非预期错误：\(error)")
        }
    }

    @MainActor
    func testAccountStoreSafeRestorePreservesLocalDataOnWrongPassword() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeypulseS3RestoreTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let localVaultURL = tempDir.appendingPathComponent("local.enc")
        let cloudVaultURL = tempDir.appendingPathComponent("cloud.enc")

        // 构造云端加密备份（密码 cloudpass）
        let cloudStore = AccountStore(storageURL: cloudVaultURL, encrypted: true)
        try cloudStore.setupMasterPassword("cloudpass")
        try cloudStore.add(TOTPAccount(issuer: "CloudItem", accountName: "cloud@example.com", password: "pwd", secret: "JBSWY3DPEHPK3PXP"))
        let cloudEncryptedData = try cloudStore.readEncryptedVaultData()

        // 构造本地库（密码 localpass）
        let localStore = AccountStore(storageURL: localVaultURL, encrypted: true)
        try localStore.setupMasterPassword("localpass")
        try localStore.add(TOTPAccount(issuer: "LocalItem", accountName: "local@example.com", password: "pwd", secret: "GEZDGNBVGY3TQOJQ"))

        // 用错误的密码恢复必须失败，且本地数据完好无损
        XCTAssertThrowsError(try localStore.restoreEncryptedVault(from: cloudEncryptedData, password: "wrong"))
        XCTAssertEqual(localStore.accounts.count, 1)
        XCTAssertEqual(localStore.accounts.first?.issuer, "LocalItem")

        // 用正确的云端主密码恢复成功
        let restoredCount = try localStore.restoreEncryptedVault(from: cloudEncryptedData, password: "cloudpass")
        XCTAssertEqual(restoredCount, 1)
        XCTAssertEqual(localStore.accounts.first?.issuer, "CloudItem")
    }

    func testSnapshotObjectKeyGeneration() {
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000) // 2023-11-14 22:13:20 UTC
        let utc = TimeZone(secondsFromGMT: 0)!

        XCTAssertEqual(
            S3BackupService.snapshotObjectKey(for: "keypulse/vault.enc", date: fixedDate, timeZone: utc),
            "keypulse/history/vault-20231114-221320.enc"
        )
        XCTAssertEqual(
            S3BackupService.snapshotObjectKey(for: "vault.enc", date: fixedDate, timeZone: utc),
            "history/vault-20231114-221320.enc"
        )
    }

    func testParseHTTPDateRFC1123() throws {
        let parsed = try XCTUnwrap(S3BackupService.parseHTTPDate("Mon, 07 Dec 2026 01:08:26 GMT"))
        let formatter = ISO8601DateFormatter()
        XCTAssertEqual(formatter.string(from: parsed), "2026-12-07T01:08:26Z")
    }
}
