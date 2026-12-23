// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "GazeCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "GazeCore", targets: ["GazeCore"]), .library(name: "VoiceCore", targets: ["VoiceCore"])],
    targets: [
        .target(name: "GazeCore", resources: [.copy("Resources/FaceMesh.mlmodelc"), .copy("Resources/Blendshapes.mlmodelc"), .copy("Resources/canonical_face.bin")]),
        .target(name: "VoiceCore"),
        .executableTarget(name: "voicebench", dependencies: ["VoiceCore"]),
        .testTarget(name: "VoiceCoreTests", dependencies: ["VoiceCore"]),
        .executableTarget(name: "gazebench", dependencies: ["GazeCore"]),
        .testTarget(name: "GazeCoreTests", dependencies: ["GazeCore"], resources: [.copy("Fixtures")]),
    ]
)
