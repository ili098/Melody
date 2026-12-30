import Foundation

// MARK: - 公开目录模型

struct AMSong: Hashable, Identifiable {
    let id: String
    let name: String
    let artistName: String
    let albumName: String
    let artworkURL: String?
    let durationMS: Int
    let previewURL: String?
    var albumID: String?
    var artistID: String?

    var artistNames: [String] {
        artistName.components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

struct AMArtist: Hashable, Identifiable {
    let id: String
    let name: String
    let artworkURL: String?
}

struct AMAlbum: Hashable, Identifiable {
    let id: String
    let name: String
    let artistName: String
    let artworkURL: String?
    let trackCount: Int
    let releaseDate: String?
}

// MARK: - Apple Music 公开目录（amp-api）+ 聆澜播放解析

/// Apple Music 公开目录接口（amp-api.music.apple.com），令牌从 music.apple.com
/// 网页主脚本里抓 AMPWebPlay JWT，和 AppleMusicLyrics 用的是同一套口令。
/// 这里不依赖 UIKit，iOS / macOS 共用。
enum AppleMusicCatalog {
    static let storefront = "cn"
    static let language = "zh-Hans-CN"

    private static let apiBase = "https://amp-api.music.apple.com"
    private static let webBase = "https://music.apple.com"
    private static let userAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/126.0 Safari/537.36"

    private static let queryAllowed: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "&+=")
        return set
    }()

    // MARK: 曲目 ID 约定

    /// Apple Music 曲目在 Kumone 里用负数 ID（`-Int(amID)`）表示，和网易云
    /// 的正数 ID 永远不会撞；播放 / 导航都靠这个约定分流。
    static func isAppleMusicTrackID(_ id: Int) -> Bool { id < 0 }

    static func trackID(fromAppleID id: String) -> Int? {
        guard let value = Int(id) else { return nil }
        return -value
    }

    static func appleID(fromTrackID id: Int) -> String? {
        guard id < 0 else { return nil }
        return String(-id)
    }

    // MARK: 搜索

    static func searchSongs(_ term: String, limit: Int = 25) async -> [AMSong] {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let items = await search(trimmed, type: "songs", limit: min(max(limit, 1), 25))
        let songs = items.compactMap { decodeSong($0) }
        return await enrich(songs)
    }

    static func searchArtists(_ term: String, limit: Int = 25) async -> [AMArtist] {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return await search(trimmed, type: "artists", limit: min(max(limit, 1), 25))
            .compactMap { decodeArtist($0) }
    }

    static func searchAlbums(_ term: String, limit: Int = 25) async -> [AMAlbum] {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return await search(trimmed, type: "albums", limit: min(max(limit, 1), 25))
            .compactMap { decodeAlbum($0) }
    }

