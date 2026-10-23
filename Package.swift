// swift-tools-version: 5.10
import PackageDescription

// SwiftPM builds the binaries; `make` wraps the Tideline executable into
// Tideline.app, signs it and installs it. Swift 5 language mode is deliberate:
// the capture and gesture modules came from Glimpse and EdgeSlide, which were
// written against it.
let package = Package(
    name: "Tideline",
    platforms: [.macOS(.v14)],
    targets: [
        // The MTTouch struct layout for the private MultitouchSupport framework.
        // Every function in it is resolved at runtime; nothing links against it.
        .target(name: "CMultitouch"),

        // Pure logic with no AppKit: YAML, the manifest, release asset choice,
        // version comparison. Everything here is unit tested.
        .target(name: "TidelineCore"),

        .executableTarget(
            name: "Tideline",
            dependencies: ["TidelineCore", "CMultitouch"],
            // Apple Intelligence's framework exists from macOS 26. Linked
            // weakly, so Tideline still opens on 14 and 15, where the quick
            // switcher just cannot answer questions.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-weak_framework", "-Xlinker", "FoundationModels"])]
        ),

        .testTarget(
            name: "TidelineCoreTests",
            dependencies: ["TidelineCore"]
        ),
    ]
)
