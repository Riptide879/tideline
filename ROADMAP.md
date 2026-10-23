# Tideline roadmap

Tideline keeps two Macs in step, a work MacBook Air and a personal Mac mini,
where either can end up doing some of both. These are the planned features,
in the order they will be built. Each says what "done" looks like, so it is
clear when to move on.

| # | Feature | Status | Effort |
| --- | --- | --- | --- |
| 1 | [Rename to Tideline](#1-rename-to-tideline) | Done | — |
| 2 | [GitHub accounts and git](#2-github-accounts-and-git) | Switching done; owner-based credentials next | Medium |
| 3 | [Work and personal contexts](#3-work-and-personal-contexts) | Done as Routines; Shortcuts action planned | — |
| 4 | [Quick switcher](#4-quick-switcher) | Panel done; file search and Spotlight actions planned | Small |
| 5 | [Install wizard and uninstall](#5-install-wizard-and-uninstall) | Uninstall done; wizard planned | Medium |
| 6 | [Per-app uninstall](#6-per-app-uninstall) | Planned | Small to medium |
| 7 | [Settings sync](#7-settings-sync) | Planned | Medium to large |

---

## 1. Rename to Tideline

**Done.** The app, bundle identifier (`com.gregg.tideline`), link scheme
(`tideline://`), files, Keychain item, launchers, icon, GitHub repository
(`Riptide879/tideline`) and project folder all carry the new name. A Mac that
ran SuperApp moves over on first launch. Privacy permissions are granted again,
since macOS ties them to the bundle identifier.

## 2. GitHub accounts and git

**Done so far.** Settings → GitHub, the menu and the quick switcher list the
`gh` accounts and switch the active one. Each account can carry a commit name
and email, set as git's global identity when it becomes active. **Let git Use
gh** runs `gh auth setup-git` (only when clicked), after which git in any
terminal follows the active account. Routines can switch the account too.

**Still to do:** answering git by repository owner, so no switching is needed
at all; per-remote commit identity; the VS Code check (all below).

**Goal.** Copy a clone command from GitHub (or press "Open with VS Code"),
paste it into any terminal, whether Terminal, Ghostty or VS Code's, and it
works as the right GitHub account, with commits made under the right name and
email. Two accounts today (`Riptide879` and `greggd-asec`), three to five later.

**Done when:**

- `git clone https://github.com/<owner>/<repo>` copied from GitHub works in any
  terminal for repositories of either account, with no manual switching.
- VS Code's Clone and its Git panel use the same accounts.
- A new clone commits with the email that belongs to its account.
- The menu (and the quick switcher, #4) shows the active account and switches it
  in one click, for the tools that only know about one account at a time, such
  as `gh` itself.

**Approach.**

- **Accounts come from `gh`**, which already holds several accounts with one
  active. Tideline lists them and switches with `gh auth switch`. Nothing new to
  sign in to.
- **Credentials picked by owner, not by switch.** Tideline becomes git's
  credential helper for github.com. When git asks for a password it says which
  repository it is for, so Tideline answers with the token of the account that
  owns it (an `owner → account` table, like the one Tideline already uses to read
  its manifest). Copy-pasted HTTPS commands then just work, anywhere.
- **Commit identity by remote.** A managed block in `~/.gitconfig` uses git's
  `includeIf "hasconfig:remote.*.url:…"` so a repository whose remote is
  `github.com/<work org>/…` commits as the work identity, and the rest as
  personal (the GitHub no-reply address, since your personal account blocks
  pushes that expose your email).
- **VS Code** uses git's credential helper when its own GitHub sign-in for git is
  off (`"github.gitAuthentication": false`). Tideline checks and offers to set it.
- **SSH**, if used: one key per account in a managed `~/.ssh/config` block. SSH
  cannot tell accounts apart by URL the way HTTPS can, so HTTPS is the
  recommended route; SSH follows the active account.

**Open questions.** Which GitHub organizations belong to the work account.

## 3. Work and personal contexts

**Done, as routines.** Settings → Routines edits named routines (Start Work,
Stop Work, Open Apps) that quit, open, open hidden and hide apps, then
optionally switch the default browser and GitHub account and run an Apple
Shortcut. They live in the manifest, run from the menu, the quick switcher or
`tideline://routine/<id>`, and a Shortcut with one Open URLs action keeps desktop
buttons and Focus automations working. Apps missing on a Mac are skipped there.

**Still to do:** a native "Run Routine" Shortcuts action (App Intents, below),
and an explicit "not on this Mac" list per routine if skipping missing apps
turns out not to be enough.

**Goal.** Replace the Apple Shortcuts that open and close apps when Focus
changes with contexts defined and edited in Tideline, so adding or dropping an
app is a change in Tideline, not in another app.

A context is a named set of changes, applied together:

- apps to open and apps to quit (Slack, Chrome or Safari, Notion or Notes, …)
- the default browser
- the active GitHub account (#2)
- the Focus to turn on (Tideline runs your existing Focus shortcut by name with
  `shortcuts run`, since apps cannot set Focus directly)

**Done when:**

- Work and Personal are defined in Settings, in a list of apps with open or
  quit for each, without touching Shortcuts.
- Switching takes one click from the menu, the quick switcher (#4), or a
  `tideline://context/work` link.
- The flexibility Shortcuts gives you stays: Tideline offers "Switch Context"
  as a Shortcuts action, so desktop buttons, widgets and Focus automations
  ("when Work Focus turns on, switch to Work") still work.
- Contexts live in the manifest, so both Macs share them, and either Mac can
  say "skip these apps here".

**Approach.** Shortcuts, Spotlight and Siri actions come from Apple's App Intents
framework. Its build step runs as part of an Xcode build, which may mean adding
an Xcode project alongside the Swift package; the `tideline://` link works
either way, so contexts do not wait on it.

**Open questions.** Your current Shortcuts would be the best starting
specification. Exported `.shortcut` files or screenshots of each one are enough.

## 4. Quick switcher

**Done so far.** ⌥Space (changeable; ⌘Space once Spotlight's is moved) opens a
Spotlight-style panel: three columns of one-click switches (routines, default
browser, GitHub account) above a search box that finds installed apps and asks
Apple Intelligence's on-device model, streaming the answer into the panel.

**Still to do:** files in the search (`NSMetadataQuery`); letting Apple
Intelligence propose a switch ("switch to work") for one click to confirm; and
the same actions in the real Spotlight through App Intents.

**Goal.** Press a shortcut and get a search panel like Spotlight, with a row of
one-click switches above the results: context (Work or Personal), default
browser, and GitHub account.

**Done when:**

- A shortcut you choose opens the panel; the top row switches in one click and
  shows what is active.
- Typing searches apps and files the way Spotlight does, from Spotlight's own
  index.
- The same switches also appear in the real Spotlight as actions.

**Approach.** Spotlight cannot show extra buttons above its results, so there are
two parts, both worth having:

- **Tideline's own panel** on a shortcut. It can take ⌘Space if Spotlight's
  shortcut is moved, or sit beside it on ⌥Space. Search uses Spotlight's index
  (`NSMetadataQuery`), so apps and files come up as they would in Spotlight. It
  will not have Spotlight's web, calculator or Siri suggestions.
- **Actions in the real Spotlight**, from the same App Intents as #3: typing
  "Work" in Spotlight offers "Switch to Work", and so on.

**Effort.** Medium for the panel. The Spotlight actions come almost free once #3
has App Intents.

## 5. Install wizard and uninstall

**Uninstall: done.** Settings → General → Uninstall… removes Tideline and
everything it put on the Mac: launchers, login item, saved token, settings,
caches and permissions, and switches keyboard auto-brightness back on if
Trackpad Edges turned it off. Apps it installed stay.

**Wizard.** A first-run window that takes a new Mac from nothing to set up:

1. permissions, with live status
2. GitHub accounts (#2): which `gh` accounts are signed in, and signing in if needed
3. the manifest source
4. which context this Mac starts in (#3)
5. the apps the manifest lists, to install now (tick or untick each)
6. launchers and opening at login

**Done when** a Mac with only the repository cloned and `make install` run
reaches the state of the other Mac by following the wizard, and the wizard can
be reopened from Settings.

**Open question.** Getting Tideline onto a new Mac at all: today it is
`xcode-select --install`, `gh auth login`, clone, `make install`. A one-line
bootstrap script could do those steps; a downloadable signed app would need an
Apple developer certificate.

## 6. Per-app uninstall

**Goal.** Uninstall any app in the Apps list from Tideline.

**Done when** a row's menu offers **Uninstall**, which:

- quits the app and moves it to the Trash; casks Homebrew installed go through
  `brew uninstall --cask`, so Homebrew stays consistent
- optionally removes its settings and caches as well, using the cleanup paths
  Homebrew's catalog lists for most apps
- asks whether to also take it out of the manifest, so it does not come back
  on the next sync, or to uninstall it from every Mac

**Notes.** Apps from installer packages (NetBird) leave files outside
Applications, so they use the vendor's uninstaller where there is one.

## 7. Settings sync

**Goal.** Change something on one Mac (Ghostty to purple, a VS Code theme or
extension) and find it the same on the other.

**Done when:**

- VS Code's settings, keybindings, snippets and extensions match on both Macs.
- Ghostty's config matches, and a change on one appears on the other at its
  next sync.
- The same works for a handful of other apps (Rectangle, Itsycal), chosen in the
  manifest.

**Approach.**

- **VS Code** has this built in: Settings Sync already syncs settings,
  keybindings, extensions, snippets and profiles. It needs the same sync account
  on both Macs; it can be your personal account even where VS Code's git uses the
  work one. Tideline checks it is on and on the same account, rather than
  re-implementing it. VS Code profiles (Work, Personal) could follow the context
  (#3).
- **Ghostty and other apps** keep their settings in files (`~/.config/ghostty/config`)
  or preferences. Tideline stores chosen ones in the repository and applies them
  on sync, keeping a backup before overwriting. When both Macs change the same
  file, it shows the difference and lets you choose, rather than one side
  silently winning.
- **Never synced:** anything holding secrets (tokens, keys, signed-in sessions).
