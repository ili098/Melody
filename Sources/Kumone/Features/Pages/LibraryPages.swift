import SwiftUI

// MARK: - 最近播放

struct RecentsView: View {
    @State private var records: [PlayRecordItem] = []
    @State private var week = false
    @State private var isLoading = true

    @EnvironmentObject private var account: AccountStore
    @EnvironmentObject private var player: PlayerService

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Picker("", selection: $week) {
                        Text("所有时间").tag(false)
                        Text("最近一周").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 200)

                    Spacer()

                    Button {
                        player.play(tracks: records.map(\.song), source: .none, context: .recents)
                    } label: {
                        Label("播放全部", systemImage: "play.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(Theme.accentGradient, in: Capsule())
                    }
                    .buttonStyle(.pressable)
                    .disabled(records.isEmpty)
                }
                .padding(.horizontal, Theme.Layout.contentInset)
                .padding(.top, 12)

                if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 300)
                } else if records.isEmpty {
                    EmptyStateView(icon: "clock", title: "暂无播放记录")
                        .frame(minHeight: 300)
                } else {
                    recordList
                        .padding(.horizontal, Theme.Layout.contentInset - 10)
                }
                PlayerClearanceSpacer()
            }
        }
        // 听歌排行（即历史播放记录）
        .navigationTitle("听歌排行")
        .task(id: week) {
            await load()
        }
    }

    private var recordList: some View {
        LazyVStack(spacing: 1) {
            ForEach(Array(records.prefix(100).enumerated()), id: \.element.song.id) { index, record in
                TrackRow(
                    track: record.song,
                    index: index + 1,
                    style: .compact,
                    trailingText: String(localized: "\(record.playCount) 次")
                ) {
                    player.play(tracks: records.map(\.song), source: .none, startAt: record.song,
                                   context: .recents)
                }
            }
        }
    }

    private func load() async {
        guard let uid = account.profile?.userId else {
            isLoading = false
            return
        }
        isLoading = records.isEmpty
        records = (try? await NeteaseAPI.playRecords(uid: uid, week: week)) ?? []
        isLoading = false
    }
}

// MARK: - 本地近期播放（本地记录 + 网易云同步）

struct RecentPlaysView: View {
    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var store = RecentPlaysStore.shared
    @State private var neteaseTracks: [Track] = []

    // 合并后的歌曲列表：本地记录优先，网易云补充
    private var mergedTracks: [Track] {
        var result = store.recentTracks
        var existingIDs = Set(result.map { $0.id })
        for t in neteaseTracks where !existingIDs.contains(t.id) {
            result.append(t)
            existingIDs.insert(t.id)
        }
        return Array(result.prefix(100))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Spacer()
                    Button {
                        player.play(tracks: mergedTracks, source: .none, context: .recents)
                    } label: {
                        Label("播放全部", systemImage: "play.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(Theme.accentGradient, in: Capsule())
                    }
                    .buttonStyle(.pressable)
                    .disabled(mergedTracks.isEmpty)
                }
                .padding(.horizontal, Theme.Layout.contentInset)
                .padding(.top, 12)

                if mergedTracks.isEmpty {
                    EmptyStateView(icon: "clock", title: "暂无最近播放")
                        .frame(minHeight: 300)
                } else {
                    TrackListView(tracks: mergedTracks)
                        .padding(.horizontal, Theme.Layout.contentInset - 10)
                }
                PlayerClearanceSpacer()
            }
        }
        .navigationTitle("本地近期播放")
        .task {
            // 后台请求网易云最近播放作为补充
            neteaseTracks = (try? await NeteaseAPI.recentSongs(limit: 100)) ?? []
        }
    }
}

// MARK: - 最近播放（网易云云端，与我喜欢的音乐同模板）

struct NeteaseRecentPlaysView: View {
    @EnvironmentObject private var player: PlayerService
    @EnvironmentObject private var account: AccountStore
    @State private var tracks: [Track] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Color.clear.frame(height: 0).id("recentTop")

