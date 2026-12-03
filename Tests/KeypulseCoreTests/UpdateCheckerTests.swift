import XCTest
@testable import KeypulseCore

final class UpdateCheckerTests: XCTestCase {
    func testVersionComparison() {
        XCTAssertTrue(UpdateChecker.isNewerVersion("v1.0.6", than: "1.0.5"))
        XCTAssertTrue(UpdateChecker.isNewerVersion("1.0.10", than: "1.0.9"))
        XCTAssertTrue(UpdateChecker.isNewerVersion("1.1", than: "1.0.9"))
        XCTAssertTrue(UpdateChecker.isNewerVersion("2.0.0", than: "1.9.9"))
        XCTAssertFalse(UpdateChecker.isNewerVersion("v1.0.5", than: "1.0.5"))
        XCTAssertFalse(UpdateChecker.isNewerVersion("1.0.4", than: "1.0.5"))
        XCTAssertFalse(UpdateChecker.isNewerVersion("1.0.5", than: "1.0.5.0"))
    }

    func testParseReleaseAndSelectPreferredAsset() throws {
        let json = """
        {
          "tag_name": "v1.0.6",
          "body": "### What's Changed\\n- 修复若干问题",
          "html_url": "https://github.com/oynix/keypulse/releases/tag/v1.0.6",
          "assets": [
            {
              "name": "Keypulse-v1.0.6-macOS-arm64.zip",
              "browser_download_url": "https://github.com/oynix/keypulse/releases/download/v1.0.6/Keypulse-v1.0.6-macOS-arm64.zip"
            },
            {
              "name": "Keypulse-v1.0.6-macOS-universal.zip",
              "browser_download_url": "https://github.com/oynix/keypulse/releases/download/v1.0.6/Keypulse-v1.0.6-macOS-universal.zip"
            }
          ]
        }
        """
        let data = Data(json.utf8)

        let armRelease = try UpdateChecker.parseRelease(data: data, isARM64: true)
        XCTAssertEqual(armRelease.version, "1.0.6")
        XCTAssertEqual(armRelease.tagName, "v1.0.6")
        XCTAssertEqual(armRelease.assetName, "Keypulse-v1.0.6-macOS-arm64.zip")
        XCTAssertEqual(
            armRelease.downloadURL?.absoluteString,
            "https://github.com/oynix/keypulse/releases/download/v1.0.6/Keypulse-v1.0.6-macOS-arm64.zip"
        )

        let intelRelease = try UpdateChecker.parseRelease(data: data, isARM64: false)
        XCTAssertEqual(intelRelease.assetName, "Keypulse-v1.0.6-macOS-universal.zip")
        XCTAssertEqual(
            intelRelease.downloadURL?.absoluteString,
            "https://github.com/oynix/keypulse/releases/download/v1.0.6/Keypulse-v1.0.6-macOS-universal.zip"
        )
    }
}
