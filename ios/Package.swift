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
    targets: [
        .target(
            name: "Shared",
            dependencies: [],
            path: "Shared"
        ),
        .target(
            name: "CueKeyboard",
            dependencies: [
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
