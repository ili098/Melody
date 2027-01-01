import Foundation

///
enum LxDownloadResource {
    static func make(
        track: Track, level: String, accountScope: String
    ) async -> OfflineAudioResource? {
        guard !track.isCloud else { return nil }
        guard let lx = await LxPlaybackService.shared.resolveURL(
            for: track, quality: LxPlaybackService.lxQuality(from: level)
        ) else { return nil }

        guard let byteCount = await contentLength(of: lx.url), byteCount > 0 else { return nil }
        let duration = track.duration
        guard duration > 0 else { return nil }

        let identity = OfflineAudioIdentity(
            accountScope: accountScope,
            trackID: track.id,
            source: "lx:\(lx.scriptName)",
            quality: LxPlaybackService.audioQuality(from: lx.quality).rawValue,
            format: audioFormat(for: lx.url, quality: lx.quality),
            contentMD5: "")
        let descriptor = OfflineAudioDescriptor(
            identity: identity, byteCount: byteCount, duration: duration)
        guard (try? descriptor.validate()) != nil else { return nil }
        return OfflineAudioResource(descriptor: descriptor, url: lx.url)
    }

    private static func contentLength(of url: URL) async -> Int64? {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 8
        request.setValue("bytes=0-1", forHTTPHeaderField: "Range")

        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        if let range = http.value(forHTTPHeaderField: "Content-Range"),
           let total = range.split(separator: "/").last,
           let bytes = Int64(total), bytes > 0 {
            return bytes
        }
        if let length = http.value(forHTTPHeaderField: "Content-Length"),
           let bytes = Int64(length), bytes > 0 {
            return bytes
        }
        return nil
    }

    private static func audioFormat(for url: URL, quality: String) -> OfflineAudioFormat {
        switch url.pathExtension.lowercased() {
        case "flac": return .flac
        case "m4a", "mp4", "aac": return .m4a
        case "mp3": return .mp3
        default:
            return quality.contains("flac") ? .flac : .mp3
        }
    }
}
