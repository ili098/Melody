import Foundation

///
///
@MainActor
final class PlaybackDiagnostics: ObservableObject {
    static let shared = PlaybackDiagnostics()

    enum Route {
        case official
        case cloud
        case lx
        case cache
        case download

        var title: String {
            switch self {
            case .official: return String(localized: "官方音源")
            case .cloud: return String(localized: "云盘")
            case .lx: return "LX"
            case .cache: return String(localized: "本地缓存")
            case .download: return String(localized: "已下载")
            }
        }
    }

    struct Attempt: Identifiable {
        let id = UUID()
        let script: String?
        let quality: String
        let error: String?
    }

    struct Report: Identifiable {
        var id: String { "\(trackID)-\(startedAt.timeIntervalSince1970)" }
        let trackID: Int
        let title: String
        let artist: String
        let album: String
        let artwork: String?
        let durationMS: Int
        let startedAt: Date
        let requestedQuality: String
        var phase: Phase = .resolving
        enum Phase { case resolving, resolved, failed }
        var route: Route = .official
        var scriptName: String?
        var servedQuality: String?
        var byteSize: Int?
        var bitrate: Int?
        var format: String?
        var host: String?
        var attempts: [Attempt] = []
        var failure: String?
        var isTrial = false
        var probed = false
        var explicitDegraded: Bool?
        var fallbackReason: String?

        var degraded: Bool {
            if let explicitDegraded { return explicitDegraded }
            guard let served = Self.rank(servedQuality),
                  let wanted = Self.rank(requestedQuality)
            else { return false }
            return served < wanted
        }

        var hadRetries: Bool {
            attempts.contains { $0.error != nil }
        }

        var attemptedLx: Bool {
            attempts.contains { $0.script != nil }
        }

        var switchedSource: Bool {
            guard let okIndex = attempts.lastIndex(where: { $0.error == nil }) else { return false }
            let successScript = attempts[okIndex].script
            return attempts[..<okIndex].contains { $0.script != successScript }
        }

        static func rank(_ quality: String?) -> Int? {
            switch quality?.lowercased() {
            case "standard", "128k": return 0
            case "higher", "192k": return 1
            case "exhigh", "320k": return 2
            case "lossless", "flac": return 3
            case "hires", "flac24bit": return 4
            case "jyeffect", "sky", "jymaster", "master", "atmos", "atmos_plus": return 5
            default: return nil
            }
        }

        ///
        static func qualityKey(fromBitrate br: Int?) -> String? {
            guard var br, br > 0 else { return nil }
            if br < 10_000 { br *= 1_000 }
            switch br {
            case ..<100_000: return AudioQuality.standard.rawValue
            case ..<200_000: return AudioQuality.higher.rawValue
            case ..<1_000_000: return AudioQuality.exhigh.rawValue
            case ..<2_000_000: return AudioQuality.lossless.rawValue
            default: return AudioQuality.hires.rawValue
            }
        }
    }

    @Published private(set) var report: Report?

    private var probeTask: Task<Void, Never>?

    private init() {}


    func begin(track: Track, requestedQuality: AudioQuality) {
        probeTask?.cancel()
        report = Report(
            trackID: track.id,
            title: track.name,
            artist: track.artists.map(\.name).joined(separator: " / "),
            album: track.album.name,
            artwork: track.album.picUrl,
            durationMS: track.durationMS,
            startedAt: Date(),
            requestedQuality: requestedQuality.rawValue
        )
    }

    func note(trackID: Int, script: String?, quality: String, error: String? = nil) {
        guard var current = report, current.trackID == trackID else { return }
        current.attempts.append(Attempt(script: script, quality: quality, error: error))
        report = current
    }

