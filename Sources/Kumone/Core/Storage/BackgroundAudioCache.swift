#if os(iOS)
import Foundation

/// 后台音频缓存队列。
///
/// 对齐 WellMusic 的 `AudioCacheManager`：播放链路只负责「入队」，不碰
/// 磁盘；真正的下载由这里串行完成，并且**延迟 30 秒才开始**——起播那几秒
/// 网络最脆弱，缓存下载一抢带宽，播放器的时间戳就会抖，逐字歌词跟着掉帧。
///
/// 三条硬规则，逐条对应 WellMusic 的校验：
/// 1. 已在下载 / 已在队列：同一首不重复下；
/// 2. 本地已有完整文件：直接跳过；
/// 3. 最近失败过：冷却期内不再白跑（试听流、半截响应）。
@MainActor
final class BackgroundAudioCache {
    static let shared = BackgroundAudioCache()

    private struct Job {
        let track: Track
        let url: URL
        let quality: String
        let source: AudioCacheSource
        let enqueuedAt: Date
    }

    /// 起播后等这么久再开始下载，避免和播放抢带宽。
    private let startDelay: TimeInterval = 30
    /// 失败后的冷却时间。
    private let failureCooldown: TimeInterval = 10 * 60
    /// 待处理队列上限，满了丢最旧的（正在下的不受影响）。
    private let maxPending = 20
    /// 小于这个体积视为坏响应（试听流、错误页）。
    private let minValidBytes: Int64 = 512 * 1024

    private var pending: [Job] = []
    private var inflight: Set<Int> = []
    private var failedAt: [Int: Date] = [:]
    private var draining = false

    private init() {}

    /// 播放成功时调用。只入队，不做任何 IO。
    func enqueue(track: Track, url: URL, quality: String?, source: AudioCacheSource) {
        guard SettingsManager.shared.enableAudioCache else { return }
        guard !track.isCloud else { return }
        let scheme = url.scheme?.lowercased()
        guard scheme == "http" || scheme == "https" else { return }
        guard !inflight.contains(track.id) else { return }
        guard !pending.contains(where: { $0.track.id == track.id }) else { return }
        if let at = failedAt[track.id], Date().timeIntervalSince(at) < failureCooldown {
            return
        }

        if pending.count >= maxPending {
            pending.removeFirst()
        }
        pending.append(Job(
            track: track,
            url: url,
            quality: quality ?? SettingsManager.shared.audioQuality.rawValue,
            source: source,
            enqueuedAt: Date()
        ))
        startDrainingIfNeeded()
    }

    private func startDrainingIfNeeded() {
        guard !draining, !pending.isEmpty else { return }
        draining = true
        Task { await drain() }
    }

    /// 串行消费：一次只下一首，同一时刻只有一条缓存连接。
    private func drain() async {
        while !pending.isEmpty {
            guard let next = pending.first else { break }
            // 每个任务从**自己的入队时刻**起算；睡醒后重新取队首，
            // 期间被清空或已失效的任务自然不会再执行。
            let remain = startDelay - Date().timeIntervalSince(next.enqueuedAt)
            if remain > 0 {
                try? await Task.sleep(for: .seconds(min(remain, startDelay)))
                continue
            }
            let job = pending.removeFirst()
            guard SettingsManager.shared.enableAudioCache else { continue }
            if await hasCompleteCopy(job) { continue }
            inflight.insert(job.track.id)
            let ok = await download(job)
            inflight.remove(job.track.id)
            if !ok {
                failedAt[job.track.id] = Date()
            }
        }
        draining = false
        if !pending.isEmpty { startDrainingIfNeeded() }
    }

    private func hasCompleteCopy(_ job: Job) async -> Bool {
        (try? await AudioCache.shared.entry(
            for: job.track.id,
            requestedQuality: job.quality,
            allowsUnblock: true
        )) != nil
    }

    private func download(_ job: Job) async -> Bool {
        let extensionHint = job.url.pathExtension.isEmpty ? "mp3" : job.url.pathExtension
        let limit = await SettingsManager.shared.effectiveAudioCacheSizeMB()
        let session: AudioCacheWriteSession
        do {
            session = try await AudioCache.shared.beginWrite(
                trackID: job.track.id,
                requestedQuality: job.quality,
                servedQuality: job.quality,
                source: job.source,
                fileExtension: extensionHint,
                maximumSizeMB: limit
            )
        } catch {
            return false
        }

        do {
            var request = URLRequest(url: job.url)
            request.timeoutInterval = 60
            let (temporary, response) = try await URLSession.shared.download(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            let attributes = try? FileManager.default.attributesOfItem(atPath: temporary.path)
            let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
            guard size >= minValidBytes else {
                throw URLError(.zeroByteResource)
            }
            try? FileManager.default.removeItem(at: session.partialFileURL)
            try FileManager.default.moveItem(at: temporary, to: session.partialFileURL)
            _ = try await AudioCache.shared.commitAndRetain(
                session,
                byteCount: size,
                contentType: http.value(forHTTPHeaderField: "Content-Type")
            )
            return true
        } catch {
            // byteCount 0 会让缓存层扔掉半截文件并清掉这次写入会话。
            _ = try? await AudioCache.shared.commitAndRetain(
                session,
                byteCount: 0,
                contentType: nil
            )
            return false
        }
    }
}
#endif
