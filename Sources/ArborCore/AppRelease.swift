import Foundation

/// A dotted version number such as "0.2.10", compared part by part as integers
/// (so 0.2.10 is newer than 0.2.9). A leading "v" and any "-beta" style suffix are ignored.
public struct AppVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let parts: [Int]

    public init?(_ string: String) {
        var s = Substring(string.trimmingCharacters(in: .whitespaces))
        if s.first == "v" || s.first == "V" { s = s.dropFirst() }
        if let dash = s.firstIndex(where: { $0 == "-" || $0 == "+" }) { s = s[..<dash] }
        let nums = s.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard !nums.isEmpty, nums.allSatisfy({ $0 != nil }) else { return nil }
        // Trailing zeros don't change the version: 1.2 == 1.2.0.
        var p = nums.compactMap { $0 }
        while p.count > 1, p.last == 0 { p.removeLast() }
        parts = p
    }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        for i in 0..<max(a.parts.count, b.parts.count) {
            let x = i < a.parts.count ? a.parts[i] : 0
            let y = i < b.parts.count ? b.parts[i] : 0
            if x != y { return x < y }
        }
        return false
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }
}

/// The parts of a GitHub release (`GET /repos/{owner}/{repo}/releases/latest`) the updater uses.
public struct AppRelease: Sendable, Equatable {
    public var version: AppVersion
    public var tag: String
    public var notes: String
    public var pageURL: URL
    /// The zipped Arbor.app attached to the release.
    public var archiveURL: URL
    public var archiveSize: Int
    /// Lower-case hex SHA-256 of the archive, when GitHub reports one.
    public var archiveSHA256: String?

    /// Reads a release from the GitHub API's JSON. Drafts, prereleases and releases without a
    /// zipped app attached (an `Arbor…zip` asset) give nil.
    public static func parse(githubJSON data: Data) -> AppRelease? {
        guard let r = try? JSONDecoder().decode(GitHubRelease.self, from: data),
              !r.draft, !r.prerelease,
              let version = AppVersion(r.tag_name),
              let page = URL(string: r.html_url) else { return nil }
        let zips = r.assets.filter { $0.name.lowercased().hasSuffix(".zip") }
        guard let asset = zips.first(where: { $0.name.lowercased().hasPrefix("arbor") }) ?? zips.first,
              let url = URL(string: asset.browser_download_url) else { return nil }
        var sha: String?
        if let d = asset.digest, d.lowercased().hasPrefix("sha256:") { sha = String(d.dropFirst(7)).lowercased() }
        return AppRelease(version: version, tag: r.tag_name, notes: r.body ?? "", pageURL: page,
                          archiveURL: url, archiveSize: asset.size, archiveSHA256: sha)
    }

    private struct GitHubRelease: Decodable {
        var tag_name: String
        var html_url: String
        var body: String?
        var draft: Bool
        var prerelease: Bool
        var assets: [Asset]
        struct Asset: Decodable {
            var name: String
            var size: Int
            var browser_download_url: String
            var digest: String?
        }
    }
}
