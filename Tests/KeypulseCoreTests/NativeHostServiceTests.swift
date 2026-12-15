import XCTest
@testable import KeypulseCore

final class NativeHostServiceTests: XCTestCase {
    func testDomainKeywordExtraction() {
        XCTAssertEqual(NativeHostService.extractDomainKeywords(from: "github.com"), ["github"])
        XCTAssertEqual(NativeHostService.extractDomainKeywords(from: "console.aws.amazon.com"), ["aws", "amazon"])
        XCTAssertEqual(NativeHostService.extractDomainKeywords(from: "login.microsoftonline.com:443"), ["microsoftonline"])
        XCTAssertEqual(NativeHostService.extractDomainKeywords(from: "www.cloudflare.com"), ["cloudflare"])
    }

    func testQueryMatchesHostAndNeverLeaksSecret() throws {
        let accounts = [
            TOTPAccount(issuer: "Cloudflare", accountName: "ops@example.com", secret: "JBSWY3DPEHPK3PXP"),
            TOTPAccount(issuer: "GitHub", accountName: "alice@example.com", secret: "GEZDGNBVGY3TQOJQ")
        ]

        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let response = NativeHostService.handle(
            request: NativeHostRequest(action: "query", host: "github.com", query: nil),
            accounts: accounts,
            at: date
        )

        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.matchedCount, 1)
        // 有命中当前站点的账号时，默认仅返回命中的条目，不混入其他站点
        XCTAssertEqual(response.items?.count, 1)
        XCTAssertEqual(response.items?.first?.title, "GitHub")
        XCTAssertEqual(response.items?.first?.matched, true)

        // 严格校验序列化 JSON 中绝不包含任何明文密钥
        let jsonData = try JSONEncoder().encode(response)
        let jsonString = String(data: jsonData, encoding: .utf8) ?? ""
        XCTAssertFalse(jsonString.contains("JBSWY3DPEHPK3PXP"))
        XCTAssertFalse(jsonString.contains("GEZDGNBVGY3TQOJQ"))
    }

    func testNativeMessagingFrameRoundTrip() throws {
        let payload = Data("{\"ok\":true}".utf8)
        let frame = NativeHostService.encodeFrame(payload)
        XCTAssertEqual(frame.count, 4 + payload.count)
        let decoded = NativeHostService.decodeFrame(from: frame)
        XCTAssertEqual(decoded, payload)
    }

    func testCustomDomainsNormalizationAndMatching() {
        let parsed = TOTPAccount.parseDomains(
            from: "https://SSO.Company.com/login, *.internal.corp:8443  sso.company.com\nauth.partner.io"
        )
        XCTAssertEqual(parsed, ["sso.company.com", "internal.corp", "auth.partner.io"])

        let account = TOTPAccount(
            issuer: "公司门户",
            accountName: "zhangsan",
            secret: "JBSWY3DPEHPK3PXP",
            domains: parsed
        )

        // 精确域名和合法子域名应命中
        XCTAssertTrue(NativeHostService.matchesHost(account, host: "sso.company.com"))
        XCTAssertTrue(NativeHostService.matchesHost(account, host: "dev.internal.corp"))
        XCTAssertTrue(NativeHostService.matchesHost(account, host: "auth.partner.io:443"))

        // 钓鱼/伪造后缀域名绝不能误命中
        XCTAssertFalse(NativeHostService.matchesHost(account, host: "evilinternal.corp"))
        XCTAssertFalse(NativeHostService.matchesHost(account, host: "sso.company.com.evil.com"))
    }

    func testLegacyAccountJSONWithoutDomainsDecodesCleanly() throws {
        let legacyJSON = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "issuer": "GitHub",
          "accountName": "alice@example.com",
          "secret": "JBSWY3DPEHPK3PXP",
          "algorithm": "SHA1",
          "digits": 6,
          "period": 30,
          "createdAt": "2026-01-01T00:00:00Z",
          "updatedAt": "2026-01-01T00:00:00Z"
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(TOTPAccount.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.domains, [])
        XCTAssertEqual(decoded.issuer, "GitHub")
    }

    func testQueryFiltersAccountsWithExplicitDomains() {
        let accounts = [
            TOTPAccount(issuer: "GitHub", accountName: "alice", secret: "JBSWY3DPEHPK3PXP", domains: ["github.com"]),
            TOTPAccount(issuer: "Backblaze", accountName: "bob", secret: "GEZDGNBVGY3TQOJQ", domains: ["backblaze.com"]),
            TOTPAccount(issuer: "Generic", accountName: "charlie", secret: "JBSWY3DPEHPK3PXP", domains: [])
        ]

        let date = Date(timeIntervalSince1970: 1_700_000_000)

        // 访问 github.com：已有命中当前站点的 GitHub，仅返回 GitHub，不混入其他未配置域名或绑定其他域名的账号
        let ghResp = NativeHostService.handle(
            request: NativeHostRequest(action: "query", host: "github.com", query: nil),
            accounts: accounts,
            at: date
        )
        XCTAssertTrue(ghResp.ok)
        XCTAssertEqual(ghResp.items?.map(\.title), ["GitHub"])
        XCTAssertEqual(ghResp.items?.first?.matched, true)

        // 访问不相关域名：已填写 domains 的 GitHub 和 Backblaze 均不返回
        let otherResp = NativeHostService.handle(
            request: NativeHostRequest(action: "query", host: "example.org", query: nil),
            accounts: accounts,
            at: date
        )
        XCTAssertEqual(otherResp.items?.map(\.title), ["Generic"])

        // 在 github.com 上输入搜索词时，依然过滤掉绑定了其他域名的账号
        let searchResp = NativeHostService.handle(
            request: NativeHostRequest(action: "query", host: "github.com", query: "bob"),
            accounts: accounts,
            at: date
        )
        XCTAssertEqual(searchResp.items?.count, 0)
    }

    func testQueryCredentialsIncludesCurrentTOTPCodeWithoutLeakingSecret() throws {
        let withTOTP = TOTPAccount(
            issuer: "GitHub",
            accountName: "alice@example.com",
            password: "s3cr3t-password",
            secret: "JBSWY3DPEHPK3PXP",
            domains: ["github.com"]
        )
        let passwordOnly = TOTPAccount(
            issuer: "GitHub Alt",
            accountName: "bob@example.com",
            password: "alt-password",
            secret: "",
            domains: ["github.com"]
        )

        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let expectedCode = try TOTPGenerator.generateCode(for: withTOTP, at: date)

        let response = NativeHostService.handle(
            request: NativeHostRequest(action: "query_credentials", host: "github.com"),
            accounts: [withTOTP, passwordOnly],
            at: date
        )

        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.credentials?.count, 2)

        let first = try XCTUnwrap(response.credentials?.first)
        XCTAssertTrue(first.hasTOTP)
        XCTAssertEqual(first.totpCode, expectedCode)
        XCTAssertEqual(first.formattedTOTPCode, TOTPGenerator.formatCode(expectedCode))

        let second = try XCTUnwrap(response.credentials?.last)
        XCTAssertFalse(second.hasTOTP)
        XCTAssertNil(second.totpCode)
        XCTAssertNil(second.formattedTOTPCode)

        // 严禁泄露 Base32 密钥
        let jsonData = try JSONEncoder().encode(response)
        let jsonString = String(data: jsonData, encoding: .utf8) ?? ""
        XCTAssertFalse(jsonString.contains("JBSWY3DPEHPK3PXP"))
    }
}
