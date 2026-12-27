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
        // Contenedor ZIP + OOXML: base común de Scriptian, Cellian y Deckian.
        .target(name: "TianovaOOXML", linkerSettings: [.linkedLibrary("z")]),
        .target(name: "ScriptianKit", dependencies: ["TianovaOOXML"]),
        .testTarget(name: "ScriptianKitTests", dependencies: ["ScriptianKit", "TianovaOOXML"]),
    ]
)
