import Foundation

///
struct LxTrackRef: Sendable, Hashable {
    let platform: String
    let songmid: String
    var mediaMid: String?
    var albumID: String?
    let name: String
    let singer: String
    let albumName: String
    let durationMS: Int
    var coverURL: String?
}

enum LxCrossPlatform {
    ///
    static func search(_ track: Track) async -> [LxTrackRef] {
        async let qq = qqMatch(track)
        async let kugou = kugouMatch(track)
        let (tx, kw) = await (qq, kugou)
        return [tx, kw].compactMap { $0 }
    }


    private static func qqMatch(_ track: Track) async -> LxTrackRef? {
        let keyword = keyword(track)
        guard !keyword.isEmpty else { return nil }
        let searchID = String(Int64.random(in: 1_000_000_000_000_000_000...9_000_000_000_000_000_000))
        let param: [String: Any] = [
            "search_id": searchID,
            "remoteplace": "search.android.keyboard",
            "query": keyword,
            "page_num": 1,
            "num_per_page": 20,
            "search_type": 0,
            "highlight": 0,
            "nqc_flag": 0,
            "page_id": 1,
            "grp": 1,
        ]
        let body: [String: Any] = [
            "comm": LyricProviders.qqCommon,
            "request": [
                "module": "music.search.SearchCgiService",
                "method": "DoSearchForQQMusicLite",
                "param": param,
            ],
        ]
        guard let payload = try? JSONSerialization.data(withJSONObject: body),
              let json = await LyricProviders.qqPost(payload, signed: true),
              let request = json["request"] as? [String: Any],
              (request["code"] as? Int) == 0,
              let data = request["data"] as? [String: Any],
              let bodyData = data["body"] as? [String: Any],
              let songs = bodyData["item_song"] as? [[String: Any]] else { return nil }

        let refs: [LxTrackRef] = songs.compactMap { song in
            guard let id = song["id"] as? Int, id > 0 else { return nil }
            let title = (song["name"] as? String) ?? (song["title"] as? String) ?? ""
            guard !title.isEmpty else { return nil }
            let singers = (song["singer"] as? [[String: Any]])?
                .compactMap { $0["name"] as? String } ?? []
            let album = song["album"] as? [String: Any]
            let albumID: String?
            if let number = album?["id"] as? Int {
                albumID = String(number)
            } else {
                albumID = album?["mid"] as? String
            }
            return LxTrackRef(
                platform: "tx",
                songmid: String(id),
                mediaMid: song["mid"] as? String,
                albumID: albumID,
                name: title,
                singer: singers.joined(separator: " / "),
                albumName: (album?["name"] as? String) ?? "",
                durationMS: (song["interval"] as? Int ?? 0) * 1000,
                coverURL: album?["picUrl"] as? String)
        }
        return pick(refs, track: track, platform: .qqmusic)
    }


    private static func kugouMatch(_ track: Track) async -> LxTrackRef? {
        let keyword = keyword(track)
        guard !keyword.isEmpty,
              let encoded = keyword.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string:
                "https://songsearch.kugou.com/song_search_v2?format=json&keyword=\(encoded)&page=1&pagesize=20&showtype=1")
        else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 6
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)",
                         forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let payload = json["data"] as? [String: Any],
              let lists = payload["lists"] as? [[String: Any]] else { return nil }

        let refs: [LxTrackRef] = lists.compactMap { song in
            guard let hash = song["FileHash"] as? String, !hash.isEmpty else { return nil }
            let title = (song["SongName"] as? String) ?? (song["OriSongName"] as? String) ?? ""
            guard !title.isEmpty else { return nil }
            let albumID = (song["AlbumID"] as? Int).map { String($0) }
            return LxTrackRef(
                platform: "kw",
                songmid: hash.lowercased(),
                albumID: albumID,
                name: title,
                singer: (song["SingerName"] as? String) ?? "",
                albumName: (song["AlbumName"] as? String) ?? "",
                durationMS: (song["Duration"] as? Int ?? 0) * 1000,
                coverURL: song["Image"] as? String)
        }
        return pick(refs, track: track, platform: .kugou)
    }


    private static func pick(
        _ refs: [LxTrackRef], track: Track, platform: LyricPlatform
    ) -> LxTrackRef? {
        guard !refs.isEmpty else { return nil }
        let candidates = refs.map {
            LyricCandidate(
                platform: platform,
                identifier: $0.songmid,
                title: $0.name,
                artist: $0.singer,
                album: $0.albumName,
                durationMS: $0.durationMS)
        }
        guard let best = LyricMatching.pickBest(candidates, for: track) else { return nil }
        return refs.first { $0.songmid == best.identifier }
    }

    private static func keyword(_ track: Track) -> String {
        ([track.name] + track.artists.map(\.name))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
