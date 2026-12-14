import AVFoundation
import Foundation

/// 导出已下载歌曲时写进文件的元数据：歌名、歌手、专辑、封面、歌词。
///
/// 歌词优先用逐字歌词（YRC）转成带时间戳的增强 LRC，没有逐字就用普通
/// LRC；写进的是播放器通用的歌词标签。格式按容器分三种：
/// MP3 写 ID3v2.4、FLAC 写 Vorbis comment + PICTURE、m4a 走 AVFoundation
/// 的元数据通道。任何一步失败都保留原文件，不让导出失败。
enum ExportTagger {
    struct Metadata {
        var title: String
        var artist: String
        var album: String
        var artwork: Data?
        var lyrics: String?
    }

    /// 给刚复制出来的导出文件补元数据；失败时原样返回。
    static func tag(_ url: URL, track: Track, scope: String) async -> URL {
        var metadata = Metadata(title: track.name, artist: track.artistNames,
                                album: track.album.name, artwork: nil, lyrics: nil)
        // 侧车在下载完成时就按「播放同一套匹配器」存好了，直接内嵌即可。
        // 只有侧车缺失（旧下载）才现解析一次兜底。
        if let response = await OfflineMetadataStore.shared.lyrics(trackID: track.id, scope: scope) {
            metadata.lyrics = lyricsText(response)
        } else if let resolved = await resolveForExport(track),
                  let text = enhancedLRC(from: resolved.lyrics) {
            metadata.lyrics = text
        }
        if let picture = track.album.picUrl.flatMap(URL.init(string:)) {
            metadata.artwork = await OfflineMetadataStore.shared.artwork(url: picture, scope: scope)
        }

        switch url.pathExtension.lowercased() {
        case "mp3":
            try? writeID3(to: url, metadata)
            return url
        case "flac":
            try? writeFLAC(to: url, metadata)
            return url
        case "m4a", "mp4", "aac", "alac":
            return await writeM4A(at: url, metadata)
        default:
            return url
        }
    }

    // MARK: - 歌词

    /// 逐字优先：YRC 的 `[start,dur](start,dur,0)字…` 转成增强 LRC 的
    /// `[mm:ss.xx]<mm:ss.xx>字…`，不支持逐字的播放器仍能按行显示。
    static func lyricsText(_ response: LyricResponse) -> String? {
        if let yrc = response.yrc?.lyric, !yrc.isEmpty, let converted = enhancedLRC(fromYRC: yrc) {
            return converted
        }
        if let lrc = response.lrc?.lyric, !lrc.isEmpty { return lrc }
        return nil
    }

