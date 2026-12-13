import Foundation

// MARK: - 播客（网易云电台 / djradio）

/// 一档播客，列表、搜索和详情页共用。
struct PodcastRadio: Decodable, Hashable, Identifiable {
    let id: Int
    let name: String
    let picUrl: String?
    /// 详情页的完整简介。
    let description: String?
    /// 列表里的一句话推荐语。
    let recommendText: String?
    let category: String?
    let categoryId: Int
    let programCount: Int
    let subCount: Int
    let playCount: Int
    /// 主播。
    let dj: PlaylistCreator?
    /// 是否已订阅；只有详情页会给。
    let subscribed: Bool
    let radioFeeType: Int
    let lastProgramName: String?
    let lastProgramCreateTime: Int

    var isPaid: Bool { radioFeeType != 0 }
    var coverURL: URL? {
        guard let picUrl, !picUrl.isEmpty else { return nil }
        return URL(string: picUrl)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, picUrl, desc, rcmdtext, rcmdText, copywriter, category, categoryId
        case programCount, subCount, playCount, dj, subed, radioFeeType
        case lastProgramName, lastProgramCreateTime
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        picUrl = try? c.decode(String.self, forKey: .picUrl)
        description = try? c.decode(String.self, forKey: .desc)
        recommendText = [CodingKeys.rcmdtext, .rcmdText, .copywriter].lazy
            .compactMap { try? c.decode(String.self, forKey: $0) }
            .first { !$0.isEmpty }
        category = try? c.decode(String.self, forKey: .category)
        categoryId = (try? c.decode(Int.self, forKey: .categoryId)) ?? 0
        programCount = (try? c.decode(Int.self, forKey: .programCount)) ?? 0
        subCount = (try? c.decode(Int.self, forKey: .subCount)) ?? 0
        playCount = Int((try? c.decode(Double.self, forKey: .playCount)) ?? 0)
        dj = try? c.decode(PlaylistCreator.self, forKey: .dj)
        subscribed = (try? c.decode(Bool.self, forKey: .subed)) ?? false
        radioFeeType = (try? c.decode(Int.self, forKey: .radioFeeType)) ?? 0
        lastProgramName = try? c.decode(String.self, forKey: .lastProgramName)
        lastProgramCreateTime = (try? c.decode(Int.self, forKey: .lastProgramCreateTime)) ?? 0
    }
}

/// 一期节目。音频本体是 `mainSong`，走官方音源播放。
struct PodcastProgram: Decodable, Hashable, Identifiable {
    let id: Int
    let name: String
    let description: String?
    let coverUrl: String?
    let durationMS: Int
    let createTime: Int
    /// 节目在播客内的序号。
    let serialNum: Int
    let listenerCount: Int
    let likedCount: Int
    let commentCount: Int
    let commentThreadId: String?
    let programFeeType: Int
    let mainSong: Track?
    let radio: PodcastRadio?
    let dj: PlaylistCreator?

    var duration: TimeInterval { TimeInterval(durationMS) / 1000 }
    var isPaid: Bool { programFeeType != 0 }
    var publishedAt: Date? {
        guard createTime > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(createTime) / 1000)
    }
    var coverURL: URL? {
        let raw = [coverUrl, radio?.picUrl, mainSong?.album.picUrl]
            .lazy.compactMap { $0 }.first { !$0.isEmpty }
        guard let raw else { return nil }
        return URL(string: raw)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, description, coverUrl, duration, createTime, serialNum
        case listenerCount, likedCount, commentCount, commentThreadId, programFeeType
        case mainSong, radio, dj
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        description = try? c.decode(String.self, forKey: .description)
        coverUrl = try? c.decode(String.self, forKey: .coverUrl)
        durationMS = (try? c.decode(Int.self, forKey: .duration)) ?? 0
        createTime = (try? c.decode(Int.self, forKey: .createTime)) ?? 0
        serialNum = (try? c.decode(Int.self, forKey: .serialNum)) ?? 0
        listenerCount = (try? c.decode(Int.self, forKey: .listenerCount)) ?? 0
        likedCount = (try? c.decode(Int.self, forKey: .likedCount)) ?? 0
        commentCount = (try? c.decode(Int.self, forKey: .commentCount)) ?? 0
        commentThreadId = try? c.decode(String.self, forKey: .commentThreadId)
        programFeeType = (try? c.decode(Int.self, forKey: .programFeeType)) ?? 0
        mainSong = try? c.decode(Track.self, forKey: .mainSong)
        radio = try? c.decode(PodcastRadio.self, forKey: .radio)
        dj = try? c.decode(PlaylistCreator.self, forKey: .dj)
    }

    /// 交给播放器的 `Track`。id 用 `mainSong.id`（官方取链按它播放），
    /// 名称/封面/时长用节目自己的；`programID` 让播放层强制走官方音源。
    var track: Track? {
        guard let song = mainSong, song.id > 0 else { return nil }
        let host = (dj ?? radio?.dj)?.nickname
        let artists: [ArtistRef]
        if let host, !host.isEmpty {
            artists = [ArtistRef(id: 0, name: host)]
        } else if let radioName = radio?.name, !radioName.isEmpty {
            artists = [ArtistRef(id: 0, name: radioName)]
        } else {
            artists = song.artists.map { ArtistRef(id: 0, name: $0.name) }
        }
        let cover = [coverUrl, radio?.picUrl, song.album.picUrl].lazy
            .compactMap { $0 }.first { !$0.isEmpty }
        return Track(
            id: song.id,
            name: name.isEmpty ? song.name : name,
            artists: artists,
            album: AlbumRef(id: 0, name: radio?.name ?? "", picUrl: cover),
            durationMS: durationMS > 0 ? durationMS : song.durationMS,
            fee: song.fee,
            trackNo: serialNum,
            embeddedPrivilege: song.embeddedPrivilege,
            programID: id,
            radioID: radio?.id)
    }
}

extension Array where Element == PodcastProgram {
    var tracks: [Track] { compactMap(\.track) }
}
