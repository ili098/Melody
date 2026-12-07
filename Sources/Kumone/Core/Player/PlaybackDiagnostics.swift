import Foundation

/// 一次播放的「音源解析报告」。
///
/// 记录这首歌最终走的哪条链路（官方 / 云盘 / LX 脚本）、实际拿到的音质、
/// 文件大小、以及换源 / 降质的全过程。播放页的「播放信息」和 LX 音源页
/// 的状态卡都读它。
///
/// 全部在主线程读写：解析链路本身就在 `@MainActor` 上跑，量也很小。
@MainActor
final class PlaybackDiagnostics: ObservableObject {
    static let shared = PlaybackDiagnostics()

    enum Route {
        /// 网易云官方接口。
        case official
        /// 云盘（官方接口，用户自己上传的文件）。
        case cloud
        /// LX 脚本。
        case lx
        /// 本地缓存。
        case cache
        /// 已下载到本机。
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

    /// 一次取流尝试。
    struct Attempt: Identifiable {
        let id = UUID()
        /// nil 表示官方接口。
        let script: String?
        let quality: String
        /// nil 表示成功。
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
        /// 解析阶段。`begin` 之后到 `resolved` / `failed` 之前，`route`
        /// 还停在默认值 `.official`——界面照它写「官方音源」，就出现了
        /// 「明明在用导入的音源，播放信息却显示官方」这种误报。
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
        /// 解析链路自己给出的降档结论。LX 取流时就知道档位掉没掉，
        /// 有它就不必靠 `servedQuality` 反推——官方接口经常不回 level，
        /// 反推会得出「没降质」，用户却听得出差别。
        var explicitDegraded: Bool?
        /// 非云盘歌曲本应走 LX，脚本全挂后才回退官方。这里存原因，
        /// 免得界面只显示「官方音源」让人以为 LX 根本没有被调用。
        var fallbackReason: String?

        /// 实际档位低于设置里的偏好。
        var degraded: Bool {
            if let explicitDegraded { return explicitDegraded }
            guard let served = Self.rank(servedQuality),
                  let wanted = Self.rank(requestedQuality)
            else { return false }
            return served < wanted
        }

        /// 最终成功之前有过失败——换过脚本或降过档。
        var hadRetries: Bool {
            attempts.contains { $0.error != nil }
        }

        /// 这次解析确实问过 LX 脚本（不论成败）。失败时 route 还停在默认的
        /// `.official`，界面不能因此写「官方音源」——那会让人以为脚本压根没被调用。
        var attemptedLx: Bool {
            attempts.contains { $0.script != nil }
        }

        /// 已经从别的脚本换过来的（成功项之前出现过不同脚本的失败）。
        var switchedSource: Bool {
            guard let okIndex = attempts.lastIndex(where: { $0.error == nil }) else { return false }
            let successScript = attempts[okIndex].script
            return attempts[..<okIndex].contains { $0.script != successScript }
        }

        /// 把官方的 level 和 LX 的码率标识统一成一个可比较的档位。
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

        /// 官方接口有时只回码率不回 `level`。用 br 反推档位，
        /// 免得界面一直写「未知音质」。
        ///
        /// 官方 API 给的是 bps，探测算出的是 kbps，这里统一按量级兼容。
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

    // MARK: - 写入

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

    /// 记录一次尝试。`trackID` 不匹配当前报告时忽略（预取会走到这里）。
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
        // 接口已经给了大小就不再发请求；只缺格式也值得探一次，
        // 但要在后台做，不能挡着播放。
        if let url, current.byteSize == nil || current.format == nil {
            probe(url, for: current.id)
        }
    }

    /// 非云盘歌曲：LX 全部失败，转去官方兜底。原因要留住，
    /// 否则「当前播放」只会说「官方音源」，看起来像压根没走脚本。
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

    /// 本地文件 / 缓存播放，没有 URL 可探测，直接按文件大小填。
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

    /// 手动重新探测一次（详情页的刷新按钮）。
    func reprobe() {
        guard let current = report, let url = lastURL else { return }
        probe(url, for: current.id)
    }

    // MARK: - 提示

    /// 已经提示过的报告，避免每次视图刷新都弹一次。
    private var announcedReportID: String?

