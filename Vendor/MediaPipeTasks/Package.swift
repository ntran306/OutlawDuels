// swift-tools-version: 6.2
// The vision part of MediaPipe Tasks 1.5.0 (https://github.com/google-ai-edge/mediapipe,
// Apache 2.0, see LICENSE). Xcode would clone the whole MediaPipe repository for its
// package, and its own downloads of the frameworks timed out on the CI runner, so
// tools/fetch_mediapipe.sh downloads the prebuilt frameworks listed in frameworks.txt
// (URLs and checksums from MediaPipe's Package.swift) into Frameworks/ first.
// docs/AIM_AND_VISUALS.md §4.

import PackageDescription

let package = Package(
    name: "MediaPipeTasks",
    platforms: [
        .iOS(.v15),
    ],
    products: [
        .library(
            name: "MediaPipeTasksVision",
            targets: [
                "MediaPipeTasksVision",
                "MediaPipeTasksCommonBinary",
                "MediaPipeTasksRuntime",
                "MediaPipeTasksGpuRuntime",
                "MediaPipeTasksGraphRuntime",
                "MediaPipeTasksLinker",
            ]
        ),
    ],
    targets: [
        .binaryTarget(
            name: "MediaPipeTasksCommonBinary",
            path: "Frameworks/MediaPipeTasksCommonBinary.xcframework"
        ),
        .binaryTarget(
            name: "MediaPipeTasksRuntime",
            path: "Frameworks/MediaPipeTasksRuntime.xcframework"
        ),
        .binaryTarget(
            name: "MediaPipeTasksGpuRuntime",
            path: "Frameworks/MediaPipeTasksGpuRuntime.xcframework"
        ),
        .binaryTarget(
            name: "MediaPipeTasksGraphRuntime",
            path: "Frameworks/MediaPipeTasksGraphRuntime.xcframework"
        ),
        .binaryTarget(
            name: "MediaPipeTasksVision",
            path: "Frameworks/MediaPipeTasksVision.xcframework"
        ),
        .target(
            name: "MediaPipeTasksLinker",
            path: "Sources/MediaPipeTasksCommon",
            resources: [
                .copy("PrivacyInfo.xcprivacy"),
            ]
        ),
    ]
)
