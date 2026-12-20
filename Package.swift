// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "fig",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "FigCore", targets: ["FigCore"]),
        .library(name: "FigWeChatSource", targets: ["FigWeChatSource"]),
        .library(name: "FigSync", targets: ["FigSync"]),
        .library(name: "FigExport", targets: ["FigExport"]),
        .library(name: "FigCloud", targets: ["FigCloud"]),
        .library(name: "FigUI", targets: ["FigUI"]),
        .executable(name: "fig", targets: ["FigApp"]),
    ],
    targets: [
        .target(
            name: "FigCore",
            linkerSettings: [
                .unsafeFlags(["-L/opt/homebrew/opt/sqlcipher/lib"]),
                .linkedLibrary("sqlcipher"),
                .linkedFramework("Security"),
            ]
        ),
        .target(
            name: "FigWeChatSource",
            dependencies: ["FigCore"],
            linkerSettings: [
                .unsafeFlags(["-L/opt/homebrew/opt/zstd/lib"]),
                .linkedLibrary("zstd"),
            ]
        ),
        .target(
            name: "FigSync",
            dependencies: ["FigCore", "FigWeChatSource"]
        ),
        .target(
            name: "FigExport",
            dependencies: ["FigCore"]
        ),
        .target(
            name: "FigCloud",
            dependencies: ["FigCore"]
        ),
        .target(
            name: "FigUI",
            dependencies: ["FigCore", "FigWeChatSource", "FigSync", "FigExport", "FigCloud"]
        ),
        .executableTarget(
            name: "FigApp",
            dependencies: ["FigUI"]
        ),
        .testTarget(name: "FigCoreTests", dependencies: ["FigCore"]),
        .testTarget(name: "FigSyncTests", dependencies: ["FigSync", "FigCore", "FigWeChatSource"]),
        .testTarget(name: "FigExportTests", dependencies: ["FigExport", "FigCore"]),
        .testTarget(name: "FigCloudTests", dependencies: ["FigCloud", "FigCore"]),
    ]
)
