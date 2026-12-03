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
        XCTAssertEqual(response.items?.count, 2)
        // 匹配当前站点的账号必须排在第一位
        XCTAssertEqual(response.items?.first?.title, "GitHub")
        XCTAssertEqual(response.items?.first?.matched, true)
        XCTAssertEqual(response.items?.last?.title, "Cloudflare")
        XCTAssertEqual(response.items?.last?.matched, false)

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
}
