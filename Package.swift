// swift-tools-version: 6.2
// GTCore: the project, command list, jobs and MCP server. It must never depend on a tool.
// GTPhoneLink: the link between the Mac app and the iPhone app. It knows nothing of GTCore.
// The app, the CLI and the tool modules are built by GameTools.xcodeproj (see project.yml).
import PackageDescription

let package = Package(
    name: "GTCore",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [
        .library(name: "GTCore", targets: ["GTCore"]),
        .library(name: "GTPhoneLink", targets: ["GTPhoneLink"]),
    ],
    targets: [
        // Copied, not processed: every file in the folder is one engine profile, found by its name.
        .target(name: "GTCore", resources: [.copy("Profiles")]),
        .testTarget(name: "GTCoreTests", dependencies: ["GTCore"]),
        .target(name: "GTPhoneLink"),
        .testTarget(name: "GTPhoneLinkTests", dependencies: ["GTPhoneLink"]),
    ]
)
