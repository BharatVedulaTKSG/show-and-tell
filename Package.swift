// swift-tools-version:6.2
import PackageDescription

// Show & Tell: hold ⌃⌥ to point and talk, or run a session that records the screen and your voice, then hand it to
// Claude Code (over MCP, or by running `claude -p` with your Claude sign-in).
let package = Package(
    name: "ShowAndTell",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "ShowAndTell", targets: ["ShowAndTell"]),
        .executable(name: "show-and-tell-mcp", targets: ["show-and-tell-mcp"]),
    ],
    dependencies: [
        // Parakeet TDT v3 on the Neural Engine. No traits: speech to text only.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.6", traits: []),
    ],
    targets: [
        // Ported from OpenMausBot native/pointer (Apache 2.0), see third_party/openmausbot.
        .target(name: "PointerCore"),
        .target(name: "ShowTellCore", dependencies: ["PointerCore"]),
        .target(name: "ShowTellVoice", dependencies: ["ShowTellCore", "PointerCore", .product(name: "FluidAudio", package: "FluidAudio")]),
        .target(name: "ShowTellCapture", dependencies: ["ShowTellCore", "PointerCore"]),
        .target(name: "ShowTellInput", dependencies: ["ShowTellCore", "PointerCore"]),
        .target(name: "ShowTellClaude", dependencies: ["ShowTellCore"]),
        .target(name: "ShowTellUI", dependencies: ["ShowTellCore"]),
        .executableTarget(name: "ShowAndTell", dependencies: [
            "ShowTellCore", "ShowTellVoice", "ShowTellCapture", "ShowTellInput", "ShowTellClaude", "ShowTellUI", "PointerCore",
        ]),
        .executableTarget(name: "show-and-tell-mcp", dependencies: ["ShowTellCore"]),
        .testTarget(name: "PointerCoreTests", dependencies: ["PointerCore"]),
        .testTarget(name: "ShowTellCoreTests", dependencies: ["ShowTellCore", "PointerCore"]),
        .testTarget(name: "ShowTellClaudeTests", dependencies: ["ShowTellClaude", "ShowTellCore"]),
        .testTarget(name: "ShowTellVoiceTests", dependencies: ["ShowTellVoice", "ShowTellCore"]),
    ],
    swiftLanguageModes: [.v5]
)
