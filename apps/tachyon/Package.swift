// swift-tools-version:5.9
// The Mac app as a Swift package, for the quick development loop
// (scripts/build-app.sh, scripts/dev.sh, `--transcribe`). Releases are built
// from TachyonAI.xcodeproj, which also has the iOS app.
import PackageDescription
import Foundation

// The development app and generated icons live inside the target directory.
let buildOutput = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("build")
let generated = FileManager.default.fileExists(atPath: buildOutput.path) ? ["build"] : []

let package = Package(
    name: "TachyonAI",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(
            name: "TachyonAI",
            path: ".",
            exclude: ["Config", "iOS", "scripts", "Tests", "README.md"] + generated,
            sources: ["Mac", "Shared"],
            resources: [.copy("Assets/Assets.xcassets/ChatMark.imageset/ChatMark.png")]
        ),
        .testTarget(name: "TachyonAITests", dependencies: ["TachyonAI"])
    ]
)
