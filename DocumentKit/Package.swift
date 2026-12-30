// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "DocumentKit",
    platforms: [.macOS(.v26)],
    products: [.library(name: "DocumentKit", targets: ["DocumentKit"])],
    targets: [
        .target(name: "SyncBridge"),
        .target(name: "DocumentKit", dependencies: ["SyncBridge"], swiftSettings: [
            .enableExperimentalFeature("Lifetimes"),
            .enableExperimentalFeature("OnceFunctions")
        ])
    ]
)
