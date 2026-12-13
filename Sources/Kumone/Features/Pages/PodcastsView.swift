#if os(iOS)
import SwiftUI

/// 播客：精选 / 热门 / 我的，点进去是节目列表，整档或单集都能直接播。
/// 节目音频走官方音源（`Track.programID` 会让播放器跳过 LX）。
@MainActor
final class PodcastsStore: ObservableObject {
    enum Phase: Equatable {
        case idle, loading, loaded
        case failed(String)
    }

    @Published private(set) var featured: [PodcastRadio] = []
    @Published private(set) var hot: [PodcastRadio] = []
    @Published private(set) var subscribed: [PodcastRadio] = []
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var subscribedError: String?

    func load(loggedIn: Bool) async {
        if case .loading = phase { return }
        if case .loaded = phase, !featured.isEmpty { return }
        phase = .loading
        async let recommended = try? MusicAPI.recommendedRadios()
        async let popular = try? MusicAPI.hotRadios(limit: 30)
        let (rec, hotList) = await (recommended, popular)
        featured = rec ?? []
        hot = hotList?.djRadios ?? []
        if featured.isEmpty, hot.isEmpty {
            phase = .failed(String(localized: "播客加载失败"))
            return
        }
        phase = .loaded
        if loggedIn { await loadSubscribed() }
    }

    func loadSubscribed() async {
        do {
            subscribed = try await MusicAPI.subscribedRadios(limit: 30).djRadios
            subscribedError = nil
        } catch {
            subscribedError = error.localizedDescription
        }
    }
}

struct PodcastsView: View {
    @EnvironmentObject private var player: PlayerService
    @EnvironmentObject private var account: AccountStore
    @StateObject private var store = PodcastsStore()
    @Environment(\.dismiss) private var dismiss
    @State private var section: Section = .featured

