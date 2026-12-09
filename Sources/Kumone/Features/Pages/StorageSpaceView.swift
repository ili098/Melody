import SwiftUI

@MainActor
struct StorageSpaceView: View {
    let onManageDownloads: () -> Void
    @StateObject private var model = StorageSpaceModel()
    @EnvironmentObject private var settings: SettingsManager
    #if os(iOS)
    @State private var automaticLimitMB: Int?
    #endif
    @Environment(\.scenePhase) private var scenePhase
    @State private var motionCoverBytes: Int64 = 0
    @State private var clearingMotionCover = false

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    if let capacity = model.snapshot?.device {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(deviceName).font(.headline)
                                Spacer()
                                capacityText(capacity)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(deviceName).font(.headline)
                                capacityText(capacity)
                            }
                        }
                        StorageCapacityBar(capacity: capacity, appBytes: model.snapshot?.appBytes ?? 0)
                    } else if model.isLoading {
                        HStack { ProgressView(); Text("正在计算存储空间…").foregroundStyle(.secondary) }
                    } else {
                        Text("暂时无法读取设备容量").foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            Section {
                LabeledContent(model.snapshot?.partial == true ? String(localized: "已统计的 Kumone 占用") : String(localized: "Kumone 占用")) {
                    Text(model.snapshot.map { format($0.appBytes) } ?? "—")
                        .font(.body.weight(.semibold)).monospacedDigit()
                }
            }

            Section {
                usageRow("图片缓存", icon: "photo.on.rectangle", category: .imageCache)
                Button(role: .destructive) { Task { await model.clear(.imageCache) } } label: {
                    HStack {
                        Text("清除图片缓存")
                        if model.clearingCategory == .imageCache { Spacer(); ProgressView().controlSize(.small) }
                    }
                }
                    .disabled(busy || (model.snapshot?[.imageCache] ?? 0) == 0)
            } footer: {
                Text("清除后保留已下载歌曲的封面。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section {
                HStack {
                    Label("动态封面", systemImage: "sparkles.tv")
                    Spacer()
                    Text(format(motionCoverBytes)).monospacedDigit().foregroundStyle(.secondary)
                }
                Button(role: .destructive) {
                    clearingMotionCover = true
                    Task.detached {
                        MotionCoverCache.clear()
                        let size = MotionCoverCache.totalBytes()
                        await MainActor.run {
                            motionCoverBytes = size
                            clearingMotionCover = false
                        }
                    }
                } label: {
                    HStack {
                        Text("清除动态封面")
                        if clearingMotionCover { Spacer(); ProgressView().controlSize(.small) }
                    }
                }
                    .disabled(busy || clearingMotionCover || motionCoverBytes == 0)
            } footer: {
                Text("Apple Music 官方动图短片的本地缓存（每部 ≤20 MB，总量上限 200 MB，超出按最久未用自动淘汰）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section {
                usageRow("歌曲缓存", icon: "music.note", category: .musicCache)
                // 播放链路不再参与歌曲缓存（读也不读），这里只保留清理入口，
                // 用于冲掉历史版本遗留的缓存文件。
                Button(role: .destructive) { Task { await model.clear(.musicCache) } } label: {
                    HStack {
                        Text("清除歌曲缓存")
                        if model.clearingCategory == .musicCache { Spacer(); ProgressView().controlSize(.small) }
                    }
                }
                    .disabled(busy || (model.snapshot?[.musicCache] ?? 0) == 0)
            } footer: {
                Text("播放不再写入歌曲缓存；这里是历史版本遗留的条目，可手动清除。已下载的音乐不在此列。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section {
                Button(action: onManageDownloads) {
                    HStack {
                        Label("已下载", systemImage: "arrow.down.circle")
                        Spacer()
                        Text(size(.downloads)).foregroundStyle(.secondary).monospacedDigit()
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .foregroundStyle(.primary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } footer: {
                if let other = model.snapshot?.otherAccountDownloads, other > 0 {
                    Text("其他账号的下载占用 \(format(other))。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            Section {
                usageRow("应用数据", icon: "internaldrive", category: .appData)
            } footer: {
                Text("应用、歌词、离线封面与账号资料。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let message = model.message ?? (model.snapshot?.partial == true ? String(localized: "部分存储信息不可用") : nil) {
                Section { Text(message).font(.footnote).foregroundStyle(.secondary).accessibilityAddTraits(.updatesFrequently) }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("存储空间")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task(id: scenePhase) {
            if scenePhase == .active, !model.isClearing {
                motionCoverBytes = await Task.detached { MotionCoverCache.totalBytes() }.value
                await model.reload()
            }
        }
        #if os(macOS)
        .onChange(of: settings.audioCacheLimit) { _, _ in
            Task { await model.reload() }
        }
        #else
        .task(id: [settings.enableAudioCache ? (settings.audioCacheAutomatic ? -1 : settings.audioCacheSizeMB) : 0]) {
            guard settings.enableAudioCache else { await DownloadManager.shared.refreshCachedTracks(); return }
            let limit = await settings.effectiveAudioCacheSizeMB(refresh: true)
            automaticLimitMB = settings.audioCacheAutomatic ? limit : nil
            try? await AudioCache.shared.enforce(maximumSizeMB: limit)
            await DownloadManager.shared.refreshCachedTracks()
            await model.reload()
        }
        #endif
    }

    private var busy: Bool { model.isLoading || model.isClearing }
    #if os(iOS)
    /// Tag 0 is the automatic limit; the rest are megabytes.
    private var cacheLimitSelection: Binding<Int> {
        Binding(get: { settings.audioCacheAutomatic ? 0 : settings.audioCacheSizeMB },
                set: { value in
                    if value == 0 { settings.audioCacheAutomatic = true }
                    else { settings.audioCacheAutomatic = false; settings.audioCacheSizeMB = value }
                })
    }
    private var manualCacheLimitsMB: [Int] {
        var sizes = [500, 1_000, 2_000, 5_000, 10_000]
        // A size chosen on the old slider stays selectable until it is changed.
        if !settings.audioCacheAutomatic, !sizes.contains(settings.audioCacheSizeMB) {
            sizes.append(settings.audioCacheSizeMB)
            sizes.sort()
        }
        return sizes
    }
    #endif
    private var deviceName: String {
        #if os(macOS)
        return "Mac"
        #else
        return UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #endif
    }
    private func size(_ category: StorageCategory) -> String {
        guard let snapshot = model.snapshot, !snapshot.unavailableCategories.contains(category) else { return "—" }
        return format(snapshot[category])
    }
    private func format(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
    private func capacityText(_ capacity: DeviceStorageCapacity) -> some View {
        Text("已用 \(format(capacity.used))，共 \(format(capacity.total))")
            .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
    }
    private func usageRow(_ title: LocalizedStringKey, icon: String, category: StorageCategory) -> some View {
        LabeledContent {
            Text(size(category)).monospacedDigit().foregroundStyle(.secondary)
        } label: { Label(title, systemImage: icon) }
    }
}
