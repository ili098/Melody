import SwiftUI

///
struct CachedMusicView: View {
    @ObservedObject private var player = PlayerService.shared
    @ObservedObject private var settings = SettingsManager.shared
    @State private var rows: [Row] = []
    @State private var isLoading = true
    @State private var confirmClear = false

    private static let limitOptionsGB = [2, 4, 6, 8]
    private static let bytesPerGB: Int64 = 1_073_741_824

    struct Row: Identifiable {
        let trackID: Int
        let track: Track?
        let files: [EngineAudioCache.CachedFile]

        var id: Int { trackID }
        var bytes: Int64 { files.reduce(0) { $0 + $1.size } }
        var current: EngineAudioCache.CachedFile? { files.first }
    }

    var body: some View {
        List {
            Section {
                Picker("缓存上限", selection: limitBinding) {
                    ForEach(limitOptions, id: \.self) { gb in
                        Text("\(gb) GB").tag(gb)
                    }
                }
                .pickerStyle(.menu)
            } header: {
                Text("上限")
            } footer: {
                Text("当前占用 \(size(totalBytes))。超过上限时按最久未播放自动清理。")
            }

            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 200)
            } else if rows.isEmpty {
                EmptyStateView(icon: "internaldrive",
                               title: "还没有播放缓存",
                               subtitle: "播放任意歌曲时，整首音频会自动留在本机，下次播放直接命中")
                    .frame(maxWidth: .infinity, minHeight: 240)
                    .listRowSeparator(.hidden)
            } else {
                Section {
                    ForEach(rows) { row in
                        Button {
                            play(row)
                        } label: {
                            rowLabel(row)
                        }
                        .buttonStyle(.plain)
                        .disabled(row.track == nil)
                        .swipeActions {
                            Button(role: .destructive) {
                                remove(row)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                } header: {
                    Text("\(rows.count) 首 · \(size(totalBytes))")
                } footer: {
                    Text("这些是播放时自动留下的整首音频。再次播放同一首歌会直接读缓存，不再请求音源；超过上限时按最久未播放自动清理。")
                }
            }
        }
        .navigationTitle("缓存管理")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if !rows.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button("清空", role: .destructive) { confirmClear = true }
                }
            }
        }
        .alert("清空全部播放缓存？", isPresented: $confirmClear) {
            Button("清空", role: .destructive) { clearAll() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只删除自动缓存的音频，已下载的歌曲不受影响。")
        }
        .task { await reload() }
    }

    private var totalBytes: Int64 { rows.reduce(0) { $0 + $1.bytes } }

    private var limitGB: Int {
        let value = Int((Double(settings.audioCacheLimit) / Double(Self.bytesPerGB)).rounded())
        return max(1, value)
    }

    private var limitOptions: [Int] {
        var options = Self.limitOptionsGB
        if !options.contains(limitGB) {
            options.append(limitGB)
            options.sort()
        }
        return options
    }

    private var limitBinding: Binding<Int> {
        Binding(
            get: { limitGB },
            set: { settings.audioCacheLimit = Int64($0) * Self.bytesPerGB })
    }

    private func rowLabel(_ row: Row) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "internaldrive")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.track?.name ?? "未知曲目 \(row.trackID)")
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subtitle(row))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(size(row.bytes))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }

    private func subtitle(_ row: Row) -> String {
        let artist = row.track?.artistNames ?? ""
        let quality = row.files.count > 1
            ? "\(row.files.count) 个档位"
            : (row.current.map { "\($0.level) · \($0.fileExtension.uppercased())" } ?? "—")
        return artist.isEmpty ? quality : "\(artist) · \(quality)"
    }

    private func play(_ row: Row) {
        guard let track = row.track else { return }
        player.play(tracks: [track], source: .none)
    }

    private func remove(_ row: Row) {
        Task {
            _ = await EngineAudioCache.shared.removeCachedFiles(trackID: row.trackID)
            await reload()
        }
    }

    private func clearAll() {
        let ids = rows.map(\.trackID)
        Task {
            for id in ids {
                _ = await EngineAudioCache.shared.removeCachedFiles(trackID: id)
            }
            await reload()
        }
    }

    private func reload() async {
        let files = await EngineAudioCache.shared.cachedFiles()
        let grouped = Dictionary(grouping: files, by: \.trackID)
        let ids = Set(grouped.keys)
        PlaybackCacheCatalog.shared.prune(keeping: ids)
        let tracks = PlaybackCacheCatalog.shared.tracks(ids: ids)
        rows = grouped.map { id, files in
            Row(trackID: id, track: tracks[id],
                files: files.sorted { $0.modified > $1.modified })
        }
        .sorted { lhs, rhs in
            (lhs.track?.name ?? "") .localizedStandardCompare(rhs.track?.name ?? "") == .orderedAscending
        }
        isLoading = false
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
