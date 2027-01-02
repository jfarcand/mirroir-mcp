// swift-tools-version: 6.0
// ABOUTME: Swift package manifest for the Mirroir MCP server.
// ABOUTME: Deployment target is macOS 14 for API availability; iPhone Mirroring requires macOS 15+ at runtime.

import Foundation
import PackageDescription

// MARK: - Optional embacle FFI

/// Where Homebrew puts `libembacle.a`, Apple Silicon first then Intel.
let embacleLibraryDirectories = [
    "/opt/homebrew/opt/embacle-ffi/lib",
    "/opt/homebrew/lib",
    "/usr/local/opt/embacle-ffi/lib",
    "/usr/local/lib",
]

/// Whether `libembacle.a` is actually installed on this machine.
///
/// The manifest looks for the library rather than assuming it, because the
/// `CEmbacle` module cannot answer the question: its header ships in this
/// repository, so `canImport(CEmbacle)` is true everywhere and its modulemap
/// auto-links `embacle` whether or not the library exists. Deciding here is
/// what makes the no-op stub in `EmbacleFFI.swift` reachable, and a build
/// without embacle installed link and fall back to Apple Vision OCR.
///
/// Set `MIRROIR_DISABLE_EMBACLE=1` to build the OCR-only variant on a machine
/// that does have the library — the configuration most users run, and the one
/// to reproduce their reports in.
let embacleAvailable: Bool = {
    if ProcessInfo.processInfo.environment["MIRROIR_DISABLE_EMBACLE"] == "1" {
        return false
    }
    return embacleLibraryDirectories.contains { directory in
        FileManager.default.fileExists(atPath: directory + "/libembacle.a")
    }
}()

let embacleTargets: [Target] = embacleAvailable
    ? [.systemLibrary(name: "CEmbacle", path: "Sources/CEmbacle")]
    : []

let embacleDependencies: [Target.Dependency] = embacleAvailable ? ["CEmbacle"] : []

/// `-L` search paths, added only when there is a library to find. Passing them
/// unconditionally produces "search path not found" warnings on every machine
/// without embacle.
let embacleLinkerSettings: [LinkerSetting] = embacleAvailable
    ? [.unsafeFlags(embacleLibraryDirectories.map { "-L" + $0 })]
    : []

/// Compiled in only when the library is present; `EmbacleFFI.swift` selects its
/// stub otherwise.
let embacleSwiftSettings: [SwiftSetting] = embacleAvailable ? [.define("EMBACLE")] : []

// MARK: - Optional relay terminal app

/// Where `scripts/build-relay-tui.sh` writes the pre-linked `libmirroir_relay_tui.a`.
/// Cargo's own archive is never linked: it collides with `libembacle.a` on
/// `_rust_eh_personality`.
let relayTUILibraryDirectory = Context.packageDirectory + "/target/relay-tui"

/// Whether the relay terminal app's library has been built in this checkout.
///
/// Same reasoning as embacle: the header ships in the repository, so only the
/// library on disk can say whether the real binding in `RelayTUIDisplay.swift` can
/// link. Without it, `mirroir-mcp relay` prints the manual steps.
///
/// SwiftPM caches this manifest and does not notice the library appearing or
/// disappearing; `scripts/build.sh` builds the library and changes an
/// environment value so the manifest is read again.
///
/// Set `MIRROIR_DISABLE_RELAY_TUI=1` to build the variant without it on a
/// machine that has the library.
let relayTUIAvailable: Bool = {
    if ProcessInfo.processInfo.environment["MIRROIR_DISABLE_RELAY_TUI"] == "1" {
        return false
    }
    return FileManager.default.fileExists(
        atPath: relayTUILibraryDirectory + "/libmirroir_relay_tui.a"
    )
}()

let relayTUITargets: [Target] = relayTUIAvailable
    ? [.systemLibrary(name: "CMirroirRelayTUI", path: "Sources/CMirroirRelayTUI")]
    : []

let relayTUIDependencies: [Target.Dependency] = relayTUIAvailable ? ["CMirroirRelayTUI"] : []

