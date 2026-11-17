import SwiftUI
import TidelineCore

/// Personal and work Claude accounts: setting them up, which is in use, and
/// switching the Claude app and Claude Code between them.
struct ClaudeTab: View {
    @EnvironmentObject private var claude: ClaudeAccountsModule
    @ViewState private var choice: ClaudeAccountsModule.Profile = .personal

    var body: some View {
        Form {
            if !claude.appInstalled {
                Section {
                    Text("The Claude app is not in Applications. Switching still moves Claude Code, and the app's part follows once it is installed.")
                }
            }

            if claude.active == nil { setUp } else { accounts }

            if let message = claude.message {
                Section { Text(message).font(.callout) }
            }

            Section("What a switch does") {
                VStack(alignment: .leading, spacing: 8) {
                    point("arrow.triangle.2.circlepath", "Quits the Claude app, puts in the other account's sign-in, chats, Code sessions and settings, and opens it again. Code sessions running in the app stop.")
                    point("terminal", "Signs Claude Code in Terminal in to the other account at once. Sessions already open keep the old login until you restart them.")
                    point("externaldrive", "Shares what is the same for both, the VM images and Claude Code's program files, so nothing is downloaded twice.")
                    point("lock", "Keeps the account not in use in ~/Library/Application Support/Tideline/Claude Accounts, and its Claude Code login in the Keychain.")
                }
                .font(.callout)
            }

            if claude.active != nil {
                Section {
                    HStack {
                        Text("Named the wrong way round?")
                        Spacer()
                        Button("Exchange Personal and Work") { claude.exchangeNames() }
                            .disabled(claude.switching != nil)
                    }
                } footer: {
                    Text("Swaps the two names, moving nothing.").footnote()
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            claude.refresh()
            choice = claude.currentCode?.looksLikeWork == true ? .work : .personal
        }
    }

    private var setUp: some View {
        Section {
            Picker("Claude is signed in to my", selection: $choice) {
                ForEach(ClaudeAccountsModule.Profile.allCases) { Text("\($0.title) account").tag($0) }
            }
            .pickerStyle(.segmented)
            if let code = claude.currentCode, let email = code.email {
                Text("Claude Code is signed in as \(email)\(code.organization.map { " (\($0))" } ?? "").")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Continue") { claude.setUp(as: choice) }.keyboardShortcut(.defaultAction)
            }
        } header: {
            Text("Set up")
        } footer: {
            Text("Tideline keeps what Claude is signed in to now as that account. The other starts signed out: switch to it once, then sign in to it in the Claude app, and with /login in Claude Code.")
                .footnote()
        }
    }

    private var accounts: some View {
        Section("Accounts") {
            ForEach(ClaudeAccountsModule.Profile.allCases) { profile in
                HStack(spacing: 12) {
                    IconTile(symbol: profile.symbol, tint: SettingsRouter.Tab.claude.tint, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.title)
                        Text(details(for: profile)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if claude.active == profile {
                        Text("Active").foregroundStyle(.secondary)
                    } else if claude.switching == profile {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Switch") { Task { await claude.switchWithCheck(to: profile) } }
                            .disabled(claude.switching != nil)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func details(for profile: ClaudeAccountsModule.Profile) -> String {
        let standing = claude.standing[profile]
        let app: String
        if claude.active == profile {
            app = "In use"
        } else if standing?.app == true {
            app = "Kept with its chats and sign-in"
        } else {
            app = "Not used yet: Claude opens to sign in"
        }
        let code = standing?.codeEmail.map { "Claude Code: \($0)" } ?? "Claude Code: signed out"
        return "\(app) · \(code)"
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(SettingsRouter.Tab.claude.tint).frame(width: 18)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}
