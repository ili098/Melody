// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "MelismaKit",
    platforms: [.iOS(.v18)],
    products: [
        .library(name: "MelismaKit", targets: ["MelismaKit"]),
        .library(name: "MelismaKitSwiftUI", targets: ["MelismaKitSwiftUI"]),
        // 从上游 1.0 摘出的两个独立模块（播放页流体背景、物理弹簧播放控件）。
        // 它们不依赖 MelismaKit 本体，单独成 target，方便日后跟进上游。
        .library(name: "MelismaBackground", targets: ["MelismaBackground"]),
        .library(name: "MelismaControls", targets: ["MelismaControls"])
    ],
    targets: [
        .target(name: "MelismaKit"),
        .target(name: "MelismaKitSwiftUI", dependencies: ["MelismaKit"]),
        .target(name: "MelismaKitBenchCore", dependencies: ["MelismaKit"]),
        .target(
            name: "MelismaBackground",
            // SPM 不编译 .metal 为 metallib，着色器在运行时从 Bundle.module
            // 读源码编译；必须用 copy 保留 Shaders 子目录。
            resources: [.copy("Shaders")]
        ),
        .target(name: "MelismaControls"),
        .testTarget(name: "MelismaKitTests", dependencies: ["MelismaKit", "MelismaKitBenchCore"], resources: [.copy("Fixtures")])
    ],
    swiftLanguageModes: [.v5]
)
