#if os(iOS)
import Foundation

///
///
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

    private let startDelay: TimeInterval = 30
    private let failureCooldown: TimeInterval = 10 * 60
    private let maxPending = 20
    private let minValidBytes: Int64 = 512 * 1024

    private var pending: [Job] = []
    private var inflight: Set<Int> = []
    private var failedAt: [Int: Date] = [:]
    private var draining = false

    private init() {}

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

    private func drain() async {
        while !pending.isEmpty {
            guard let next = pending.first else { break }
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
