// swift-tools-version:5.9
// Look-development package for the Aquarium Now Playing style (docs/designs/aquarium.md).
//
// The `Aquarium` library compiles the SAME sources the tvOS app globs (Sources/Aquarium); the
// `aquarium-render` tool renders the scene offscreen on the Mac to PNG stills and mp4 clips.
//
//   swift build -c release --package-path tvos --scratch-path /tmp/smartdisplay-aquarium-spm
//   /tmp/smartdisplay-aquarium-spm/release/aquarium-render --still 5 --out tank.png
//
// Keep the scratch path outside the synced tree (see the Dropbox rule in the Project Build Guide).
import PackageDescription

let package = Package(
    name: "AquariumLookDev",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "aquarium-render", targets: ["aquarium-render"])
    ],
    targets: [
        .target(name: "Aquarium", path: "Sources/Aquarium", exclude: ["README.md", "Fish/README.md", "Fish/Puffer/README.md", "Creatures/README.md"]),
        .executableTarget(name: "aquarium-render", dependencies: ["Aquarium"], path: "Tools/aquarium-render")
    ]
)