    /// 用播放器同一套匹配器现解析一份，带硬超时。
    ///
    /// 导出是用户主动操作，不能因为某个平台挂死卡住整轮分享：12 秒没结果
    /// 就放弃，由调用方退回下载时保存的侧车。
    private static func resolveForExport(_ track: Track) async -> ResolvedLyric? {
        await withTaskGroup(of: ResolvedLyric?.self) { group in
            group.addTask {
                await LyricResolver.shared.resolve(
                    track: track, options: SettingsManager.shared.lyricMatchOptions)
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(12))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// 已解析歌词 → 增强 LRC：有逐字就写词级 `<mm:ss.xx>`，没有就整行；
    /// 两种都保留 `[mm:ss.xx]` 行头，不认逐字的播放器仍能按行滚动。
    static func enhancedLRC(from parsed: ParsedLyrics) -> String? {
        var rows: [String] = []
        rows.reserveCapacity(parsed.lines.count)
        for line in parsed.lines {
            let text: String
            if let words = line.words, words.count > 1 {
                var buffer = ""
                for word in words where !word.text.isEmpty {
                    buffer += "<\(timestamp(word.start))>\(word.text)"
                }
                text = buffer.isEmpty ? line.text : buffer
            } else {
                text = line.text
            }
            guard !text.isEmpty else { continue }
            rows.append("[\(timestamp(line.time))]\(text)")
        }
        return rows.isEmpty ? nil : rows.joined(separator: "\n")
    }

    static func enhancedLRC(fromYRC yrc: String) -> String? {
        var lines: [String] = []
        for raw in yrc.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { continue }
            let head = line[line.index(after: line.startIndex)..<close]
            let parts = head.split(separator: ",")
            guard let start = parts.first.flatMap({ Double($0) }) else { continue }
            var text = ""
            var rest = line[line.index(after: close)...]
            while let open = rest.firstIndex(of: "("), let end = rest[open...].firstIndex(of: ")") {
                let inner = rest[rest.index(after: open)..<end]
                let stamp = inner.split(separator: ",").first.flatMap { Double($0) }
                let after = rest[rest.index(after: end)...]
                let next = after.firstIndex(of: "(") ?? after.endIndex
                let word = after[..<next]
                if let stamp, !word.isEmpty {
                    // YRC 的时间单位是毫秒，增强 LRC 的 `<mm:ss.xx>` 是秒。
                    // 以前直接把毫秒塞进 timestamp，整首歌的歌词都写成了
                    // 两三百分钟以后：本地播放器点歌词就 seek 到曲尾之外，
                    // 表现成「点一下歌词直接切下一首」。
                    text += "<\(timestamp(stamp / 1000))>\(word)"
                } else {
                    text += word
                }
                rest = after[next...]
            }
            // 没有逐字片段时退回整行文本（YRC 里偶尔只有行时间）。
            if text.isEmpty {
                text = line[line.index(after: close)...].replacingOccurrences(of: #"\(\d+,\d+,\d+\)"#,
                                                                             with: "", options: .regularExpression)
            }
            lines.append("[\(timestamp(start / 1000))]\(text)")
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private static func timestamp(_ seconds: Double) -> String {
        let total = max(0, seconds)
        let minutes = Int(total) / 60
        let rest = total - Double(minutes * 60)
        return String(format: "%02d:%05.2f", minutes, rest)
    }

    // MARK: - MP3 (ID3v2.4)

    private static func writeID3(to url: URL, _ metadata: Metadata) throws {
        var audio = try Data(contentsOf: url)
        if audio.count > 10, String(data: audio.prefix(3), encoding: .ascii) == "ID3" {
            let size = syncSafe(audio[audio.startIndex + 6..<audio.startIndex + 10])
            let total = 10 + size + (audio[audio.startIndex + 5] & 0x10 != 0 ? 10 : 0)
            if total <= audio.count { audio = audio.subdata(in: total..<audio.count) }
        }

        var frames = Data()
        func text(_ id: String, _ value: String) {
            guard !value.isEmpty else { return }
            var body = Data([3])                      // UTF-8
            body.append(Data(value.utf8))
            frames.append(frame(id, body))
        }
        text("TIT2", metadata.title)
        text("TPE1", metadata.artist)
        text("TALB", metadata.album)
        if let lyrics = metadata.lyrics, !lyrics.isEmpty {
            var body = Data([3])
            body.append(contentsOf: Array("und".utf8))
            body.append(0)                             // 空描述
            body.append(Data(lyrics.utf8))
            frames.append(frame("USLT", body))
        }
        if let artwork = metadata.artwork, let mime = imageMime(artwork) {
            var body = Data([3])
            body.append(Data(mime.utf8))
            body.append(0)
            body.append(3)                             // 正面封面
            body.append(0)                             // 空描述
            body.append(artwork)
            frames.append(frame("APIC", body))
        }

        var header = Data("ID3".utf8)
        header.append(contentsOf: [4, 0, 0])
        header.append(contentsOf: syncSafeBytes(frames.count))
        try (header + frames + audio).write(to: url, options: .atomic)
    }

    private static func frame(_ id: String, _ body: Data) -> Data {
        var frame = Data(id.utf8)
        frame.append(contentsOf: syncSafeBytes(body.count))
        frame.append(contentsOf: [0, 0])
        frame.append(body)
        return frame
    }

    private static func syncSafeBytes(_ value: Int) -> [UInt8] {
        let v = max(0, value)
        return [UInt8((v >> 21) & 0x7F), UInt8((v >> 14) & 0x7F),
                UInt8((v >> 7) & 0x7F), UInt8(v & 0x7F)]
    }

    private static func syncSafe(_ slice: Data.SubSequence) -> Int {
        slice.reduce(0) { ($0 << 7) | Int($1 & 0x7F) }
    }

    // MARK: - FLAC (Vorbis comment + PICTURE)

    private static func writeFLAC(to url: URL, _ metadata: Metadata) throws {
        let data = try Data(contentsOf: url)
        guard data.count > 8, String(data: data.prefix(4), encoding: .ascii) == "fLaC" else { return }

        var blocks: [(type: UInt8, body: Data)] = []
        var offset = 4
        while offset + 4 <= data.count {
            let header = data[offset]
            let last = header & 0x80 != 0
            let type = header & 0x7F
            let length = (Int(data[offset + 1]) << 16) | (Int(data[offset + 2]) << 8) | Int(data[offset + 3])
            let start = offset + 4
            guard start + length <= data.count else { return }
            if type != 4 && type != 6 {
                blocks.append((type, data.subdata(in: start..<(start + length))))
            }
            offset = start + length
            if last { break }
        }
        guard !blocks.isEmpty, blocks[0].type == 0 else { return }
        let audio = data.subdata(in: offset..<data.count)

        if !metadata.title.isEmpty || !metadata.artist.isEmpty || metadata.lyrics?.isEmpty == false {
            var comment = Data()
            let vendor = Data("Kumone".utf8)
            comment.append(littleEndian(UInt32(vendor.count)))
            comment.append(vendor)
            var fields: [String] = []
            if !metadata.title.isEmpty { fields.append("TITLE=\(metadata.title)") }
            if !metadata.artist.isEmpty { fields.append("ARTIST=\(metadata.artist)") }
            if !metadata.album.isEmpty { fields.append("ALBUM=\(metadata.album)") }
            if let lyrics = metadata.lyrics, !lyrics.isEmpty { fields.append("LYRICS=\(lyrics)") }
            comment.append(littleEndian(UInt32(fields.count)))
            for field in fields {
                let bytes = Data(field.utf8)
                comment.append(littleEndian(UInt32(bytes.count)))
                comment.append(bytes)
            }
            blocks.append((4, comment))
        }
        if let artwork = metadata.artwork, let mime = imageMime(artwork) {
            var picture = Data()
            picture.append(bigEndian(UInt32(3)))
            let mimeData = Data(mime.utf8)
            picture.append(bigEndian(UInt32(mimeData.count)))
            picture.append(mimeData)
            picture.append(bigEndian(UInt32(0)))       // 空描述
            picture.append(bigEndian(UInt32(0)))       // 宽高未知
            picture.append(bigEndian(UInt32(0)))
            picture.append(bigEndian(UInt32(0)))
            picture.append(bigEndian(UInt32(0)))
            picture.append(bigEndian(UInt32(artwork.count)))
            picture.append(artwork)
            blocks.append((6, picture))
        }

        var output = Data("fLaC".utf8)
        for (index, block) in blocks.enumerated() {
            let isLast = index == blocks.count - 1
            let type = block.type | (isLast ? 0x80 : 0)
            output.append(type)
            let count = block.body.count
            output.append(contentsOf: [UInt8((count >> 16) & 0xFF), UInt8((count >> 8) & 0xFF), UInt8(count & 0xFF)])
            output.append(block.body)
        }
        output.append(audio)
        try output.write(to: url, options: .atomic)
    }

    private static func littleEndian(_ value: UInt32) -> Data {
        Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)])
    }

