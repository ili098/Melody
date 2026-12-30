import SwiftUI
#if os(iOS)
import UIKit
#endif

/// 搜索来源：网易云音乐 / Apple Music 公开目录。
enum SearchCatalogSource: String, CaseIterable, Identifiable {
    case netease
    case appleMusic

    var id: String { rawValue }
    var title: String {
        switch self {
        case .netease: return "网易云音乐"
        case .appleMusic: return "Apple Music"
        }
    }
}

@MainActor
final class SearchViewModel: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case all = "综合"
        case songs = "单曲"
        case artists = "歌手"
        case albums = "专辑"
        case playlists = "歌单"
        case podcasts = "播客"

        var id: String { rawValue }
    }

    private static let sourceKey = "settings.search.catalog"
    var query: String
    /// 当前搜索来源。切到 Apple Music 时只有单曲 / 歌手 / 专辑三个页签。
    @Published var source: SearchCatalogSource = .netease
    /// 进来先看单曲。分段控制里已经没有「综合」入口，`.all` 的聚合
    /// 加载分支保留着，只是没有任何 UI 能切过去。
    @Published var tab: Tab = .songs
    @Published var songs: [Track] = []
    @Published var artists: [ArtistSummary] = []
    @Published var albums: [AlbumSummary] = []
    @Published var playlists: [PlaylistSummary] = []
    @Published var podcasts: [PodcastRadio] = []
    @Published var loadedTabs: Set<Tab> = []
    @Published private var loadingTabs: Set<Tab> = []
    /// 搜索联想词。输入框变化时拉一次，点一条就替换搜索词并走正式搜索。
    @Published var suggestions: [String] = []
    @Published var isShowingSuggestions = false
    private var suggestionGeneration = 0
    /// Bumped on every query change so responses to an older query are dropped.
    private var generation = 0

    var isLoading: Bool { !loadingTabs.isEmpty }

    init(query: String) {
        self.query = query
        let saved = UserDefaults.standard.string(forKey: Self.sourceKey)
        self.source = SearchCatalogSource(rawValue: saved ?? "") ?? .netease
    }

    var availableTabs: [Tab] {
        if source == .appleMusic {
            return [.songs, .artists, .albums]
        }
        return Tab.allCases.filter { $0 != .all }
    }

    func setSource(_ newSource: SearchCatalogSource) {
        guard newSource != source else { return }
        source = newSource
        UserDefaults.standard.set(newSource.rawValue, forKey: Self.sourceKey)
        generation &+= 1
        loadedTabs.removeAll()
        loadingTabs.removeAll()
        songs = []
        artists = []
        albums = []
        playlists = []
        podcasts = []
        if !availableTabs.contains(tab) { tab = .songs }
    }

    func setQuery(_ newQuery: String) {
        guard newQuery != query else { return }
        query = newQuery
        generation &+= 1
        loadedTabs.removeAll()
        loadingTabs.removeAll()
        songs = []
        artists = []
        albums = []
        playlists = []
        podcasts = []
    }

    /// 拉一次联想词。返回时如果输入框已经又变了，这批结果直接丢掉。
    func loadSuggestions(for text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard source == .netease, !trimmed.isEmpty else {
            suggestions = []
            return
        }
        suggestionGeneration &+= 1
        let requestGeneration = suggestionGeneration
        let items = (try? await MusicAPI.searchKeywordSuggest(trimmed)) ?? []
        guard suggestionGeneration == requestGeneration else { return }
        suggestions = Array(items.prefix(12))
    }

    func dismissSuggestions() {
        isShowingSuggestions = false
        suggestions = []
    }

    func load(tab: Tab) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !loadedTabs.contains(tab) else { return }
        let requestGeneration = generation
        loadedTabs.insert(tab)
        loadingTabs.insert(tab)
        defer {
            if generation == requestGeneration { loadingTabs.remove(tab) }
        }

        if source == .appleMusic {
            await loadAppleMusic(tab: tab, trimmed: trimmed, requestGeneration: requestGeneration)
            return
        }

        // A failed request leaves the tab unloaded so submitting again retries
        // instead of keeping an empty result for this query.
        switch tab {
        case .all:
            async let songsTask = try? MusicAPI.search(trimmed, type: .songs, limit: 12)
            async let artistsTask = try? MusicAPI.search(trimmed, type: .artists, limit: 10)
            async let albumsTask = try? MusicAPI.search(trimmed, type: .albums, limit: 10)
            async let playlistsTask = try? MusicAPI.search(trimmed, type: .playlists, limit: 10)
            let (songResult, artistResult, albumResult, playlistResult) =
                await (songsTask, artistsTask, albumsTask, playlistsTask)
            guard generation == requestGeneration else { return }
            songs = songResult?.songs ?? []
            artists = artistResult?.artists ?? []
            albums = albumResult?.albums ?? []
            playlists = playlistResult?.playlists ?? []
            if songResult == nil || artistResult == nil || albumResult == nil || playlistResult == nil {
                loadedTabs.remove(tab)
            }
        case .songs:
            let result = try? await MusicAPI.search(trimmed, type: .songs, limit: 100)
            guard generation == requestGeneration else { return }
            if let result { songs = result.songs ?? songs } else { loadedTabs.remove(tab) }
        case .artists:
            let result = try? await MusicAPI.search(trimmed, type: .artists, limit: 50)
            guard generation == requestGeneration else { return }
            if let result { artists = result.artists ?? artists } else { loadedTabs.remove(tab) }
        case .albums:
            let result = try? await MusicAPI.search(trimmed, type: .albums, limit: 50)
            guard generation == requestGeneration else { return }
            if let result { albums = result.albums ?? albums } else { loadedTabs.remove(tab) }
        case .playlists:
            let result = try? await MusicAPI.search(trimmed, type: .playlists, limit: 50)
            guard generation == requestGeneration else { return }
            if let result { playlists = result.playlists ?? playlists } else { loadedTabs.remove(tab) }
        case .podcasts:
            let result = try? await MusicAPI.searchRadios(trimmed, limit: 50)
            guard generation == requestGeneration else { return }
            if let result { podcasts = result.radios } else { loadedTabs.remove(tab) }
        }
    }

    /// Apple Music 公开目录搜索（amp-api）：单曲 / 歌手 / 专辑。
    private func loadAppleMusic(tab: Tab, trimmed: String, requestGeneration: Int) async {
        switch tab {
        case .songs:
            let items = await AppleMusicCatalog.searchSongs(trimmed, limit: 25)
            guard generation == requestGeneration else { return }
            songs = items.compactMap { AppleMusicCatalog.track(from: $0) }
        case .artists:
            let items = await AppleMusicCatalog.searchArtists(trimmed, limit: 25)
            guard generation == requestGeneration else { return }
            artists = items.compactMap { AppleMusicCatalog.artistSummary(from: $0) }
        case .albums:
            let items = await AppleMusicCatalog.searchAlbums(trimmed, limit: 25)
            guard generation == requestGeneration else { return }
            albums = items.compactMap { AppleMusicCatalog.albumSummary(from: $0) }
        default:
            break
        }
    }
}

