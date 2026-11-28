import Foundation
import Testing
@testable import ArborCore

@Suite struct AppReleaseTests {
    @Test func versionOrdering() {
        let v = { AppVersion($0)! }
        #expect(v("0.2.10") > v("0.2.9"))
        #expect(v("v1.0") == v("1.0.0"))
        #expect(v("1.0.1") > v("1.0"))
        #expect(v("0.3.0-beta") == v("0.3"))
        #expect(!(v("0.2.2") < v("0.2.2")))
        #expect(AppVersion("latest") == nil)
        #expect(AppVersion("1..2") == nil)
    }

    private func json(tag: String = "v0.3.0", draft: Bool = false, prerelease: Bool = false,
                      assets: String) -> Data {
        """
        {"tag_name":"\(tag)","html_url":"https://github.com/o/arbor/releases/tag/\(tag)",
         "body":"Notes","draft":\(draft),"prerelease":\(prerelease),"assets":[\(assets)]}
        """.data(using: .utf8)!
    }

    private let dmg = #"{"name":"Arbor-0.3.0.dmg","size":9,"browser_download_url":"https://x/Arbor-0.3.0.dmg"}"#
    private let zip = #"{"name":"Arbor-0.3.0.zip","size":7,"browser_download_url":"https://x/Arbor-0.3.0.zip","digest":"sha256:ABCD"}"#

    @Test func parsesZipAsset() throws {
        let r = try #require(AppRelease.parse(githubJSON: json(assets: "\(dmg),\(zip)")))
        #expect(r.version == AppVersion("0.3.0"))
        #expect(r.archiveURL.lastPathComponent == "Arbor-0.3.0.zip")
        #expect(r.archiveSize == 7)
        #expect(r.archiveSHA256 == "abcd")
        #expect(r.notes == "Notes")
    }

    @Test func skipsUnusableReleases() {
        #expect(AppRelease.parse(githubJSON: json(assets: dmg)) == nil)
        #expect(AppRelease.parse(githubJSON: json(draft: true, assets: zip)) == nil)
        #expect(AppRelease.parse(githubJSON: json(prerelease: true, assets: zip)) == nil)
        #expect(AppRelease.parse(githubJSON: json(tag: "nightly", assets: zip)) == nil)
        #expect(AppRelease.parse(githubJSON: Data("{}".utf8)) == nil)
    }
}
