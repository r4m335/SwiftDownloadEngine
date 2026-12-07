// swift-tools-version: 5.9
import PackageDescription
import Foundation

let frameworkRelativePath = "Frameworks/LibTorrent.xcframework"
let hasLibTorrent = FileManager.default.fileExists(atPath: frameworkRelativePath)

var engineDependencies: [Target.Dependency] = [
    "DownloadLiveActivityKit",
    .product(name: "Unrar", package: "Unrar.swift"),
    .product(name: "MPVKit", package: "MPVKit")
]
if hasLibTorrent {
    engineDependencies.append("LibTorrent")
}

var packageTargets: [Target] = [
    .target(
        name: "DownloadLiveActivityKit",
        path: "LiveActivityKit"
    ),
    .target(
        name: "DownloadEngineKit",
        dependencies: engineDependencies,
        path: "Engine"
    ),
    .executableTarget(
        name: "DownloadInterruptionCLI",
        dependencies: ["DownloadEngineKit"],
        path: "CLI"
    ),
    .testTarget(
        name: "DownloadEngineKitTests",
        dependencies: ["DownloadEngineKit"],
        path: "Tests"
    ),
]

if hasLibTorrent {
    packageTargets.append(
        .binaryTarget(
            name: "LibTorrent",
            path: frameworkRelativePath
        )
    )
}

let package = Package(
    name: "SwiftDownloadEngine",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v15),
        .macOS(.v12)
    ],
    products: [
        .library(
            name: "DownloadEngineKit",
            targets: ["DownloadEngineKit"]
        ),
        .library(
            name: "DownloadLiveActivityKit",
            targets: ["DownloadLiveActivityKit"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/mtgto/Unrar.swift.git", from: "0.5.4"),
        .package(url: "https://github.com/mpvkit/MPVKit.git", from: "1.0.0")
    ],
    targets: packageTargets
)
