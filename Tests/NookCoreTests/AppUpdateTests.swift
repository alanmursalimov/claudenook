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

    func testReleaseFromPage() {
        let release = AppRelease(page: URL(string: "https://github.com/alanmursalimov/claudenook/releases/tag/v0.2.4")!)
        XCTAssertEqual(release?.version, version("0.2.4"))
        XCTAssertEqual(release?.download.absoluteString,
                       "https://github.com/alanmursalimov/claudenook/releases/download/v0.2.4/ClaudeNook.zip")
    }

    func testOtherPagesAreNoRelease() {
        for page in ["https://github.com/alanmursalimov/claudenook/releases", // no release yet
                     "https://github.com/alanmursalimov/claudenook/releases/tag/nightly",
                     "https://github.com/alanmursalimov/claudenook/releases/tag/v1.0/../../x",
                     "https://github.com/someone/else/releases/tag/v9.0",
                     "http://github.com/alanmursalimov/claudenook/releases/tag/v9.0",
                     "https://example.com/releases/tag/v9.0"] {
            XCTAssertNil(AppRelease(page: URL(string: page)!), page)
        }
    }
}
