// swift-tools-version:5.7
import PackageDescription
let package = Package(
    name: "CineBlink",
    platforms: [.macOS(.v12)],
    targets: [
        .target(name: "CineBlinkCore", path: "Sources/CineBlinkCore"),
        .executableTarget(name: "cineblink", dependencies: ["CineBlinkCore"], path: "Sources/cineblink"),
        .executableTarget(name: "CineBlinkApp", dependencies: ["CineBlinkCore"], path: "Sources/CineBlinkApp"),
        .executableTarget(name: "CineMusic", dependencies: ["CineBlinkCore"], path: "Sources/CineMusic"),
    ]
)
