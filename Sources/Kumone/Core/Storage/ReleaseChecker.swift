import Foundation

/// Looks up the latest GitHub release. iOS has no Sparkle, so Settings
/// offers a manual check that links to the release page for re-sideloading.
enum ReleaseChecker {
    struct Release {
        let version: String
        /// The release page (fallback download link).
        let url: URL
        /// Direct download URL of the iOS IPA asset, when present.
        let ipaURL: URL?
    }

    static let releasesPage = URL(string: "https://github.com/ili098/Melody/releases/latest")!

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    static func latest() async throws -> Release {
        if let release = try? await latestFromAPI() {
            return release
        }
        if let release = try? await latestFromRedirect() {
            return release
        }
        throw NSError(
            domain: "ReleaseChecker", code: -1,
            userInfo: [NSLocalizedDescriptionKey: String(localized: "检查更新失败，请检查网络后重试")])
    }

    private static func latestFromAPI() async throws -> Release {
        var request = URLRequest(
            url: URL(string: "https://api.github.com/repos/ili098/Melody/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Melody", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode == 404 {
            // No release published yet: report current version as latest
            // instead of surfacing a decoding failure.
            return Release(version: currentVersion, url: releasesPage, ipaURL: nil)
        }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = obj["tag_name"] as? String,
              let html = obj["html_url"] as? String, let url = URL(string: html)
        else { throw MusicAPIError.decoding("release") }
        let assets = obj["assets"] as? [[String: Any]] ?? []
        let ipa = assets.first { ($0["name"] as? String)?.lowercased().hasSuffix(".ipa") == true }
        let ipaURL = (ipa?["browser_download_url"] as? String).flatMap(URL.init)
        return Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag,
                       url: url, ipaURL: ipaURL)
    }

    /// Fallback when the GitHub API is unreachable or rate-limited:
    /// github.com/.../releases/latest redirects to .../releases/tag/vX.Y.Z.
    private static func latestFromRedirect() async throws -> Release {
        var request = URLRequest(url: releasesPage)
        request.setValue("Melody", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let finalURL = response.url,
              let tag = finalURL.pathComponents.last,
              tag.hasPrefix("v")
        else { throw MusicAPIError.decoding("release") }
        let version = String(tag.dropFirst())
        let ipaURL = URL(
            string: "https://github.com/ili098/Melody/releases/download/\(tag)/Melody-iOS-\(version).ipa")
        return Release(version: version, url: finalURL, ipaURL: ipaURL)
    }

    /// True when `remote` is newer than `local` (numeric dotted compare).
    static func isNewer(_ remote: String, than local: String) -> Bool {
        let a = remote.split(separator: ".").map { Int($0) ?? 0 }
        let b = local.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}