    private static func bigEndian(_ value: UInt32) -> Data {
        Data([UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)])
    }

    // MARK: - M4A

    private static func writeM4A(at url: URL, _ metadata: Metadata) async -> URL {
        let asset = AVURLAsset(url: url)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else { return url }
        var items: [AVMetadataItem] = []
        func item(_ key: AVMetadataKey, _ value: Any) {
            let entry = AVMutableMetadataItem()
            entry.keySpace = .common
            entry.key = key as NSString
            entry.value = value as? NSCopying & NSObjectProtocol
            items.append(entry)
        }
        item(.commonKeyTitle, metadata.title)
        item(.commonKeyArtist, metadata.artist)
        item(.commonKeyAlbumName, metadata.album)
        if let artwork = metadata.artwork {
            item(.commonKeyArtwork, artwork)
        }
        if let lyrics = metadata.lyrics, !lyrics.isEmpty {
            let entry = AVMutableMetadataItem()
            entry.identifier = .iTunesMetadataLyrics
            entry.value = lyrics as NSString
            items.append(entry)
        }
        session.metadata = items

        let output = url.deletingLastPathComponent()
            .appendingPathComponent("tagged-\(UUID().uuidString).\(url.pathExtension)")
        do {
            try await session.export(to: output, as: .m4a)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: output)
            return url
        } catch {
            try? FileManager.default.removeItem(at: output)
            return url
        }
    }

    // MARK: - Helpers

    private static func imageMime(_ data: Data) -> String? {
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        return nil
    }
}