struct SearchView: View {
    @StateObject private var model: SearchViewModel
    @State private var searchText: String = ""
    /// 点联想词后收起键盘。iOS 15+ 的 searchable 环境值。
    @Environment(\.dismissSearch) private var dismissSearch
    @Environment(\.colorScheme) private var colorScheme

    init(query: String) {
        _model = StateObject(wrappedValue: SearchViewModel(query: query))
        _searchText = State(initialValue: query)
    }

    var body: some View {
        Group {
            #if os(iOS)
            if model.isShowingSuggestions {
                // 一开始就接管，不等联想请求回来；否则旧结果会先闪一下，
                // 看起来像「先搜了一次歌，再弹联想」。
                suggestionList
            } else {
                searchContent
            }
            #else
            searchContent
            #endif
        }
        #if os(iOS)
        // iPad enters SearchView from the sidebar, where the desktop window
        // toolbar search field is unavailable. On macOS, MainWindow owns the
        // only search field and navigates here with its submitted query.
        // Keep the field pinned under the title. The default drawer collapses
        // until the page scrolls, and the empty search page has nothing to
        // scroll, so the field stayed hidden on the iPhone Search tab.
        .searchable(
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "搜索歌曲、歌手、专辑、歌单"
        )
        // 搜索范围用系统的 search scopes：iOS 26 上它本身就是一条液态
        // 玻璃胶囊，选中项是白色滑块，和系统搜索栏同一套材质。还没输入
        // 搜索词时这条胶囊用来切换搜索来源（Apple Music / 网易云音乐），
        // 搜索后切回结果页签。
        .searchScopes(scopeSelection) {
            if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ForEach(SearchCatalogSource.allCases) { source in
                    Text(source.title).tag(SearchScopeTag.source(source))
                }
            } else {
                ForEach(model.availableTabs) { tab in
                    Text(LocalizedStringKey(tab.rawValue)).tag(SearchScopeTag.tab(tab))
                }
            }
        }
        .onSubmit(of: .search) {
            // 提交才真正搜一次；打字过程中只出联想词，不再边打边搜。
            model.dismissSuggestions()
            model.setQuery(searchText)
            Task { await model.load(tab: model.tab) }
        }
        .onChange(of: searchText) { newValue in
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            // 刚点过联想词时 searchText 与 query 相等，不要把联想面板
            // 又弹回来。
            model.isShowingSuggestions = model.source == .netease
                && !trimmed.isEmpty && trimmed != model.query
            model.suggestions = []
            guard model.isShowingSuggestions else { return }
            Task {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard searchText == newValue else { return }
                await model.loadSuggestions(for: newValue)
            }
        }
        #endif
        .pageLargeTitle(verbatim: searchText.isEmpty ? "搜索" : String(localized: "搜索：\(searchText)"))
        .task(id: "\(model.source.rawValue)-\(model.tab.rawValue)") {
            await model.load(tab: model.tab)
        }
    }

    /// `.searchScopes` 的选中值：空搜索词时是搜索来源，有搜索词时是结果页签。
    private enum SearchScopeTag: Hashable {
        case source(SearchCatalogSource)
        case tab(SearchViewModel.Tab)
    }

    private var scopeSelection: Binding<SearchScopeTag> {
        Binding(
            get: {
                if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return .source(model.source)
                }
                return .tab(model.tab)
            },
            set: { value in
                switch value {
                case .source(let source):
                    model.setSource(source)
                case .tab(let tab):
                    model.tab = tab
                }
            }
        )
    }

    private var sourceBinding: Binding<SearchCatalogSource> {
        Binding(
            get: { model.source },
            set: { model.setSource($0) }
        )
    }

    /// 搜索联想词列表：点一条就填进搜索框并立刻搜索。
    @ViewBuilder
    private var suggestionList: some View {
        if model.suggestions.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
        List {
            ForEach(model.suggestions, id: \.self) { suggestion in
                Button {
                    pickSuggestion(suggestion)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 13, weight: .medium))
                            // 深色下用半透明白，浅色下才是黑色；纯黑在
                            // 深色列表里等于消失。
                            .foregroundStyle(
                                colorScheme == .dark
                                    ? Color.white.opacity(0.55)
                                    : Color.black)
                        Text(suggestion)
                            .lineLimit(1)
                            // 深色下别压成灰字，接近正文亮度但仍低于主标题。
                            .foregroundStyle(
                                colorScheme == .dark
                                    ? Color.white.opacity(0.92)
                                    : Color.secondary)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                    .padding(.vertical, 2)
                }
                .buttonStyle(.plain)
                // 和 search scopes 胶囊同一条左边距：放大镜不缩进、
                // 搜索结果不对齐的事不再出现。
                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
            }
        }
        .listStyle(.plain)
        }
    }

    private func pickSuggestion(_ suggestion: String) {
        model.dismissSuggestions()
        // 先写 query 再写 searchText：onChange 里两者相等，
        // 就不会把联想面板再次打开。
        model.setQuery(suggestion)
        // 绑定写入 + 底层搜索输入框强写，双保险：SwiftUI 在搜索框
        // 失焦后可能不同步绑定文本到 UISearchBar，直接把字写进
        // UISearchTextField 就和手打上去的一模一样。延迟收键盘，让
        // 文字先在激活状态下上屏。
        searchText = suggestion
        forceSearchFieldText(suggestion)
        #if os(iOS)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        #endif
        Task { await model.load(tab: model.tab) }
    }

    /// 把文字直接写进当前界面上的搜索输入框（等同手打）
    private func forceSearchFieldText(_ text: String) {
        #if os(iOS)
        for scene in UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows {
                writeSearchField(text: text, in: window)
            }
        }
        #endif
    }

    #if os(iOS)
    private func writeSearchField(text: String, in view: UIView) {
        if let field = view as? UISearchTextField {
            field.text = text
            field.sendActions(for: .editingChanged)
            return
        }
        for sub in view.subviews {
            writeSearchField(text: text, in: sub)
        }
    }
    #endif

    @ViewBuilder
    private var searchContent: some View {
        #if os(macOS)
        if model.tab == .songs, !searchText.trimmingCharacters(in: .whitespaces).isEmpty {
            TrackListScrollView(trackIDs: model.songs.map(\.id)) {
                VStack(spacing: 20) {
                    tabPicker
                        .padding(.horizontal, Theme.Layout.contentInset)
                        .padding(.top, 12)
                    if model.isLoading && currentEmpty {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 300)
                    }
                }
            } rows: { layout in
                TrackListView(tracks: model.songs, layout: layout)
                    .padding(.horizontal, Theme.Layout.contentInset - 10)
            } footer: {
                PlayerClearanceSpacer()
            }
        } else {
            mixedResults.clipped()
        }
        #else
        mixedResults
        #endif
    }

    private var mixedResults: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if !searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                    #if os(macOS)
                    tabPicker
                        .padding(.horizontal, Theme.Layout.contentInset)
                        .padding(.top, 12)
                    #endif

                    if model.isLoading && currentEmpty {
                        ProgressView()
                            .frame(maxWidth: .infinity, minHeight: 300)
                    } else {
                        tabContent
                    }
                } else {
                    VStack(spacing: 16) {
                        #if os(macOS)
                        Picker("", selection: sourceBinding) {
                            ForEach(SearchCatalogSource.allCases) { source in
                                Text(source.title).tag(source)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 320)
                        #endif
                        emptySearchPrompt
                    }
                }
                PlayerClearanceSpacer()
            }
            #if os(iOS)
            // iOS 26 的 search scopes 胶囊直接压着内容，首行几乎贴着它。
            // 只让出 8pt：再多会把结果整体推低，滚动区显得空。
            .padding(.top, 8)
            #endif
        }
    }

    /// 分段控制。「综合」不再出现，只留单曲/歌手/专辑/歌单；
    /// `Tab.all` 与它的聚合加载分支原样保留，只是没有入口能切过去。
    private var tabPicker: some View {
        Picker("", selection: $model.tab) {
            ForEach(model.availableTabs) { tab in
                Text(LocalizedStringKey(tab.rawValue)).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    /// 搜索框下面那条固定的分段控制。
    ///
    /// 控件本身用系统 `.segmented`，外套只垫一层材质当衬底：玻璃是透明的，
    /// 没有衬底时结果列表会从胶囊里透出来。放在 `safeAreaInset(.top)` 里，
    /// 滚动时不再跟着结果列表一起滚走。
    @ViewBuilder
    private var pinnedTabPicker: some View {
        if !searchText.trimmingCharacters(in: .whitespaces).isEmpty {
            tabPicker
                .padding(.horizontal, Theme.Layout.contentInset)
                .padding(.vertical, 8)
                .background {
                    // iOS 26 的系统分段控件本身就是透明玻璃，搜索结果会
                    // 直接从控件底下穿过去，字叠字看着一片糊。垫一层材质
                    // 只负责把背后的内容糊掉，控件仍然用系统的 segmented。
                    Rectangle()
                        .fill(.regularMaterial)
                        .ignoresSafeArea(edges: .top)
                }
        }
    }

    private var emptySearchPrompt: some View {
        VStack(spacing: 16) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(.tertiary)
                .padding(.top, 60)
            Text("探索海量华语流行与经典音乐")
                .font(.headline)
                .foregroundStyle(.secondary)
            Text("输入歌曲名称、歌手名或歌单关键字开始搜索")
                .font(.subheadline)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 32)
    }

    private var currentEmpty: Bool {
        switch model.tab {
        case .all: return model.songs.isEmpty && model.artists.isEmpty
        case .songs: return model.songs.isEmpty
        case .artists: return model.artists.isEmpty
        case .albums: return model.albums.isEmpty
        case .playlists: return model.playlists.isEmpty
        case .podcasts: return model.podcasts.isEmpty
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch model.tab {
        case .all:
            if !model.songs.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: "单曲") {
                        model.tab = .songs
                    }
                    .padding(.horizontal, Theme.Layout.contentInset)
                    TrackListView(tracks: Array(model.songs.prefix(6)))
                        .padding(.horizontal, Theme.Layout.contentInset - 10)
                }
            }
            if !model.artists.isEmpty {
                Shelf(title: "歌手", seeAll: { model.tab = .artists }) {
                    artistCards(model.artists.prefix(8))
                }
            }
            if !model.albums.isEmpty {
                Shelf(title: "专辑", seeAll: { model.tab = .albums }) {
                    albumCards(model.albums.prefix(8))
                }
            }
            if !model.playlists.isEmpty {
                Shelf(title: "歌单", seeAll: { model.tab = .playlists }) {
                    playlistCards(model.playlists.prefix(8))
                }
            }
            if currentEmpty, !model.isLoading {
                EmptyStateView(icon: "magnifyingglass", title: "没有找到相关结果")
                    .frame(minHeight: 300)
            }
        case .songs:
            TrackListView(tracks: model.songs)
                .padding(.horizontal, Theme.Layout.contentInset - 10)
        case .artists:
            CardGrid(minWidth: 140) {
                artistCards(model.artists)
            }
            .padding(.horizontal, Theme.Layout.contentInset)
        case .albums:
            CardGrid {
                albumCards(model.albums)
            }
            .padding(.horizontal, Theme.Layout.contentInset)
        case .playlists:
            CardGrid {
                playlistCards(model.playlists)
            }
            .padding(.horizontal, Theme.Layout.contentInset)
        case .podcasts:
            CardGrid(minWidth: 150) {
                ForEach(model.podcasts) { radio in
                    // 和专辑一样走导航 push（系统返回 + 左滑），不弹 sheet。
                    NavigationLink(value: Destination.podcastRadio(radio.id)) {
                        PodcastCard(radio: radio)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, Theme.Layout.contentInset)
        }
    }

    private func artistCards(_ items: some Collection<ArtistSummary>) -> some View {
        ForEach(Array(items)) { artist in
            // 整条栈是 NavigationStack(path:)，这里必须走 value 形式。
            // 混用 view 形式的链接时，这个页面不在 path 里，后续再按
            // value 追加专辑会让 SwiftUI 用 path 重建栈，表现就是
            // 「进专辑又盖出一层歌手页」。
            NavigationLink(value: Destination.artist(artist.id)) {
                VStack(spacing: 10) {
                    CachedAsyncImage(url: artist.picUrl?.resizedImageURL(256))
                        .frame(width: 128, height: 128)
                        .clipShape(Circle())
                    Text(artist.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .frame(width: 140)
            }
            .buttonStyle(.plain)
        }
    }

    private func albumCards(_ items: some Collection<AlbumSummary>) -> some View {
        ForEach(Array(items)) { album in
            NavigationLink(value: Destination.album(album.id)) {
                CoverCardBody(
                    coverURL: album.picUrl?.resizedImageURL(384),
                    title: album.name,
                    subtitle: album.artistName
                )
            }
            .buttonStyle(.plain)
        }
    }

    private func playlistCards(_ items: some Collection<PlaylistSummary>) -> some View {
        ForEach(Array(items)) { playlist in
            NavigationLink(value: Destination.playlist(playlist.id)) {
                CoverCardBody(
                    coverURL: playlist.coverURL?.resizedImageURL(384),
                    title: playlist.name,
                    playCount: playlist.playCount
                )
            }
            .buttonStyle(.plain)
        }
    }
}

