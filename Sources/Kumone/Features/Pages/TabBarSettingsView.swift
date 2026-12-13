#if os(iOS)
import SwiftUI

/// 底部栏显示哪些标签。
///
/// 「我的」不允许隐藏：账号、下载、歌单都在那里，藏掉之后新用户会找不到入口。
@MainActor
final class TabBarSettings: ObservableObject {
    static let shared = TabBarSettings()

    private static let key = "settings.tabBar.hidden"

    @Published private(set) var hidden: Set<IOSTab> = []

    private init() {
        let raw = UserDefaults.standard.stringArray(forKey: Self.key) ?? []
        hidden = Set(raw.compactMap(IOSTab.init(rawValue:)))
    }

    func isHidden(_ tab: IOSTab) -> Bool {
        hidden.contains(tab)
    }

    /// 「我的」是固定项，传进来也直接忽略。
    func setHidden(_ isHidden: Bool, for tab: IOSTab) {
        guard tab != .library else { return }
        if isHidden {
            hidden.insert(tab)
        } else {
            hidden.remove(tab)
        }
        UserDefaults.standard.set(hidden.map(\.rawValue), forKey: Self.key)
    }

    func reset() {
        hidden.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.key)
    }

    var visibleTabs: [IOSTab] {
        IOSTab.allCases.filter { !hidden.contains($0) }
    }
}

extension IOSTab {
    var title: String {
        switch self {
        case .home: return String(localized: "推荐")
        case .explore: return String(localized: "精选")
        case .podcasts: return String(localized: "播客")
        case .fm: return String(localized: "漫游")
        case .search: return String(localized: "搜索")
        case .library: return String(localized: "我的")
        }
    }

    var icon: String {
        switch self {
        case .home: return "house"
        case .explore: return "square.grid.2x2"
        case .podcasts: return "mic.fill"
        case .fm: return "wave.3.right.circle"
        case .search: return "magnifyingglass"
        case .library: return "person.crop.circle"
        }
    }

    var canHide: Bool { self != .library }
}

/// 设置 → 外观 → 底部栏。
struct TabBarSettingsView: View {
    @ObservedObject private var tabBar = TabBarSettings.shared

    var body: some View {
        Form {
            Section {
                ForEach(IOSTab.allCases, id: \.self) { tab in
                    Toggle(isOn: Binding(
                        get: { !tabBar.isHidden(tab) },
                        set: { tabBar.setHidden(!$0, for: tab) }
                    )) {
                        Label {
                            Text(tab.title)
                        } icon: {
                            Image(systemName: tab.icon)
                                .foregroundStyle(tabBar.isHidden(tab) ? Color.secondary : Theme.accent)
                        }
                    }
                    .disabled(!tab.canHide)
                }
            } header: {
                Text("显示的标签")
            } footer: {
                Text("「我的」是账号、下载和歌单的入口，不能隐藏。隐藏当前正在浏览的标签后会自动切到第一个可见标签。")
            }

            Section {
                Button("恢复默认") {
                    withAnimation(AppAnimation.standard) { tabBar.reset() }
                }
                .disabled(tabBar.hidden.isEmpty)
            } footer: {
                Text("至少保留「我的」一个标签，其余四个都可以关。")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("底部栏")
        .navigationBarTitleDisplayMode(.inline)
    }
}
#endif
