// swift-tools-version: 6.0
import PackageDescription

// Pure-Swift game logic (PLAN.md §3). Foundation only: no simd, ARKit, RealityKit,
// Network, UIKit or CoreHaptics, so it builds and tests on Windows and Linux.
let package = Package(
    name: "Core",
    products: [
        .library(name: "Core", targets: ["Core"]),
        .library(name: "CoreSockets", targets: ["CoreSockets"]),
    ],
    targets: [
        .target(name: "Core", path: "Sources/Core"),
        .testTarget(name: "CoreTests", dependencies: ["Core"], path: "Tests/CoreTests"),
        // The one real network of the game, for phone and laptop (PLAN.md §10.7): plain sockets.
        .target(name: "CoreSockets", dependencies: ["Core"], path: "Sources/CoreSockets"),
        .testTarget(name: "CoreSocketsTests", dependencies: ["Core", "CoreSockets"], path: "Tests/CoreSocketsTests"),
        // Hosts a duel on the laptop, with a bot (PLAN.md §10.7).
        .executableTarget(name: "odhost", dependencies: ["Core", "CoreSockets"], path: "Tools/odhost"),
        // Laptop tool: replays phone recordings through the gun trigger (PLAN.md §1B.6).
        .executableTarget(name: "odreplay", dependencies: ["Core"], path: "Tools/odreplay"),
    ]
)