    func resolved(
        trackID: Int,
        route: Route,
        script: String? = nil,
        quality: String?,
        size: Int? = nil,
        bitrate: Int? = nil,
        format: String? = nil,
        degraded: Bool? = nil,
        url: URL?
    ) {
        guard var current = report, current.trackID == trackID else { return }
        current.route = route
        current.scriptName = script
        current.servedQuality = quality
        if let degraded { current.explicitDegraded = degraded }
        if let size, size > 0 { current.byteSize = size }
        if let bitrate, bitrate > 0 { current.bitrate = bitrate }
        if let format, !format.isEmpty { current.format = format.uppercased() }
        current.host = url?.host
        current.failure = nil
        current.phase = .resolved
        report = current
        announce(current)
        if let url, current.byteSize == nil || current.format == nil {
            probe(url, for: current.id)
        }
    }

    func fallbackToOfficial(trackID: Int, reason: String?) {
        guard var current = report, current.trackID == trackID else { return }
        current.fallbackReason = reason ?? String(localized: "脚本没有返回播放地址")
        report = current
    }

    func failed(trackID: Int, reason: String) {
        guard var current = report, current.trackID == trackID else { return }
        current.failure = reason
        current.phase = .failed
        report = current
    }

    func localFile(trackID: Int, route: Route, quality: String?, size: Int?) {
        guard var current = report, current.trackID == trackID else { return }
        current.route = route
        current.servedQuality = quality
        current.byteSize = size
        current.host = nil
        current.failure = nil
        current.phase = .resolved
        report = current
    }

    func reprobe() {
        guard let current = report, let url = lastURL else { return }
        probe(url, for: current.id)
    }


    private var announcedReportID: String?

    private func announce(_ report: Report) {
        guard announcedReportID != report.id else { return }
        var notes: [String] = []
        if report.switchedSource {
            notes.append(String(localized: "已自动换源"))
        }
        if report.degraded {
            let served = Self.shortQuality(report.servedQuality) ?? "更低音质"
            notes.append(String(localized: "音质降为 \(served)"))
        }
        guard !notes.isEmpty else { return }
        announcedReportID = report.id
        ToastCenter.shared.show(notes.joined(separator: " · "))
    }

    private static func shortQuality(_ quality: String?) -> String? {
        switch quality?.lowercased() {
        case "standard", "128k": return "128k"
        case "higher", "192k": return "192k"
        case "exhigh", "320k": return "320k"
        case "lossless", "flac": return "FLAC"
        case "hires", "flac24bit": return "FLAC 24bit"
        case "jymaster", "master": return "母带"
        case "sky": return "沉浸环绕"
        case "jyeffect": return "沉浸环绕"
        case "atmos": return "杜比全景声"
        case "atmos_plus": return "杜比全景声 Plus"
        default: return nil
        }
    }


    private var lastURL: URL?

    private func probe(_ url: URL, for reportID: String) {
        lastURL = url
        probeTask?.cancel()
        probeTask = Task { [weak self] in
            let info = await Self.fetchInfo(url)
            guard !Task.isCancelled, let self else { return }
            guard var current = self.report, current.id == reportID else { return }
            if let size = info.size, size > 0 { current.byteSize = size }
            if let magic = info.magic {
                current.format = magic
            } else if let mime = info.mime {
                current.format = Self.formatName(mime: mime, url: url)
            } else if current.format == nil {
                current.format = Self.formatName(mime: nil, url: url)
            }
            if let format = current.format,
               ["MP3", "AAC", "OGG", "OPUS"].contains(format),
               let served = current.servedQuality,
               (Report.rank(served) ?? 0) >= 3 {
                current.servedQuality = Report.qualityKey(fromBitrate: current.bitrate)
                    ?? AudioQuality.exhigh.rawValue
                current.explicitDegraded = true
            }
            if current.bitrate == nil, let size = current.byteSize, current.durationMS > 0 {
                current.bitrate = Int(Double(size) * 8 / (Double(current.durationMS) / 1000) / 1000)
            }
            if current.servedQuality == nil, let bitrate = current.bitrate,
               let key = Report.qualityKey(fromBitrate: bitrate) {
                current.servedQuality = key
            }
            current.probed = true
            self.report = current
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, var current = self.report, current.id == reportID,
                  !current.probed else { return }
            current.probed = true
            if let size = current.byteSize, current.bitrate == nil, current.durationMS > 0 {
                current.bitrate = Int(Double(size) * 8 / (Double(current.durationMS) / 1000) / 1000)
            }
            self.report = current
        }
    }

