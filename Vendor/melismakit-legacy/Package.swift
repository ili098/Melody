// swift-tools-version: 6.1
import PackageDescription

// Kumone 旧版歌词组件（0.4.0 系列，CoreAnimation 图层渲染）。
// 与新版 Vendor/melismakit-ios（v1.2.0 Metal 版）并存，供「歌词组件」设置项实时切换。
// 模块名改为 MelismaLegacyKit，避免与新版的 MelismaKit 冲突。
let package = Package(
    name: "MelismaLegacy",
    platforms: [.iOS(.v18)],
    products: [
        .library(name: "MelismaLegacyKit", targets: ["MelismaLegacyKit"]),
        .library(name: "MelismaLegacyKitSwiftUI", targets: ["MelismaLegacyKitSwiftUI"]),
    ],
    targets: [
        .target(name: "MelismaLegacyKit"),
        .target(name: "MelismaLegacyKitSwiftUI", dependencies: ["MelismaLegacyKit"]),
    ],
    swiftLanguageModes: [.v5]
)
