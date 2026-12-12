// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VibeNotchMulti",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "VibeNotch", targets: ["VibeNotch"])
    ],
    targets: [
        .executableTarget(
            name: "VibeNotch",
            path: "ClaudeIsland",
            exclude: [
                "Assets.xcassets",
                "Info.plist",
                "Resources"
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("IOKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UserNotifications")
            ]
        ),
        .testTarget(
            name: "VibeNotchTests",
            dependencies: ["VibeNotch"],
            path: "Tests/VibeNotchTests"
        )
    ],
    swiftLanguageModes: [.v5]
)
