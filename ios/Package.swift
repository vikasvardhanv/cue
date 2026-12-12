// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ProjectNexusKeyboard",
    defaultLocalization: "en",
    platforms: [.iOS(.v15)],
    products: [
        .library(name: "Shared", targets: ["Shared"]),
        .library(name: "CueKeyboard", targets: ["CueKeyboard"]),
        .library(name: "Cue", targets: ["Cue"]),
        .library(name: "CueShare", targets: ["CueShare"]),
    ],
    dependencies: [
        .package(url: "https://github.com/KeyboardKit/KeyboardKit.git", from: "7.0.0"),
    ],
    targets: [
        .target(
            name: "Shared",
            dependencies: [],
            path: "Shared"
        ),
        .target(
            name: "CueKeyboard",
            dependencies: [
                .product(name: "KeyboardKit", package: "KeyboardKit"),
                .target(name: "Shared"),
            ],
            path: "CueKeyboard"
        ),
        .target(
            name: "Cue",
            dependencies: [
                .target(name: "Shared"),
            ],
            path: "Cue"
        ),
        .target(
            name: "CueShare",
            dependencies: [
                .target(name: "Shared"),
            ],
            path: "CueShare"
        ),
    ]
)
