import XCTest
@testable import LocalReader

final class BookIsleReleaseTests: XCTestCase {
    private func release(_ tag: String, _ names: [String], preview: Bool = false) -> BookIsleRelease {
        BookIsleRelease(tag_name: tag, draft: false, prerelease: preview,
                        assets: names.map { .init(name: $0, state: "uploaded") })
    }

    func testVersionResetAndSameVersionRebuild() throws {
        let stable = release("v1.0", ["BookIsle-1.0-build35-unsigned.ipa", "BookIsle-1.0-build35-unsigned.ipa.sha256"])
        XCTAssertEqual(try stable.availableVersion(installedBuild: 34), "1.0（35）")
        XCTAssertNil(try stable.availableVersion(installedBuild: 35))
        XCTAssertNil(try stable.availableVersion(installedBuild: 36))
        let old = release("v2.5.3", ["BookIsle-2.5.3-build34-unsigned.ipa"])
        XCTAssertNil(try old.availableVersion(installedBuild: 35))
    }

    func testInvalidOrUnpublishedReleases() {
        for invalid in [release("v1.1", []), release("v1.1", ["BookIsle-1.0-build36-unsigned.ipa"]),
                        release("v1.1", ["BookIsle-1.1-build36-unsigned.ipa"], preview: true),
                        release("v1.1", ["BookIsle-1.1-build36-unsigned.ipa.sha256"])] {
            XCTAssertThrowsError(try invalid.availableVersion(installedBuild: 35))
        }
    }

    func testGitHubResponse() throws {
        let data = Data(#"{"tag_name":"v1.0.1","prerelease":false,"draft":false,"assets":[{"name":"BookIsle-1.0.1-build36-unsigned.ipa","state":"uploaded"}]}"#.utf8)
        let value = try JSONDecoder().decode(BookIsleRelease.self, from: data)
        XCTAssertEqual(try value.availableVersion(installedBuild: 35), "1.0.1（36）")
    }
}
