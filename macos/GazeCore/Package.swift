// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "GazeCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "GazeCore", targets: ["GazeCore"])],
    targets: [
        .target(name: "GazeCore", resources: [.copy("Resources/FaceMesh.mlmodelc"), .copy("Resources/Blendshapes.mlmodelc"), .copy("Resources/canonical_face.bin")]),
        .executableTarget(name: "gazebench", dependencies: ["GazeCore"]),
        .testTarget(name: "GazeCoreTests", dependencies: ["GazeCore"], resources: [.copy("Fixtures")]),
    ]
)
