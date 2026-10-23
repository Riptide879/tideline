import SwiftUI

/// The GitHub accounts gh is signed in to: which is active, what commits are
/// signed as with each, and whether git in a terminal follows the switch.
struct GitHubTab: View {
    @EnvironmentObject private var git: GitAccountsModule

    var body: some View {
        Form {
            if !git.available {
                Section {
                    Text("Install the GitHub CLI, then sign in to each account with `gh auth login`.")
                    Text("brew install gh").font(.callout.monospaced()).textSelection(.enabled)
                }
            }

            Section {
                if git.available && git.accounts.isEmpty {
                    Text("gh is not signed in to any github.com account. Run `gh auth login` in Terminal.")
                        .foregroundStyle(.secondary)
                }
                ForEach(git.accounts) { account in
                    AccountRow(account: account)
                }
            } header: {
                Text("Accounts")
            } footer: {
                Text("Add another with `gh auth login` in Terminal; it appears here. Tideline itself reads a manifest on GitHub with the account that owns it, whichever is active.")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section {
                route
            } header: {
                Text("git in Terminal and VS Code")
            }

            if let message = git.message {
                Section { Text(message).font(.callout) }
            }
        }
        .formStyle(.grouped)
        .task { await git.refresh() }
    }

    @ViewBuilder private var route: some View {
        switch git.route {
        case .githubCLI:
            Label("git asks gh for github.com logins, so clone, pull and push in any terminal use the active account.",
                  systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case let .other(helper):
            VStack(alignment: .leading, spacing: 8) {
                Label("git gets github.com logins from “\(helper)”, so it keeps using whichever account that has saved, whatever is active here.",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                HStack {
                    Button("Let git Use gh") { Task { await git.routeGitThroughGitHubCLI() } }
                    Text("Runs `gh auth setup-git`, which adds two lines to ~/.gitconfig. Undo by deleting them.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        case .unknown:
            Text("Checking how git signs in…").foregroundStyle(.secondary)
        }
    }
}

private struct AccountRow: View {
    let account: GitAccountsModule.Account
    @EnvironmentObject private var git: GitAccountsModule
    @State private var name = ""
    @State private var email = ""
    @State private var expanded = false
    @State private var looking = false
    @State private var saved: GitIdentities.Identity?

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                TextField("Commit name", text: $name)
                HStack {
                    TextField("Commit email", text: $email)
                    Button(looking ? "Looking up…" : "Use GitHub No-Reply") {
                        looking = true
                        Task {
                            if let address = await git.noReplyAddress(for: account.login) { email = address }
                            looking = false
                        }
                    }
                    .disabled(looking)
                }
                HStack {
                    Text("Set as git's global user.name and user.email when this account becomes active.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Save") {
                        let identity = GitIdentities.Identity(name: name.trimmingCharacters(in: .whitespaces),
                                                              email: email.trimmingCharacters(in: .whitespaces))
                        GitIdentities.set(identity.name.isEmpty && identity.email.isEmpty ? nil : identity, for: account.login)
                        saved = GitIdentities.identity(for: account.login)
                    }
                    .disabled((saved ?? .init(name: "", email: "")) == .init(name: name, email: email))
                }
            }
            .padding(.vertical, 4)
        } label: {
            HStack {
                Image(systemName: "person.crop.circle")
                Text(account.login)
                if let identity = saved {
                    Text(identity.email).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if account.active {
                    Text("Active").foregroundStyle(.secondary)
                } else if git.switching == account.login {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Switch") { Task { await git.switchTo(account.login) } }
                }
            }
        }
        .onAppear {
            let identity = GitIdentities.identity(for: account.login)
            saved = identity
            name = identity?.name ?? ""
            email = identity?.email ?? ""
        }
    }
}
