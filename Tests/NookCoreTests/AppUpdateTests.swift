import XCTest
@testable import NookCore

final class AppUpdateTests: XCTestCase {
    private func version(_ text: String) -> AppVersion { AppVersion(text)! }

    func testVersionOrder() {
        XCTAssertLessThan(version("0.2.9"), version("v0.2.10"))
        XCTAssertLessThan(version("0.2.4"), version("0.3"))
        XCTAssertLessThan(version("0.9.9"), version("1.0.0"))
        XCTAssertEqual(version("v1.0"), version("1.0.0"))
        XCTAssertFalse(version("0.2.4") < version("0.2.4"))
    }

    func testNotVersions() {
        for text in ["", "v", "dev", "1.0-beta", "1..2", "1.", "-1.0", "99999999999999999999.0"] {
            XCTAssertNil(AppVersion(text), text)
        }
    }

    private let sum = String(repeating: "aB", count: 32)

    private func release(tag: String = "v0.2.4", name: String = "ClaudeNook.zip",
                         url: String = "https://github.com/alanmursalimov/claudenook/releases/download/v0.2.4/ClaudeNook.zip",
                         digest: String?) -> AppRelease? {
        var asset: [String: Any] = ["name": name, "browser_download_url": url]
        asset["digest"] = digest
        let dmg: [String: Any] = ["name": "ClaudeNook.dmg", "browser_download_url": "https://example.com/x.dmg"]
        return AppRelease(json: try! JSONSerialization.data(withJSONObject: ["tag_name": tag, "assets": [dmg, asset]]))
    }

    func testReleaseParsing() {
        let parsed = release(digest: "sha256:\(sum)")
        XCTAssertEqual(parsed?.version, version("0.2.4"))
        XCTAssertEqual(parsed?.download.lastPathComponent, "ClaudeNook.zip")
        XCTAssertEqual(parsed?.sha256, sum.lowercased())
    }

    func testReleaseRejectsWhatItCannotVerify() {
        XCTAssertNil(release(digest: nil))
        XCTAssertNil(release(digest: "md5:abc"))
        XCTAssertNil(release(digest: "sha256:abc"))
        XCTAssertNil(release(tag: "nightly", digest: "sha256:\(sum)"))
        XCTAssertNil(release(name: "Other.zip", digest: "sha256:\(sum)"))
        XCTAssertNil(release(url: "https://example.com/ClaudeNook.zip", digest: "sha256:\(sum)"))
        XCTAssertNil(release(url: "http://github.com/alanmursalimov/claudenook/releases/download/v1/ClaudeNook.zip", digest: "sha256:\(sum)"))
        XCTAssertNil(AppRelease(json: Data("not json".utf8)))
        XCTAssertNil(AppRelease(json: Data(#"{"message":"API rate limit exceeded"}"#.utf8)))
    }
}