/// The `-L` search path, added only when the library is there.
let relayTUILinkerSettings: [LinkerSetting] = relayTUIAvailable
    ? [.unsafeFlags(["-L" + relayTUILibraryDirectory])]
    : []

/// Compiled in only when the library is present; `RelayTUIDisplay.swift` selects
/// its stub otherwise.
let relayTUISwiftSettings: [SwiftSetting] = relayTUIAvailable ? [.define("RELAY_TUI")] : []

// MARK: - Package

// The lists that join the optional libraries to the rest are typed constants, not expressions
// inside `Package(...)`: Swift 6.1 (Xcode 16.4) gives up type-checking the call with them in it.

let optionalTargets: [Target] = embacleTargets + relayTUITargets

let serverDependencies: [Target.Dependency] = ["HelperLib"] + embacleDependencies + relayTUIDependencies

/// Shared by the server and the tests that compile against it.
let serverSwiftSettings: [SwiftSetting] = embacleSwiftSettings + relayTUISwiftSettings

let serverFrameworks: [LinkerSetting] = [
    .linkedFramework("ApplicationServices"),
    .linkedFramework("CoreGraphics"),
    .linkedFramework("AppKit"),
    .linkedFramework("Vision"),
    .linkedFramework("CoreML"),
    .linkedFramework("Network"),
]

let serverLinkerSettings: [LinkerSetting] = serverFrameworks + embacleLinkerSettings + relayTUILinkerSettings

let packageTargets: [Target] = [
    .target(
        name: "HelperLib",
        path: "Sources/HelperLib",
        linkerSettings: [
            .linkedFramework("Carbon"),
            .linkedFramework("CoreText"),
        ]
    ),
    .executableTarget(
        name: "mirroir-mcp",
        dependencies: serverDependencies,
        // Compiled into the executable, not a bundle beside it: an install
        // that copies the binary alone (Homebrew, npm) still carries it.
        resources: [
            .embedInCode("Resources/system-phrases.md"),
            // The live viewer's page (ViewerAssets): one entry per file.
            .embedInCode("Resources/viewer/index.html"),
            .embedInCode("Resources/viewer/viewer.css"),
            .embedInCode("Resources/viewer/app.js"),
            .embedInCode("Resources/viewer/rfb-wire.js"),
            .embedInCode("Resources/viewer/rfb-session.js"),
            .embedInCode("Resources/viewer/painter.js"),
            .embedInCode("Resources/viewer/input.js"),
            .embedInCode("Resources/viewer/oauth.js"),
            .embedInCode("Resources/viewer/access.js"),
            .embedInCode("Resources/viewer/mirroir-logo.svg"),
            // The guest's page (GuestAssets).
            .embedInCode("Resources/guest/guest.js"),
            .embedInCode("Resources/guest/guest.css"),
            .embedInCode("Resources/owner/owner.css"),
        ],
        swiftSettings: serverSwiftSettings,
        linkerSettings: serverLinkerSettings
    ),
    .executableTarget(
        name: "FakeMirroring",
        dependencies: ["HelperLib"],
        path: "Sources/FakeMirroring",
        linkerSettings: [
            .linkedFramework("AppKit"),
        ]
    ),
    .testTarget(
        name: "HelperLibTests",
        dependencies: ["HelperLib"]
    ),
    .testTarget(
        name: "MCPServerTests",
        dependencies: ["mirroir-mcp", "HelperLib"],
        swiftSettings: serverSwiftSettings
    ),
    .testTarget(
        name: "IntegrationTests",
        dependencies: ["mirroir-mcp", "HelperLib"],
        swiftSettings: serverSwiftSettings,
        linkerSettings: [
            .linkedFramework("Vision"),
        ]
    ),
    .testTarget(
        name: "TestRunnerTests",
        dependencies: ["mirroir-mcp", "HelperLib"],
        swiftSettings: serverSwiftSettings
    ),
]

let package = Package(
    name: "mirroir-mcp",
    platforms: [
        .macOS(.v14)
    ],
    targets: optionalTargets + packageTargets
)
