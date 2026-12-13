// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "MelismaKit",
    platforms: [.iOS(.v18)],
    products: [
        .library(name: "MelismaKit", targets: ["MelismaKit"]),
        .library(name: "MelismaKitSwiftUI", targets: ["MelismaKitSwiftUI"]),
    ],
    targets: [
        .target(name: "MelismaKit"),
        .target(name: "MelismaKitSwiftUI", dependencies: ["MelismaKit"]),
    ],
    swiftLanguageModes: [.v5]
)
