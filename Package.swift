// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LantianTranslate",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "LantianTranslateCore",
            targets: ["LantianTranslateCore"]
        ),
        .executable(
            name: "LantianTranslate",
            targets: ["LantianTranslateApp"]
        )
    ],
    targets: [
        .target(
            name: "LantianTranslateCore",
            dependencies: [],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "LantianTranslateApp",
            dependencies: ["LantianTranslateCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Vision"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("Carbon")
            ]
        ),
        .testTarget(
            name: "LantianTranslateCoreTests",
            dependencies: ["LantianTranslateCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