    /// 换源 / 降质要当场告诉用户，而不是等他点进「播放信息」才发现。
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

    // MARK: - 大小探测

    private var lastURL: URL?

    private func probe(_ url: URL, for reportID: String) {
        lastURL = url
        probeTask?.cancel()
        probeTask = Task { [weak self] in
            let info = await Self.fetchInfo(url)
            guard !Task.isCancelled, let self else { return }
            guard var current = self.report, current.id == reportID else { return }
            if let size = info.size, size > 0 { current.byteSize = size }
            // 容器格式以文件头为准。CDN 的 Content-Type 经常把 FLAC 写成
            // audio/mpeg，只信 mime 会出现「实际音质 无损 · FLAC / 格式 MP3」
            // 这种自相矛盾的报告。
            if let magic = info.magic {
                current.format = magic
            } else if let mime = info.mime {
                current.format = Self.formatName(mime: mime, url: url)
            } else if current.format == nil {
                current.format = Self.formatName(mime: nil, url: url)
            }
            // 文件头是 MP3/AAC 这类有损容器，档位却写着无损：以实际文件为准
            // 把档位降回来，别让「无损」骗人。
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
            // 接口没给档位时，用探测出的码率补一个，别一直写「未知音质」。
            if current.servedQuality == nil, let bitrate = current.bitrate,
               let key = Report.qualityKey(fromBitrate: bitrate) {
                current.servedQuality = key
            }
            current.probed = true
            self.report = current
        }
        // 兜底：某些 CDN 既不回 HEAD 也不回 Range，URLSession 会一直挂着，
        // 「探测中…」就永远不结束。到点直接收尾，界面显示「未知」。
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
        /// 从文件头识别出的真实容器格式，优先于 Content-Type。
        var magic: String?
    }

    private static func fetchInfo(_ url: URL) async -> ProbeInfo {
        // HEAD 和 Range 一起发：有的 CDN 对 HEAD 直接挂起等超时，串行做
        // 最坏要等两个超时。并行之后最多一个超时的时间。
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
        // 2.2 秒：探测只是锦上添花，不该让「文件大小」转十几秒。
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

    /// 只读开头几十个字节：既拿总长度，也看文件头到底是什么容器。
    /// 用流式请求，服务器忽略 Range 时读到 64 字节就停，不会把整首歌拖下来。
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
            // 服务器忽略了 Range，这里只读到的前 64 字节随后会被取消。
            info.size = Int(http.expectedContentLength)
        }
        info.mime = http.mimeType

        var head = Data()
        do {
            for try await byte in stream.prefix(64) {
                head.append(byte)
            }
        } catch {
            // 流被取消/中断，已有的头字节仍然有效。
        }
        info.magic = sniff(head)
        return info
    }

    /// 按文件魔数识别容器。mime 会撒谎，`fLaC` / `ID3` 不会。
    private static func sniff(_ data: Data) -> String? {
        guard data.count >= 2 else { return nil }
        let bytes = [UInt8](data.prefix(16))
        func ascii(_ range: Range<Int>) -> String {
            String(bytes: bytes[range], encoding: .ascii) ?? ""
        }
        if bytes.count >= 4, ascii(0..<4) == "fLaC" { return "FLAC" }
        if bytes.count >= 3, ascii(0..<3) == "ID3" { return "MP3" }
        if bytes.count >= 2, bytes[0] == 0xFF, bytes[1] & 0xE0 == 0xE0 {
            // ADTS 的 layer 位是 00，MPEG 音频是 01/10/11。
            return bytes[1] & 0xF6 == 0xF0 ? "AAC" : "MP3"
        }
        if bytes.count >= 12, ascii(4..<8) == "ftyp" { return "M4A" }
        if bytes.count >= 12, ascii(0..<4) == "RIFF", ascii(8..<12) == "WAVE" { return "WAV" }
        if bytes.count >= 4, ascii(0..<4) == "OggS" {
            return data.range(of: Data("OpusHead".utf8)) != nil ? "OPUS" : "OGG"
        }
        return nil
    }

    /// 网易云 / 部分 CDN 对没有浏览器 UA 的探测直接 403 或不回长度。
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
    /// 便于界面直接展示：「8.4 MB」「1.2 GB」。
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
