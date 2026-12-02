// swift-tools-version: 5.9
import PackageDescription
import Foundation

let frameworkRelativePath = "Frameworks/LibTorrent.xcframework"
let hasLibTorrent = FileManager.default.fileExists(atPath: frameworkRelativePath)

let vlcFrameworkRelativePath = "Frameworks/VLCKit.xcframework"
let hasVLCKit = FileManager.default.fileExists(atPath: vlcFrameworkRelativePath)

var engineDependencies: [Target.Dependency] = [
    "DownloadLiveActivityKit",
    .product(name: "Unrar", package: "Unrar.swift")
]
if hasLibTorrent {
    engineDependencies.append("LibTorrent")
}
if hasVLCKit {
    engineDependencies.append("VLCKit")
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

if hasVLCKit {
    packageTargets.append(
        .binaryTarget(
            name: "VLCKit",
            path: vlcFrameworkRelativePath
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
        .package(url: "https://github.com/mtgto/Unrar.swift.git", from: "0.5.4")
    ],
    targets: packageTargets
)
