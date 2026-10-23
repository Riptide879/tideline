import AppKit
import SwiftUI
import TidelineCore

/// What Tideline is, what each part does, and what it is built for.
struct AboutPage: View {
    let delegate: AppDelegate
    @EnvironmentObject private var router: SettingsRouter

    static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "0"
        let build = info["CFBundleVersion"] as? String
        return build.map { "\(short) (\($0))" } ?? short
    }

    private struct Feature: Identifiable {
        let tab: SettingsRouter.Tab
        let title: String
        let text: String
        var symbol: String?
        var id: String { title }
    }

    private let features: [Feature] = [
        Feature(tab: .routines, title: "Quick Switcher",
                text: "⌥Space opens a panel where Spotlight would be: one click runs a routine, changes the default browser or the GitHub account, and the search finds apps or asks Apple Intelligence.",
                symbol: "magnifyingglass"),
        Feature(tab: .routines, title: "Routines",
                text: "Start Work, Stop Work and Open Apps: open, hide and quit sets of apps, then switch browser and GitHub account, edited here instead of in Shortcuts."),
        Feature(tab: .browsers, title: "Default Browser",
                text: "Switch the default browser from the menu, the switcher or a launcher app, with your own icons, and the macOS confirmation pressed for you."),
        Feature(tab: .github, title: "GitHub Accounts",
                text: "Move gh and git between your accounts in one click, each committing under its own name and email."),
        Feature(tab: .apps, title: "App Manager",
                text: "Keeps the apps in your manifest on GitHub installed on every Mac: from GitHub releases, Homebrew or the App Store, each one verified before it is installed."),
        Feature(tab: .capture, title: "Screen Capture",
                text: "A hotkey, a dragged region, then arrows, text, counters, emoji, blur and crop before you copy or save it."),
        Feature(tab: .gestures, title: "Trackpad Edges",
                text: "Hold a modifier and slide along the trackpad's edge for volume, display brightness and keyboard backlight."),
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                hero
                featureGrid
                builtTo
                links
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 28)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
    }

    private var hero: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 112, height: 112)
                .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
            Text("Tideline").font(.system(size: 34, weight: .bold))
            Text("Version \(Self.version)").font(.callout).foregroundStyle(.secondary)
            Text("One menu-bar app that keeps a work Mac and a personal Mac in step, and puts the line between work and the rest of the day where you want it.")
                .font(.title3)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 560)
        }
    }

    private var featureGrid: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What it does").font(.title3.weight(.semibold))
            // Two to a row, each row as tall as its taller card.
            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                ForEach(Array(stride(from: 0, to: features.count, by: 2)), id: \.self) { start in
                    GridRow(alignment: .top) {
                        ForEach(features[start..<min(start + 2, features.count)]) { card($0) }
                    }
                }
            }
        }
    }

    private func card(_ feature: Feature) -> some View {
        Button { router.tab = feature.tab } label: {
            HStack(alignment: .top, spacing: 12) {
                IconTile(symbol: feature.symbol ?? feature.tab.symbol, tint: feature.tab.tint, size: 32)
                VStack(alignment: .leading, spacing: 4) {
                    Text(feature.title).font(.headline)
                    Text(feature.text).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .help("Open \(feature.title)")
    }

    private var builtTo: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Built to").font(.title3.weight(.semibold))
            VStack(alignment: .leading, spacing: 10) {
                point("rectangle.stack", "Replace a pile of scripts, Shortcuts and single-purpose apps with one app you can see and edit.")
                point("arrow.triangle.2.circlepath", "Keep two Macs alike from one file on GitHub: the apps, the browsers and the routines. Change it on one Mac and the other follows at its next sync.")
                point("sunset", "Make switching between work and the rest of the day one action, not ten: apps, browser, GitHub account and Focus together.")
                point("lock.shield", "Stay local. Settings and permissions live on this Mac, questions are answered on device, and Tideline only goes online for the manifest, app downloads and GitHub.")
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(SettingsRouter.Tab.about.tint).frame(width: 20)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var links: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                if let repo = repository {
                    Button("Repository") { NSWorkspace.shared.open(repo) }
                    Button("Roadmap") { NSWorkspace.shared.open(repo.appendingPathComponent("blob/main/ROADMAP.md")) }
                }
                Button("Edit Manifest…") { delegate.showManifestEditor() }
            }
            Text("Written in Swift with Apple's frameworks only, no third-party code.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// The GitHub repository the manifest comes from, if it comes from one.
    private var repository: URL? {
        guard let source = AppsSettings.shared.manifestSource, let file = GitHubFile(url: source) else { return nil }
        return URL(string: "https://github.com/\(file.repository)")
    }
}