    private static func search(_ term: String, type: String, limit: Int) async -> [[String: Any]] {
        guard let encoded = term.addingPercentEncoding(withAllowedCharacters: queryAllowed),
              let url = URL(string:
                  "\(apiBase)/v1/catalog/\(storefront)/search"
                  + "?term=\(encoded)&types=\(type)&limit=\(limit)&l=\(language)")
        else { return [] }
        guard let data = await getJSON(url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [String: Any],
              let group = results[type] as? [String: Any],
              let items = group["data"] as? [[String: Any]]
        else { return [] }
        return items
    }

    // MARK: 专辑 / 歌手详情

    static func album(id: String) async -> (AMAlbum, [AMSong])? {
        guard let encoded = id.addingPercentEncoding(withAllowedCharacters: queryAllowed),
              let url = URL(string:
                  "\(apiBase)/v1/catalog/\(storefront)/albums/\(encoded)" + "?include=tracks&l=\(language)")
        else { return nil }
        guard let data = await getJSON(url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (json["data"] as? [[String: Any]])?.first,
              let album = decodeAlbum(first)
        else { return nil }
        let relationship = (json["relationships"] as? [String: Any])?["tracks"] as? [String: Any]
        let trackItems = relationship?["data"] as? [[String: Any]] ?? []
        var songs = trackItems.compactMap { decodeSong($0) }
        songs = songs.map { song in
            var copy = song
            copy.albumID = album.id
            copy.albumName = copy.albumName.isEmpty ? album.name : copy.albumName
            return copy
        }
        songs = await enrich(songs)
        return (album, songs)
    }

    static func artist(id: String) async -> (AMArtist, [AMSong], [AMAlbum])? {
        guard let encoded = id.addingPercentEncoding(withAllowedCharacters: queryAllowed) else { return nil }
        guard let baseURL = URL(string: "\(apiBase)/v1/catalog/\(storefront)/artists/\(encoded)?l=\(language)"),
              let data = await getJSON(baseURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (json["data"] as? [[String: Any]])?.first,
              let artist = decodeArtist(first)
        else { return nil }

        async let songsRequest = artistSongs(id: artist.id, artistID: artist.id)
        async let albumsRequest = artistAlbums(id: artist.id)
        let songs = await songsRequest
        let albums = await albumsRequest
        return (artist, songs, albums)
    }

    private static func artistSongs(id: String, artistID: String) async -> [AMSong] {
        guard let encoded = id.addingPercentEncoding(withAllowedCharacters: queryAllowed),
              let url = URL(string:
                  "\(apiBase)/v1/catalog/\(storefront)/artists/\(encoded)/songs"
                  + "?limit=50&l=\(language)"),
              let data = await getJSON(url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["data"] as? [[String: Any]]
        else { return [] }
        let songs = items.compactMap { decodeSong($0) }.map { song -> AMSong in
            var copy = song
            copy.artistID = artistID
            return copy
        }
        return await enrich(songs)
    }

    private static func artistAlbums(id: String) async -> [AMAlbum] {
        guard let encoded = id.addingPercentEncoding(withAllowedCharacters: queryAllowed),
              let url = URL(string:
                  "\(apiBase)/v1/catalog/\(storefront)/artists/\(encoded)/albums"
                  + "?limit=30&l=\(language)"),
              let data = await getJSON(url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["data"] as? [[String: Any]]
        else { return [] }
        return items.compactMap { decodeAlbum($0) }
    }

    /// 批量补齐歌曲的专辑 / 歌手关联 ID（搜索接口本身不返回 relationships）。
    private static func enrich(_ songs: [AMSong]) async -> [AMSong] {
        let missing = songs.filter { $0.albumID == nil || $0.artistID == nil }
        guard !missing.isEmpty else { return songs }
        let ids = missing.map(\.id).joined(separator: ",")
        guard let encoded = ids.addingPercentEncoding(withAllowedCharacters: queryAllowed),
              let url = URL(string:
                  "\(apiBase)/v1/catalog/\(storefront)/songs?ids=\(encoded)"
                  + "&include=albums,artists&l=\(language)")
        else { return songs }
        guard let data = await getJSON(url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["data"] as? [[String: Any]]
        else { return songs }
        var albumBySong: [String: String] = [:]
        var artistBySong: [String: String] = [:]
        for item in items {
            guard let id = item["id"] as? String else { continue }
            let relationships = item["relationships"] as? [String: Any]
            if let albums = (relationships?["albums"] as? [String: Any])?["data"] as? [[String: Any]],
               let albumID = albums.first?["id"] as? String {
                albumBySong[id] = albumID
            }
            if let artists = (relationships?["artists"] as? [String: Any])?["data"] as? [[String: Any]],
               let artistID = artists.first?["id"] as? String {
                artistBySong[id] = artistID
            }
        }
        return songs.map { song in
            var copy = song
            if copy.albumID == nil { copy.albumID = albumBySong[song.id] }
            if copy.artistID == nil { copy.artistID = artistBySong[song.id] }
            return copy
        }
    }

    // MARK: 解码

    private static func decodeSong(_ item: [String: Any]) -> AMSong? {
        guard let id = item["id"] as? String,
              let attributes = item["attributes"] as? [String: Any]
        else { return nil }
        return AMSong(
            id: id,
            name: attributes["name"] as? String ?? "",
            artistName: attributes["artistName"] as? String ?? "",
            albumName: attributes["albumName"] as? String ?? "",
            artworkURL: artworkURL(attributes["artwork"] as? [String: Any], size: 600),
            durationMS: attributes["durationInMillis"] as? Int ?? 0,
            previewURL: previewURL(attributes["previews"]),
            albumID: nil,
            artistID: nil)
    }

    private static func decodeArtist(_ item: [String: Any]) -> AMArtist? {
        guard let id = item["id"] as? String,
              let attributes = item["attributes"] as? [String: Any]
        else { return nil }
        return AMArtist(
            id: id,
            name: attributes["name"] as? String ?? "",
            artworkURL: artworkURL(attributes["artwork"] as? [String: Any], size: 600))
    }

    private static func decodeAlbum(_ item: [String: Any]) -> AMAlbum? {
        guard let id = item["id"] as? String,
              let attributes = item["attributes"] as? [String: Any]
        else { return nil }
        return AMAlbum(
            id: id,
            name: attributes["name"] as? String ?? "",
            artistName: attributes["artistName"] as? String ?? "",
            artworkURL: artworkURL(attributes["artwork"] as? [String: Any], size: 600),
            trackCount: attributes["trackCount"] as? Int ?? 0,
            releaseDate: attributes["releaseDate"] as? String)
    }

    private static func artworkURL(_ artwork: [String: Any]?, size: Int) -> String? {
        guard let template = artwork?["url"] as? String else { return nil }
        return template
            .replacingOccurrences(of: "{w}", with: "\(size)")
            .replacingOccurrences(of: "{h}", with: "\(size)")
    }

    private static func previewURL(_ previews: Any?) -> String? {
        guard let list = previews as? [[String: Any]] else { return nil }
        return list.first?["url"] as? String
    }

    // MARK: 转换到 Kumone 模型

    static func track(from song: AMSong) -> Track? {
        guard let id = trackID(fromAppleID: song.id) else { return nil }
        let names = song.artistNames
        var artists: [ArtistRef] = []
        let artistInt: Int? = song.artistID.flatMap { Int($0) }.map { -$0 }
        if names.isEmpty {
            artists = [ArtistRef(id: artistInt ?? 0, name: song.artistName)]
        } else {
            for (index, name) in names.enumerated() {
                artists.append(ArtistRef(id: index == 0 ? (artistInt ?? 0) : 0, name: name))
            }
        }
        let albumInt: Int? = song.albumID.flatMap { Int($0) }.map { -$0 }
        return Track(
            id: id,
            name: song.name,
            artists: artists,
            album: AlbumRef(id: albumInt ?? 0, name: song.albumName, picUrl: song.artworkURL),
            durationMS: song.durationMS,
            alias: [],
            transNames: [],
            fee: 0,
            mvID: 0,
            trackNo: 0,
            disc: nil,
            noCopyright: false,
            isCloud: false,
            embeddedPrivilege: nil,
            programID: nil,
            radioID: nil)
    }

    static func albumSummary(from album: AMAlbum) -> AlbumSummary? {
        guard let intID = Int(album.id) else { return nil }
        return AlbumSummary(
            id: -intID,
            name: album.name,
            picUrl: album.artworkURL,
            artistName: album.artistName,
            publishTime: 0,
            size: album.trackCount,
            subType: nil,
            alias: [])
    }

    static func artistSummary(from artist: AMArtist) -> ArtistSummary? {
        guard let intID = Int(artist.id) else { return nil }
        return ArtistSummary(
            id: -intID,
            name: artist.name,
            picUrl: artist.artworkURL,
            albumSize: 0,
            musicSize: 0,
            briefDesc: nil,
            alias: [],
            followed: false)
    }

    // MARK: 播放（聆澜 Apple Music 音源插件）

    /// 插件配置：导入的是聆澜 Apple Music 音源文件，卡密与 origin 存在设置里。
    static func playbackURL(songID: String, card: String, apiOrigin: String) async -> URL? {
        guard !card.isEmpty else { return nil }
        let base = apiOrigin.isEmpty ? AppleMusicEndpoint.defaultAPIOrigin : apiOrigin
        let qualities = ["hires", "flac", "320k", "128k"]
        for quality in qualities {
            guard var components = URLComponents(string: base + "/api/music/url") else { return nil }
            components.queryItems = [
                URLQueryItem(name: "source", value: "am"),
                URLQueryItem(name: "songId", value: songID),
                URLQueryItem(name: "quality", value: quality),
            ]
            guard let url = components.url else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            request.setValue("application/json", forHTTPHeaderField: "accept")
            request.setValue(card, forHTTPHeaderField: "x-api-key")
            request.setValue("kumone/2.0", forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { continue }
            let payload = (json["data"] as? [String: Any]) ?? json
            if let code = json["code"] as? Int, code >= 400 { continue }
            if let value = payload["url"] as? String, let playURL = URL(string: value) {
                return playURL
            }
        }
        return nil
    }

    /// 没有卡密或服务端失败时的兜底：Apple 公开试听片段（约 30 秒）。
    static func previewURL(songID: String) async -> URL? {
        guard let encoded = songID.addingPercentEncoding(withAllowedCharacters: queryAllowed),
              let url = URL(string:
                  "\(apiBase)/v1/catalog/\(storefront)/songs/\(encoded)?l=\(language)")
        else { return nil }
        guard let data = await getJSON(url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (json["data"] as? [[String: Any]])?.first,
              let attributes = first["attributes"] as? [String: Any],
              let value = previewURL(attributes["previews"]),
              let playURL = URL(string: value)
        else { return nil }
        return playURL
    }

    // MARK: 网络 / 令牌

    private static func getJSON(_ url: URL) async -> Data? {
        guard let token = await TokenCache.shared.token() else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(webBase, forHTTPHeaderField: "Origin")
        request.setValue("\(webBase)/", forHTTPHeaderField: "Referer")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        if http.statusCode == 401 || http.statusCode == 403 {
            await TokenCache.shared.invalidate()
            return nil
        }
        guard (200..<300).contains(http.statusCode) else { return nil }
        return data
    }

    private actor TokenCache {
        static let shared = TokenCache()
        private var token: String?
        private var expiresAt = Date.distantPast

        func token() async -> String? {
            if let token, Date() < expiresAt { return token }
            guard let fetched = await AppleMusicCatalog.fetchDeveloperToken() else { return nil }
            token = fetched
            expiresAt = Date().addingTimeInterval(40 * 60)
            return fetched
        }

        func invalidate() {
            token = nil
            expiresAt = .distantPast
        }
    }

    private static func fetchDeveloperToken() async -> String? {
        guard let html = await text("\(webBase)/\(storefront)/browse", timeout: 10),
              let path = firstMatch(#"<script[^>]+src="(/assets/index[^"]+\.js)""#, in: html),
              let scriptURL = URL(string: path, relativeTo: URL(string: webBase))?.absoluteURL,
              let script = await text(scriptURL.absoluteString, timeout: 15)
        else { return nil }
        return jwt(in: script)
    }

    private static func text(_ urlString: String, timeout: TimeInterval) async -> String? {
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/javascript,*/*", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func jwt(in script: String) -> String? {
        let pattern = #"eyJ[A-Za-z0-9_-]+\.eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = script as NSString
        let tokens = regex.matches(in: script, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range) }
        return tokens.first(where: isWebPlayToken) ?? tokens.first
    }

    private static func isWebPlayToken(_ token: String) -> Bool {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return false }
        var payload = String(parts[1])
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        payload = payload.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard let data = Data(base64Encoded: payload),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        return json["iss"] as? String == "AMPWebPlay"
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators])
        else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else { return nil }
        return ns.substring(with: match.range(at: 1))
    }
}
