import Foundation

/// 动态封面：登录网易云后按歌曲 id 直取官方动图的在线视频地址。
/// 地址与会话内结果缓存在内存（App 重启清空），不落盘。
actor MotionCoverService {
    static let shared = MotionCoverService()

    private struct ActiveTask {
        let id: UUID
        let task: Task<URL?, Never>
    }

    /// 会话内结果：songID → 在线地址；nil 表示已确认没有动态封面
    private var resolved: [Int: URL?] = [:]
    private var tasks: [Int: ActiveTask] = [:]

    /// 取当前曲目的动态封面在线地址；未登录、无动态封面或失败返回 nil。
    /// 同一首歌并发请求合并成一个任务；切歌后旧任务被取消。
    func resolve(track: Track) async -> URL? {
        let songID = track.id
        for (k, active) in tasks where k != songID {
            active.task.cancel()
            tasks[k] = nil
        }
        if let cached = resolved[songID] { return cached }
        if let existing = tasks[songID] { return await existing.task.value }
        let token = UUID()
        let task = Task<URL?, Never> { [weak self] in
            guard let self else { return nil }
            return await self.perform(songID: songID)
        }
        tasks[songID] = ActiveTask(id: token, task: task)
        let result = await task.value
        if tasks[songID]?.id == token { tasks[songID] = nil }
        return result
    }

    /// 实际取词：actor 隔离上下文里执行，安全读写会话缓存
    private func perform(songID: Int) async -> URL? {
        let remote = await MusicAPI.songDynamicCover(songID: songID)
        guard let url = URL(string: remote ?? "") else {
            resolved[songID] = nil
            return nil
        }
        resolved[songID] = url
        return url
    }
}
