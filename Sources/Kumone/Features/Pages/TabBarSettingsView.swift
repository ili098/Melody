#if os(iOS)
import SwiftUI

/// 底部栏显示哪些标签。
///
/// 「我的」不允许隐藏：账号、下载、歌单都在那里，藏掉之后新用户会找不到入口。
@MainActor
final class TabBarSettings: ObservableObject {
    static let shared = TabBarSettings()

    private static let key = "settings.tabBar.hidden"
    private static let labelsKey = "settings.tabBar.showsLabels"
    private static let blurKey = "settings.tabBar.bottomEdgeBlur"

    @Published private(set) var hidden: Set<IOSTab> = []
    /// 底部栏是否显示标签文字，默认开启。
    @Published var showsTabBarLabels: Bool {
        didSet { UserDefaults.standard.set(showsTabBarLabels, forKey: Self.labelsKey) }
    }
    /// 底部滚动边缘渐变模糊，默认开启。
    @Published var bottomEdgeBlurEnabled: Bool {
        didSet { UserDefaults.standard.set(bottomEdgeBlurEnabled, forKey: Self.blurKey) }
    }

    private init() {
        let defaults = UserDefaults.standard
        let raw = defaults.stringArray(forKey: Self.key) ?? []
        hidden = Set(raw.compactMap(IOSTab.init(rawValue:)))
        showsTabBarLabels = defaults.object(forKey: Self.labelsKey) as? Bool ?? true
        bottomEdgeBlurEnabled = defaults.object(forKey: Self.blurKey) as? Bool ?? true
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
        showsTabBarLabels = true
        bottomEdgeBlurEnabled = true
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
        case .fm: return String(localized: "漫游")
        case .search: return String(localized: "搜索")
        case .library: return String(localized: "我的")
        }
    }

    var icon: String {
        switch self {
        case .home: return "house"
        case .explore: return "square.grid.2x2"
        case .fm: return "wave.3.right.circle"
        case .search: return "magnifyingglass"
        case .library: return "person.crop.circle"
        }
    }

    /// 选中态的填充图标（用于自绘模板图像，避免系统把未选中描边图标换成 .fill）。
    var selectedIcon: String {
        switch self {
        case .home: return "house.fill"
        case .explore: return "square.grid.2x2.fill"
        case .fm: return "wave.3.right.circle.fill"
        case .search: return "magnifyingglass"
        case .library: return "person.crop.circle.fill"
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
                Toggle("显示标签文字", isOn: $tabBar.showsTabBarLabels)
                Toggle("底部边缘渐变模糊", isOn: $tabBar.bottomEdgeBlurEnabled)
            } header: {
                Text("外观")
            } footer: {
                Text("关闭标签文字后底部栏只显示图标，图标会换成无文字时的尺寸。底部边缘渐变模糊使用系统底部的柔化滚动边缘效果。")
            }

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
                .disabled(tabBar.hidden.isEmpty && tabBar.showsTabBarLabels && tabBar.bottomEdgeBlurEnabled)
            } footer: {
                Text("至少保留「我的」一个标签，其余三个都可以关。")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("底部栏")
        .navigationBarTitleDisplayMode(.inline)
    }
}
#endif
