# Tideline

A macOS menu-bar app, built from source with SwiftPM and `make` (see [docs/development.md](docs/development.md)).

## It must build with only the Command Line Tools

The README asks people to install the Command Line Tools, not Xcode, so every change has to build and test on a Mac without Xcode. A Mac with Xcode hides these mistakes:

- Write `@ViewState`, never `@State`, and don't use `#Preview`, `@Entry`, `@Animatable` or `@Previewable`. They are SwiftUI macros whose plugin ships only with Xcode. `make app` refuses them (`make check-sources`).
- Write tests with Swift Testing (`import Testing`, `@Test`, `#expect`), not XCTest, which the Command Line Tools lack.
- Gate APIs from SDKs newer than macOS 15 with `#if compiler(>=6.2)` as well as `#available`, so older toolchains still compile.

Check a change with `make app` and `make test`.

## Other people install it too

Coworkers build it from this repository. A new install must not list or install anyone else's apps: App Manager and its automatic installs start off, and each Mac reads its own `~/.config/tideline/manifest.yaml`, made from `Resources/starter-manifest.yaml`. `OptInDefaults` keeps Macs that ran Tideline before as they were. Keep personal names, accounts and apps out of the starter and out of defaults in code; `manifest.yaml` here is the maintainer's own list.
