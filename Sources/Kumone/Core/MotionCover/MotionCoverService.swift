import Foundation

actor MotionCoverService {
    static let shared = MotionCoverService()

    private struct ActiveTask {
        let id: UUID
        let task: Task<URL?, Never>
    }

    private var resolved: [Int: URL?] = [:]
    private var tasks: [Int: ActiveTask] = [:]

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
