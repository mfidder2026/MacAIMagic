// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MacAIMagic",
    platforms: [.macOS(.v14)],
    dependencies: [
        // speech to text and who speaks when, for the Gesprekkenbibliotheek; one version, without its voices
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.8", traits: ["Diarizer"]),
    ],
    targets: [
        .executableTarget(
            name: "MacAIMagic",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            path: "Sources/MacAIMagic"
        ),
        .testTarget(
            name: "MacAIMagicTests",
            dependencies: ["MacAIMagic"],
            path: "Tests/MacAIMagicTests",
            exclude: ["Fixtures"]
        ),
    ],
    swiftLanguageModes: [.v5]
)
