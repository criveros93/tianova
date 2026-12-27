// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "TianovaKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TianovaOOXML", targets: ["TianovaOOXML"]),
        .library(name: "ScriptianKit", targets: ["ScriptianKit"]),
    ],
    targets: [
        // ZIP + OOXML container: shared foundation for Scriptian, Cellian and Deckian.
        .target(name: "TianovaOOXML", linkerSettings: [.linkedLibrary("z")]),
        .target(name: "ScriptianKit", dependencies: ["TianovaOOXML"]),
        .testTarget(name: "ScriptianKitTests", dependencies: ["ScriptianKit", "TianovaOOXML"]),
    ]
)
