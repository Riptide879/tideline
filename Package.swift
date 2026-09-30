// swift-tools-version: 5.10
import PackageDescription

// SwiftPM builds the binaries; `make` wraps the SuperApp executable into
// SuperApp.app, signs it and installs it. Swift 5 language mode is deliberate:
// the capture and gesture modules came from Glimpse and EdgeSlide, which were
// written against it.
let package = Package(
    name: "SuperApp",
    platforms: [.macOS(.v14)],
    targets: [
        // The MTTouch struct layout for the private MultitouchSupport framework.
        // Every function in it is resolved at runtime; nothing links against it.
        .target(name: "CMultitouch"),

        // Pure logic with no AppKit: YAML, the manifest, release asset choice,
        // version comparison. Everything here is unit tested.
        .target(name: "SuperAppCore"),

        .executableTarget(
            name: "SuperApp",
            dependencies: ["SuperAppCore", "CMultitouch"]
        ),

        .testTarget(
            name: "SuperAppCoreTests",
            dependencies: ["SuperAppCore"]
        ),
    ]
)
