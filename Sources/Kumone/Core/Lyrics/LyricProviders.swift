import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import CryptoKit
import KumoneCrypto

/// 某个平台解析出来的一份歌词（已解析成统一结构）。
struct ProviderLyric {
    let platform: LyricPlatform
    let format: LyricTextFormat
    let lyrics: ParsedLyrics
    let rawLRC: String
    /// 网易云原始响应留着做离线缓存；其它平台没有对应结构。
    let neteaseResponse: LyricResponse?
    /// 与基准比对后整体平移的秒数，0 表示没动。
    var timeShift: TimeInterval = 0
    /// 非平台来源的显示名（AMLL TTML）。
    var providerName: String? = nil

    var isVerbatim: Bool { format.isVerbatim }
}

/// 三个平台的歌词搜索 / 抓取。
///
/// 逻辑对齐 splayer-next：先搜索候选，用 `LyricMatching.pickBest` 挑同一首，
/// 再只请求这一条的歌词。QQ 的 QRC、酷狗的 KRC 都要解密后才能看到逐字时间。
enum LyricProviders {
    // MARK: - 网易云

    static func netease(track: Track) async -> ProviderLyric? {
        guard let response = try? await MusicAPI.lyric(id: track.id) else { return nil }
        let yrc = (response.yrc?.lyric ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let format: LyricTextFormat = yrc.isEmpty ? .lrc : .yrc
        let parsed = LyricsParser.parse(response)
        guard !parsed.lines.isEmpty || parsed.isInstrumental else { return nil }
        return ProviderLyric(
            platform: .netease,
            format: format,
            lyrics: parsed,
            rawLRC: response.lrc?.lyric ?? LyricsParser.lrcText(from: parsed.lines),
            neteaseResponse: response)
    }

    static func neteaseCandidates(keyword: String) async -> [LyricCandidate] {
        guard let result = try? await MusicAPI.search(keyword, type: .songs, limit: 25),
              let songs = result.songs else { return [] }
        return songs.map {
            LyricCandidate(
                platform: .netease,
                identifier: String($0.id),
                title: $0.name,
                artist: $0.artists.map(\.name).joined(separator: " / "),
                album: $0.album.name,
                durationMS: $0.durationMS)
        }
    }

    static func netease(identifier: String) async -> ProviderLyric? {
        guard let id = Int(identifier) else { return nil }
        guard let response = try? await MusicAPI.lyric(id: id) else { return nil }
        let yrc = (response.yrc?.lyric ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = LyricsParser.parse(response)
        guard !parsed.lines.isEmpty || parsed.isInstrumental else { return nil }
        return ProviderLyric(
            platform: .netease,
            format: yrc.isEmpty ? .lrc : .yrc,
            lyrics: parsed,
            rawLRC: response.lrc?.lyric ?? LyricsParser.lrcText(from: parsed.lines),
            neteaseResponse: response)
    }

    // MARK: - QQ 音乐

    private static let qqCommon: [String: Any] = [
        "ct": 11, "cv": 14_090_008, "v": 14_090_008,
        "chid": "10003505", "os_ver": "15", "phonetype": "24122RKC7C",
        "tmeAppID": "qqmusic", "nettype": "NETWORK_WIFI",
        "udid": "0", "OpenUDID": "0", "QIMEI36": "0", "uin": "0",
    ]

    static func qqCandidates(keyword: String) async -> [LyricCandidate] {
        let searchID = String(Int64.random(in: 1_000_000_000_000_000_000...9_000_000_000_000_000_000))
        let param: [String: Any] = [
            "search_id": searchID,
            "remoteplace": "search.android.keyboard",
            "query": keyword,
            "page_num": 1,
            "num_per_page": 25,
            "search_type": 0,
            "highlight": 0,
            "nqc_flag": 0,
            "page_id": 1,
            "grp": 1,
        ]
        let body: [String: Any] = [
            "comm": qqCommon,
            "request": [
                "module": "music.search.SearchCgiService",
                "method": "DoSearchForQQMusicLite",
                "param": param,
            ],
        ]
        guard let payload = try? JSONSerialization.data(withJSONObject: body),
              let json = await qqPost(payload, signed: true),
              let request = json["request"] as? [String: Any],
              (request["code"] as? Int) == 0,
              let data = request["data"] as? [String: Any],
              let bodyData = data["body"] as? [String: Any],
              let songs = bodyData["item_song"] as? [[String: Any]] else { return [] }

        return songs.compactMap { song in
            guard let id = song["id"] as? Int else { return nil }
            let title = (song["name"] as? String) ?? (song["title"] as? String) ?? ""
            let singers = (song["singer"] as? [[String: Any]])?
                .compactMap { $0["name"] as? String } ?? []
            let album = (song["album"] as? [String: Any])?["name"] as? String ?? ""
            let interval = song["interval"] as? Int ?? 0
            return LyricCandidate(
                platform: .qqmusic,
                identifier: String(id),
                title: title,
                artist: singers.joined(separator: " / "),
                album: album,
                durationMS: interval * 1000)
        }
    }

    static func qqLyric(identifier: String, title: String, artist: String, album: String, durationMS: Int) async -> ProviderLyric? {
        guard let id = Int(identifier) else { return nil }
        let param: [String: Any] = [
            "albumName": base64(album),
            "crypt": 1,
            "ct": 19,
            "cv": 2111,
            "interval": durationMS / 1000,
            "lrc_t": 0,
            "qrc": 1,
            "qrc_t": 0,
            "roma": 1,
            "roma_t": 0,
            "singerName": base64(artist),
            "songID": id,
            "songName": base64(title),
            "trans": 1,
            "trans_t": 0,
            "type": 0,
        ]
        let body: [String: Any] = [
            "comm": qqCommon,
            "request": [
                "module": "music.musichallSong.PlayLyricInfo",
                "method": "GetPlayLyricInfo",
                "param": param,
            ],
        ]
        guard let payload = try? JSONSerialization.data(withJSONObject: body),
              let json = await qqPost(payload, signed: false),
              let request = json["request"] as? [String: Any],
              (request["code"] as? Int) == 0,
              let data = request["data"] as? [String: Any],
              let lyricHex = data["lyric"] as? String,
              let decrypted = qqDecrypt(lyricHex) else { return nil }

        let format: LyricTextFormat = decrypted.contains("<QrcInfos")
            || decrypted.range(of: #"\]\(\d+"#, options: .regularExpression) != nil ? .qrc : .lrc
        let translation = (data["trans"] as? String).flatMap(qqDecrypt)
        let romaji = (data["roma"] as? String).flatMap(qqDecrypt)
        let parsed = LyricsParser.parse(
            format: format,
            content: decrypted,
            translation: translation,
            romaji: romaji)
        guard !parsed.lines.isEmpty else { return nil }
        return ProviderLyric(
            platform: .qqmusic,
            format: format,
            lyrics: parsed,
            rawLRC: LyricsParser.lrcText(from: parsed.lines),
            neteaseResponse: nil)
    }

    private static func qqPost(_ payload: Data, signed: Bool) async -> [String: Any]? {
        // 搜索必须走带 zzc 签名的 musics.fcg 网关；歌词接口留在 musicu.fcg。
        var urlString = signed
            ? "https://u.y.qq.com/cgi-bin/musics.fcg"
            : "https://u.y.qq.com/cgi-bin/musicu.fcg"
        if signed, let text = String(data: payload, encoding: .utf8) {
            urlString += "?sign=" + qqSign(text)
        }
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = payload
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://y.qq.com", forHTTPHeaderField: "Referer")
        request.setValue("QQMusic 14090008(android 15)", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// zzc 签名：SHA1(payload) 取固定位置拼前后缀，中间 20 字节与掩码异或后 base64。
    private static func qqSign(_ payload: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data(payload.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        let chars = Array(digest)
        let prefix = [23, 14, 6, 36, 16, 7, 19].map { String(chars[$0]) }.joined()
        let suffix = [16, 1, 32, 12, 19, 27, 8, 5].map { String(chars[$0]) }.joined()
        let mask: [UInt8] = [89, 39, 179, 150, 218, 82, 58, 252, 177, 52,
                             186, 123, 120, 64, 242, 133, 143, 161, 121, 179]
        var bytes: [UInt8] = []
        for index in 0..<20 {
            let start = digest.index(digest.startIndex, offsetBy: index * 2)
            let end = digest.index(start, offsetBy: 2)
            let value = UInt8(digest[start..<end], radix: 16) ?? 0
            bytes.append(value ^ mask[index])
        }
        let middle = Data(bytes).base64EncodedString()
            .filter { !"[/+=".contains($0) }
        return ("zzc" + prefix + middle + suffix).lowercased()
    }

    private static func base64(_ text: String) -> String {
        Data(text.utf8).base64EncodedString()
    }

    // MARK: - AMLL TTML

    private static let amllBase = "https://api.amll.dev/v1/lyrics"
    private static let amllUA = "Kumone (https://github.com/ili098/kumone)"

    /// AMLL TTML DB：先按网易云 id 精确取，没命中再按歌名搜索挑一条。
    /// TTML 的时间轴比平台逐字更细，而且带翻译/和声标记。
    static func ttml(track: Track) async -> ProviderLyric? {
        if let xml = await amllGet("ncmMusicId=\(track.id)") {
            return makeTTML(xml)
        }
        guard let id = await amllSearchID(track), let xml = await amllGet("id=\(id)") else {
            return nil
        }
        return makeTTML(xml)
    }

    private static func makeTTML(_ xml: String) -> ProviderLyric? {
        let parsed = LyricsParser.parse(format: .ttml, content: xml)
        guard !parsed.lines.isEmpty else { return nil }
        return ProviderLyric(
            platform: .netease,
            format: .ttml,
            lyrics: parsed,
            rawLRC: LyricsParser.lrcText(from: parsed.lines),
            neteaseResponse: nil,
            providerName: "AMLL TTML")
    }

    private static func amllGet(_ query: String) async -> String? {
        guard let url = URL(string: "\(amllBase)/get?\(query)") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue(amllUA, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let payload = json["data"] as? [String: Any],
              let lyrics = payload["lyrics"] as? String,
              !lyrics.isEmpty else { return nil }
        return lyrics
    }

    private static func amllSearchID(_ track: Track) async -> String? {
        let keyword = ([track.name] + track.artists.map(\.name)).joined(separator: " ")
        guard !keyword.isEmpty,
              let encoded = keyword.addingPercentEncoding(withAllowedCharacters: queryAllowed),
              let url = URL(string: "\(amllBase)/search?q=\(encoded)&pageSize=50") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue(amllUA, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let payload = json["data"] as? [String: Any],
              let items = payload["items"] as? [[String: Any]] else { return nil }

        var candidates: [LyricCandidate] = []
        for item in items {
            guard let identifier = (item["id"] as? Int).map({ String($0) })
                ?? (item["id"] as? NSNumber).map({ $0.stringValue }) else { continue }
            let names = (item["musicNames"] as? [String]) ?? []
            let artist = ((item["artistNames"] as? [String]) ?? []).joined(separator: " / ")
            let album = (item["albumNames"] as? [String])?.first ?? ""
            for name in (names.isEmpty ? [track.name] : names) {
                candidates.append(LyricCandidate(
                    platform: .netease,
                    identifier: identifier,
                    title: name,
                    artist: artist,
                    album: album,
                    durationMS: 0))
            }
        }
        return LyricMatching.pickBest(candidates, for: track)?.identifier
    }

    private static func qqDecrypt(_ hex: String) -> String? {
        guard let data = hexData(hex), data.count >= 8, data.count % 8 == 0 else { return nil }
        var bytes = [UInt8](data)
        let key = Array("!@#)(*$%123ZXC!@!@#)(NHL".utf8)
        guard key.count == 24 else { return nil }
        bytes.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            key.withUnsafeBufferPointer { keyBuffer in
                kumone_qq_des_decrypt(base, buffer.count, keyBuffer.baseAddress)
            }
        }
        return inflateToString(bytes)
    }

    private static func hexData(_ hex: String) -> Data? {
        let characters = Array(hex)
        guard characters.count % 2 == 0 else { return nil }
        var data = Data(capacity: characters.count / 2)
        var index = 0
        while index < characters.count {
            guard let byte = UInt8(String(characters[index...index + 1]), radix: 16) else { return nil }
            data.append(byte)
            index += 2
        }
        return data
    }

    private static func inflateToString(_ bytes: [UInt8]) -> String? {
        guard !bytes.isEmpty else { return nil }
        var output: UnsafeMutablePointer<UInt8>?
        var length = 0
        let status = bytes.withUnsafeBufferPointer { buffer in
            kumone_zlib_inflate(buffer.baseAddress, buffer.count, &output, &length)
        }
        guard status == 0, let output else { return nil }
        defer { free(output) }
        return String(data: Data(bytes: output, count: length), encoding: .utf8)
    }

    // MARK: - 酷狗

    /// 查询参数用的转义：`urlQueryAllowed` 不转义 `&` `+` `=`，歌名里带这些
    /// 字符会把参数拆坏。
    private static let queryAllowed: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "&+=")
        return set
    }()

    static func kugouCandidates(keyword: String) async -> [LyricCandidate] {
        guard let encoded = keyword.addingPercentEncoding(withAllowedCharacters: queryAllowed),
              let url = URL(string: "https://songsearch.kugou.com/song_search_v2?format=json&keyword=\(encoded)&page=1&pagesize=25&showtype=1") else { return [] }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let payload = json["data"] as? [String: Any],
              let lists = payload["lists"] as? [[String: Any]] else { return [] }

        return lists.compactMap { song in
            guard let hash = song["FileHash"] as? String, !hash.isEmpty else { return nil }
            let title = (song["SongName"] as? String) ?? (song["OriSongName"] as? String) ?? ""
            let singer = (song["SingerName"] as? String) ?? ""
            let album = (song["AlbumName"] as? String) ?? ""
            let seconds = song["Duration"] as? Int ?? 0
            return LyricCandidate(
                platform: .kugou,
                identifier: hash.lowercased(),
                title: title,
                artist: singer,
                album: album,
                durationMS: seconds * 1000)
        }
    }

    static func kugouLyric(identifier: String, title: String, durationMS: Int) async -> ProviderLyric? {
        guard let keyword = title.addingPercentEncoding(withAllowedCharacters: queryAllowed),
              let searchURL = URL(string: "https://lyrics.kugou.com/search?ver=1&man=yes&client=pc&lrctxt=1&keyword=\(keyword)&hash=\(identifier)&timelength=\(durationMS)") else { return nil }
        var search = URLRequest(url: searchURL)
        search.timeoutInterval = 8
        search.setValue("expand_search_manager.cpp:852736169:451", forHTTPHeaderField: "KG-THash")
        search.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        guard let (searchData, _) = try? await URLSession.shared.data(for: search),
              let searchJSON = (try? JSONSerialization.jsonObject(with: searchData)) as? [String: Any],
              let candidates = searchJSON["candidates"] as? [[String: Any]],
              let candidate = candidates.first,
              let lyricID = candidate["id"] as? String,
              let accessKey = candidate["accesskey"] as? String else { return nil }

        let wantsKRC = (candidate["krctype"] as? Int) == 1 && (candidate["contenttype"] as? Int) != 1
        let fmt = wantsKRC ? "krc" : "lrc"
        guard let downloadURL = URL(string: "https://lyrics.kugou.com/download?ver=1&client=pc&charset=utf8&id=\(lyricID)&accesskey=\(accessKey)&fmt=\(fmt)") else { return nil }
        var download = URLRequest(url: downloadURL)
        download.timeoutInterval = 8
        download.setValue("expand_search_manager.cpp:852736169:451", forHTTPHeaderField: "KG-THash")
        download.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        guard let (downloadData, _) = try? await URLSession.shared.data(for: download),
              let downloadJSON = (try? JSONSerialization.jsonObject(with: downloadData)) as? [String: Any],
              let content = downloadJSON["content"] as? String else { return nil }

        let actualFormat = (downloadJSON["fmt"] as? String) == "krc" ? LyricTextFormat.krc : .lrc
        let text: String?
        if actualFormat == .krc {
            text = krcDecrypt(content)
        } else {
            text = Data(base64Encoded: content, options: .ignoreUnknownCharacters)
                .flatMap { String(data: $0, encoding: .utf8) }
        }
        guard let text else { return nil }
        let parsed = LyricsParser.parse(format: actualFormat, content: text)
        guard !parsed.lines.isEmpty else { return nil }
        return ProviderLyric(
            platform: .kugou,
            format: actualFormat,
            lyrics: parsed,
            rawLRC: LyricsParser.lrcText(from: parsed.lines),
            neteaseResponse: nil)
    }

    /// 酷狗 KRC：base64 去掉头 4 字节，与 16 字节固定 key 循环异或，再 zlib。
    private static func krcDecrypt(_ content: String) -> String? {
        guard let data = Data(base64Encoded: content, options: .ignoreUnknownCharacters),
              data.count > 4 else { return nil }
        var bytes = [UInt8](data.dropFirst(4))
        let key: [UInt8] = [0x40, 0x47, 0x61, 0x77, 0x5e, 0x32, 0x74, 0x47,
                            0x51, 0x36, 0x31, 0x2d, 0xce, 0xd2, 0x6e, 0x69]
        for index in bytes.indices {
            bytes[index] ^= key[index % 16]
        }
        return inflateToString(bytes)
    }
}