    private struct ProbeInfo {
        var size: Int?
        var mime: String?
        var magic: String?
    }

    private static func fetchInfo(_ url: URL) async -> ProbeInfo {
        async let headInfo = headProbe(url)
        async let rangeInfo = rangeProbe(url)
        let (head, range) = await (headInfo, rangeInfo)
        var info = ProbeInfo()
        info.size = head.size ?? range.size
        info.mime = head.mime ?? range.mime
        info.magic = head.magic ?? range.magic
        return info
    }

    private static func headProbe(_ url: URL) async -> ProbeInfo {
        var info = ProbeInfo()
        var head = URLRequest(url: url)
        head.httpMethod = "HEAD"
        head.timeoutInterval = 3.2
        head.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        if let (_, response) = try? await URLSession.shared.data(for: head),
           let http = response as? HTTPURLResponse {
            if http.expectedContentLength > 0 {
                info.size = Int(http.expectedContentLength)
            }
            info.mime = http.mimeType
        }
        return info
    }

    private static func rangeProbe(_ url: URL) async -> ProbeInfo {
        var info = ProbeInfo()
        var range = URLRequest(url: url)
        range.setValue("bytes=0-63", forHTTPHeaderField: "Range")
        range.timeoutInterval = 3.2
        range.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        guard let (stream, response) = try? await URLSession.shared.bytes(for: range),
              let http = response as? HTTPURLResponse else { return info }

        let contentRange = http.value(forHTTPHeaderField: "Content-Range")
        let total = contentRange?.split(separator: "/").last
        if let total, let bytes = Int(total.trimmingCharacters(in: .whitespaces)), bytes > 0 {
            info.size = bytes
        } else if http.expectedContentLength > 0, http.statusCode == 200 {
            info.size = Int(http.expectedContentLength)
        }
        info.mime = http.mimeType

        var head = Data()
        do {
            for try await byte in stream.prefix(64) {
                head.append(byte)
            }
        } catch {
        }
        info.magic = sniff(head)
        return info
    }

    private static func sniff(_ data: Data) -> String? {
        guard data.count >= 2 else { return nil }
        let bytes = [UInt8](data.prefix(16))
        func ascii(_ range: Range<Int>) -> String {
            String(bytes: bytes[range], encoding: .ascii) ?? ""
        }
        if bytes.count >= 4, ascii(0..<4) == "fLaC" { return "FLAC" }
        if bytes.count >= 3, ascii(0..<3) == "ID3" { return "MP3" }
        if bytes.count >= 2, bytes[0] == 0xFF, bytes[1] & 0xE0 == 0xE0 {
            return bytes[1] & 0xF6 == 0xF0 ? "AAC" : "MP3"
        }
        if bytes.count >= 12, ascii(4..<8) == "ftyp" { return "M4A" }
        if bytes.count >= 12, ascii(0..<4) == "RIFF", ascii(8..<12) == "WAVE" { return "WAV" }
        if bytes.count >= 4, ascii(0..<4) == "OggS" {
            return data.range(of: Data("OpusHead".utf8)) != nil ? "OPUS" : "OGG"
        }
        return nil
    }

    private static let browserUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    private static func formatName(mime: String?, url: URL) -> String? {
        if let mime = mime?.lowercased() {
            if mime.contains("flac") { return "FLAC" }
            if mime.contains("mpeg") || mime.contains("mp3") { return "MP3" }
            if mime.contains("mp4") || mime.contains("m4a") || mime.contains("aac") { return "M4A" }
            if mime.contains("wav") { return "WAV" }
        }
        let ext = url.pathExtension.uppercased()
        return ext.isEmpty ? nil : ext
    }
}

extension PlaybackDiagnostics.Report {
    var sizeText: String? {
        guard let byteSize, byteSize > 0 else { return nil }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useKB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(byteSize))
    }

    var bitrateText: String? {
        guard let bitrate, bitrate > 0 else { return nil }
        return "\(bitrate) kbps"
    }
}