    enum Section: String, CaseIterable, Identifiable {
        case featured = "精选"
        case hot = "热门"
        case mine = "我的"
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("", selection: $section) {
                        ForEach(Section.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)

                    switch store.phase {
                    case .idle, .loading:
                        ProgressView()
                            .frame(maxWidth: .infinity, minHeight: 220)
                    case .failed(let message):
                        VStack(spacing: 12) {
                            Text(message).foregroundStyle(.secondary)
                            Button("重试") { Task { await store.load(loggedIn: account.isLoggedIn) } }
                        }
                        .frame(maxWidth: .infinity, minHeight: 220)
                    case .loaded:
                        grid(radios)
                    }

                    if section == .mine, let error = store.subscribedError {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 16)
                    }
                }
                .padding(.vertical, 12)
            }
            .navigationTitle("播客")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                await store.load(loggedIn: account.isLoggedIn)
            }
            .onChange(of: account.isLoggedIn) { loggedIn in
                if loggedIn { Task { await store.loadSubscribed() } }
            }
        }
    }

    private var radios: [PodcastRadio] {
        switch section {
        case .featured: return store.featured
        case .hot: return store.hot
        case .mine: return store.subscribed
        }
    }

    private func grid(_ items: [PodcastRadio]) -> some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 14)],
            spacing: 16
        ) {
            ForEach(items) { radio in
                NavigationLink {
                    PodcastDetailView(radio: radio)
                } label: {
                    PodcastCard(radio: radio)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
    }
}

private enum PodcastArtwork {
    static func url(_ raw: String?, size: Int) -> URL? {
        guard let raw, !raw.isEmpty else { return nil }
        return URL(string: raw.resizedImageURL(size) ?? raw)
    }
}

struct PodcastCard: View {
    let radio: PodcastRadio

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            AsyncImage(url: PodcastArtwork.url(radio.picUrl, size: 384)) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Color.secondary.opacity(0.15)
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            Text(radio.name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var subtitle: String {
        if let text = radio.recommendText, !text.isEmpty { return text }
        if let host = radio.dj?.nickname, !host.isEmpty { return host }
        return "\(radio.programCount) 期"
    }
}

struct PodcastDetailView: View {
    let radio: PodcastRadio
    @EnvironmentObject private var player: PlayerService
    @State private var detail: PodcastRadio?
    @State private var programs: [PodcastProgram] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var subscribed: Bool
    @State private var ascending = false

    init(radio: PodcastRadio) {
        self.radio = radio
        _subscribed = State(initialValue: radio.subscribed)
    }

    private var shown: PodcastRadio { detail ?? radio }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if isLoading {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 160)
                } else if let errorMessage {
                    VStack(spacing: 12) {
                        Text(errorMessage).foregroundStyle(.secondary)
                        Button("重试") { Task { await load() } }
                    }
                    .frame(maxWidth: .infinity, minHeight: 160)
                } else {
                    HStack {
                        Button {
                            Task { await setAscending(!ascending) }
                        } label: {
                            Label(ascending ? "最早优先" : "最新优先",
                                  systemImage: "arrow.up.arrow.down")
                                .font(.footnote)
                        }
                        Spacer()
                        if !programs.isEmpty {
                            Button("播放全部") {
                                player.play(tracks: programs.tracks, source: .none)
                            }
                            .font(.footnote.weight(.semibold))
                        }
                    }
                    .padding(.horizontal, 16)

                    LazyVStack(spacing: 0) {
                        ForEach(programs) { program in
                            Button {
                                if let track = program.track {
                                    player.play(tracks: [track], source: .none)
                                }
                            } label: {
                                episodeRow(program)
                            }
                            .buttonStyle(.plain)
                            Divider().padding(.leading, 16)
                        }
                    }
                }
            }
            .padding(.vertical, 12)
        }
        .navigationTitle(shown.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            AsyncImage(url: PodcastArtwork.url(shown.picUrl, size: 384)) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Color.secondary.opacity(0.15)
            }
            .frame(width: 110, height: 110)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 6) {
                Text(shown.name).font(.headline)
                if let host = shown.dj?.nickname, !host.isEmpty {
                    Text(host).font(.caption).foregroundStyle(.secondary)
                }
                Text("\(shown.programCount) 期 · \(formatCount(shown.subCount)) 订阅")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button {
                    Task { await toggleSubscribe() }
                } label: {
                    Text(subscribed ? "已订阅" : "订阅")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(
                            subscribed ? Color.secondary.opacity(0.18) : Color.accentColor,
                            in: Capsule()
                        )
                        .foregroundStyle(subscribed ? Color.primary : Color.white)
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
    }

    private func episodeRow(_ program: PodcastProgram) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(program.name)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                HStack(spacing: 8) {
                    if let date = program.publishedAt {
                        Text(date, style: .date)
                    }
                    Text(durationText(program.duration))
                    if program.isPaid {
                        Text("付费")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "play.circle")
                .font(.title3)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        do {
            async let detailTask = MusicAPI.radioDetail(id: radio.id)
            async let programsTask = MusicAPI.radioPrograms(
                radioID: radio.id, ascending: ascending, limit: 30)
            let (detailValue, programsValue) = try await (detailTask, programsTask)
            detail = detailValue
            programs = programsValue.programs
            subscribed = detailValue.subscribed
        } catch {
            if programs.isEmpty { errorMessage = error.localizedDescription }
        }
        isLoading = false
    }

    private func setAscending(_ value: Bool) async {
        ascending = value
        await load()
    }

    private func toggleSubscribe() async {
        let next = !subscribed
        do {
            try await MusicAPI.subscribeRadio(id: radio.id, subscribe: next)
            subscribed = next
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func durationText(_ duration: TimeInterval) -> String {
        let total = Int(duration.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        if hours > 0 { return "\(hours) 小时 \(minutes) 分" }
        return "\(minutes) 分钟"
    }

    private func formatCount(_ value: Int) -> String {
        if value >= 10_000 { return String(format: "%.1f 万", Double(value) / 10_000) }
        return "\(value)"
    }
}
#endif
