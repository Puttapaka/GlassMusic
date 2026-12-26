// swift-tools-version: 6.2

import PackageDescription

// The App Store target uses AVFoundation and omits YouTube Music.
let isAppStore = Context.environment["GLASSMUSIC_APP_STORE"] == "1"

var appDependencies: [Target.Dependency] = []
var packageDependencies: [Package.Dependency] = []
var appSwiftSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .enableExperimentalFeature("StrictConcurrency"),
]

if isAppStore {
    appSwiftSettings.append(.define("APP_STORE"))
} else {
    packageDependencies.append(.package(path: "Vendor/FFmpegKit"))
    appDependencies += [
        .product(name: "FFmpegKit", package: "FFmpegKit"),
        .product(name: "Libavcodec", package: "FFmpegKit"),
        .product(name: "Libavformat", package: "FFmpegKit"),
        .product(name: "Libavutil", package: "FFmpegKit"),
        .product(name: "Libswresample", package: "FFmpegKit"),
    ]
}

var targets: [Target] = [
    .executableTarget(
        name: "GlassMusic",
        dependencies: appDependencies,
        resources: [
            .process("Resources"),
        ],
        swiftSettings: appSwiftSettings
    ),
]

// Tests exercise the FFmpeg decoder, so they only build with FFmpeg.
if !isAppStore {
    targets.append(
        .testTarget(
            name: "GlassMusicTests",
            dependencies: ["GlassMusic"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        )
    )
}

let package = Package(
    name: "GlassMusic",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v26),
    ],
    products: [
        .executable(
            name: "GlassMusic",
            targets: ["GlassMusic"]
        ),
    ],
    dependencies: packageDependencies,
    targets: targets,
    swiftLanguageModes: [.v6]
)
