// swift-tools-version:5.9
// DrumReelsCore: media pipeline for the Johnny Drums Content Pipeline (Drum Reels App).
// Builds for iOS (the app target) and macOS (so `swift test` can run the pipeline tests on a Mac).
import PackageDescription

let package = Package(
    name: "DrumReelsCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "DrumReelsCore", targets: ["DrumReelsCore"])
    ],
    targets: [
        .target(name: "DrumReelsCore"),
        .testTarget(name: "DrumReelsCoreTests", dependencies: ["DrumReelsCore"])
    ]
)