                if isLoading {
                    loadingHeader
                } else if let message = errorMessage {
                    ErrorStateView(message: message) {
                        Task { await load() }
                    }
                    .frame(minHeight: 400)
                } else {
                    // 大封面头部（与我喜欢的音乐同模板）
                    compactHeader
                        .padding(.horizontal, 16)
                        .padding(.top, 12)

                    // 播放全部按钮
                    HStack(spacing: 10) {
                        Button {
                            player.play(tracks: tracks, source: .none, context: .recents)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "play.fill")
                                Text("播放全部 (\(tracks.count))")
                            }
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(Theme.accentGradient, in: Capsule())
                            .shadow(color: Theme.accent.opacity(0.3), radius: 6, y: 2)
                        }
                        .buttonStyle(.pressable)
                        .disabled(tracks.isEmpty)
                    }
                    .padding(.horizontal, 16)

                    if tracks.isEmpty {
                        EmptyStateView(icon: "clock", title: "暂无最近播放记录")
                            .frame(minHeight: 300)
                    } else {
                        TrackListView(tracks: tracks)
                            .padding(.horizontal, 6)
                    }
                }
                PlayerClearanceSpacer()
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationTitle("")
        .task {
            await load()
        }
    }

    // MARK: - 大封面头部（与 PlaylistDetailView compactHeader 一致）

    private var compactHeader: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                // 封面：网易云用户头像
                CachedAsyncImage(url: account.profile?.avatarUrl?.resizedImageURL(384)) {
                    ZStack {
                        Theme.accentGradient
                        Image(systemName: "clock.fill")
                            .font(.system(size: 40))
                            .foregroundStyle(.white.opacity(0.8))
                    }
                }
                .frame(width: 120, height: 120)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous))
                .shadow(color: .black.opacity(0.2), radius: 10, y: 4)

                VStack(alignment: .leading, spacing: 6) {
                    Text("最近播放")
                        .font(.system(size: 16, weight: .bold))
                        .lineLimit(3)

                    // 网易云用户信息：头像 + 昵称
                    if let profile = account.profile {
                        HStack(spacing: 6) {
                            CachedAsyncImage(url: profile.avatarUrl?.resizedImageURL(48), animated: false)
                                .frame(width: 18, height: 18)
                                .clipShape(Circle())
                            Text(profile.nickname)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Text("\(tracks.count) 首歌曲 · 网易云云端同步")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var loadingHeader: some View {
        HStack(alignment: .top, spacing: 14) {
            SkeletonView(cornerRadius: Theme.Radius.standard)
                .frame(width: 120, height: 120)

            VStack(alignment: .leading, spacing: 10) {
                SkeletonView(cornerRadius: 4).frame(width: 80, height: 14)
                SkeletonView(cornerRadius: 4).frame(maxWidth: 160, minHeight: 14, maxHeight: 14)
                SkeletonView(cornerRadius: 4).frame(width: 120, height: 14)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    private func load() async {
        isLoading = tracks.isEmpty
        errorMessage = nil
        do {
            tracks = try await NeteaseAPI.recentSongs(limit: 100)
            isLoading = false
        } catch {
            isLoading = false
            if tracks.isEmpty {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - 音乐云盘

struct CloudView: View {
    @State private var items: [CloudSongItem] = []
    @State private var sizeInfo: String?
    @State private var isLoading = true

    @EnvironmentObject private var player: PlayerService

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    if let sizeInfo {
                        Text(sizeInfo)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        player.play(tracks: tracks, source: .cloud, context: .cloud)
                    } label: {
                        Label("播放全部", systemImage: "play.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(Theme.accentGradient, in: Capsule())
                    }
                    .buttonStyle(.pressable)
                    .disabled(items.isEmpty)
                }
                .padding(.horizontal, Theme.Layout.contentInset)
                .padding(.top, 12)

                if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 300)
                } else if items.isEmpty {
                    EmptyStateView(icon: "icloud", title: "云盘还没有歌曲",
                                   subtitle: "在网易云音乐客户端上传的歌曲会出现在这里")
                        .frame(minHeight: 300)
                } else {
                    TrackListView(tracks: tracks, style: .compact, source: .cloud, context: .cloud)
                        .padding(.horizontal, Theme.Layout.contentInset - 10)
                }
                PlayerClearanceSpacer()
            }
        }
        .navigationTitle("音乐云盘")
        .task {
            if items.isEmpty {
                await load()
            }
        }
    }

    private var tracks: [Track] {
        items.compactMap(\.simpleSong)
    }

    private func load() async {
        isLoading = items.isEmpty
        if let response = try? await NeteaseAPI.cloudSongs() {
            items = response.data ?? []
            if let size = response.size, let max = response.maxSize, max > 0 {
                let used = String(format: "%.1f", Double(size) / 1_073_741_824)
                let total = String(format: "%.0f", Double(max) / 1_073_741_824)
                sizeInfo = String(localized: "已使用 \(used) GB / \(total) GB")
            }
        }
        isLoading = false
    }
}
