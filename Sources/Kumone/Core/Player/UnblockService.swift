import Foundation

/// 灰色歌曲解锁与内置第三方音源已下线：所有非云盘歌曲统一走 LX 音源。
///
/// 这里保留类型与入口只为兼容既有调用点（缓存命中、失败重试链路），
/// `resolve` 永远返回空，播放层会直接判定为「没有可用地址」。
enum UnblockService {
    struct Resolution {
        let source: ResolvedAudioSource?
        let attemptedSources: Set<AudioSourceID>
    }

    static func resolve(
        _ track: Track,
        enabledSources: Set<AudioSourceID>,
        excluding attemptedSources: Set<AudioSourceID>
    ) async -> Resolution {
        Resolution(source: nil, attemptedSources: [])
    }
}
