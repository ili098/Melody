import Foundation

/// 用 LX 直链构造离线下载资源。
///
/// 下载和播放必须走同一条音源链，否则就会出现「能听不能下」或者
/// 「下载提示要 VIP」——会员歌的官方下载接口本来就不给地址，而脚本能给。
enum LxDownloadResource {
    static func make(
        track: Track, level: String, accountScope: String
    ) async -> OfflineAudioResource? {
        // 云盘歌留在官方：那是用户自己上传的文件，脚本本来也拿不到。
        guard !track.isCloud else { return nil }
        guard let lx = await LxPlaybackService.shared.resolveURL(
            for: track, quality: LxPlaybackService.lxQuality(from: level)
        ) else { return nil }

        // 没有大小就画不出进度，也校验不了完整性；宁可回退官方。
        guard let byteCount = await contentLength(of: lx.url), byteCount > 0 else { return nil }
        let duration = track.duration
        guard duration > 0 else { return nil }

        let identity = OfflineAudioIdentity(
            accountScope: accountScope,
            trackID: track.id,
            source: "lx:\(lx.scriptName)",
            quality: LxPlaybackService.audioQuality(from: lx.quality).rawValue,
            format: audioFormat(for: lx.url, quality: lx.quality),
            // LX 不给 MD5；校验器会跳过逐字节比对，改成整首解码校验。
            contentMD5: "")
        let descriptor = OfflineAudioDescriptor(
            identity: identity, byteCount: byteCount, duration: duration)
        guard (try? descriptor.validate()) != nil else { return nil }
        return OfflineAudioResource(descriptor: descriptor, url: lx.url)
    }

    /// HEAD 拿文件大小。部分 CDN 对 HEAD 返回 403，对带 Range 的 GET 才
    /// 放行，所以两种都试；206 的总大小在 Content-Range 里。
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
