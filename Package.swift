// swift-tools-version: 5.9
import PackageDescription
import Foundation

let isAppStoreBuild = ProcessInfo.processInfo.environment["APP_STORE"] == "1"
let requirePDFium = ProcessInfo.processInfo.environment["REQUIRE_PDFIUM"] == "1"
let pdfiumXCFrameworkPath = "artifacts/PDFium.xcframework"
let hasPDFiumXCFramework = FileManager.default.fileExists(atPath: pdfiumXCFrameworkPath)
let includePDFium = hasPDFiumXCFramework || requirePDFium
let engineSwiftSettings: [SwiftSetting] = isAppStoreBuild ? [.define("APP_STORE")] : []

var engineDependencies: [Target.Dependency] = [
    "DownloadLiveActivityKit",
    .product(name: "Unrar", package: "Unrar.swift"),
    .product(name: "MPVKit", package: "MPVKit"),
    .product(name: "TranslateKit", package: "translate-kit"),
    .product(name: "libzstd", package: "zstd")
]
var packageTargets: [Target] = [
    .target(
        name: "DownloadLiveActivityKit",
        path: "LiveActivityKit"
    )
]
if includePDFium {
    packageTargets.append(
        .binaryTarget(
            name: "PDFium",
            path: pdfiumXCFrameworkPath
        )
    )
    engineDependencies.append("PDFium")
}
packageTargets.append(
    .target(
        name: "DownloadEngineKit",
        dependencies: engineDependencies,
        path: "Engine",
        swiftSettings: engineSwiftSettings
    )
)
packageTargets.append(
    .executableTarget(
        name: "DownloadInterruptionCLI",
        dependencies: ["DownloadEngineKit"],
        path: "CLI"
    )
)
packageTargets.append(
    .testTarget(
        name: "DownloadEngineKitTests",
        dependencies: ["DownloadEngineKit"],
        path: "Tests"
    )
)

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
        .package(url: "https://github.com/mpvkit/MPVKit.git", from: "1.0.0"),
        .package(url: "https://github.com/marcosholgado/translate-kit.git", from: "0.1.0"),
        .package(url: "https://github.com/facebook/zstd.git", exact: "1.5.7")
    ],
    targets: packageTargets
)
