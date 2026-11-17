# Development

- [Building](#building)
- [The command-line tool](#the-command-line-tool)
- [Logs and diagnostics](#logs-and-diagnostics)
- [The README's pictures](#the-readmes-pictures)
- [How some of it works](#how-some-of-it-works)
- [Layout](#layout)

## Building

| Command | Does |
| --- | --- |
| `make setup` | Once per Mac: a self-signed code-signing identity, named in `Config/Local.mk` |
| `./install.sh` | Everything a new Mac needs, in order: build tools, `make setup`, settings from its options, `make install` |
| `make install` | Builds `build/Tideline.app`, copies it to `/Applications` (`~/Applications` if that is not writable) and opens it |
| `make update` | `git pull`, then `make install` |
| `make app` | Builds only |
| `make run` | Builds and opens the copy in `build/` |
| `make test` | Unit tests (Swift Testing) for the YAML reader, manifest validation and editing, routines, the app catalog, the switch strip's layout and swapping Claude accounts |
| `make icon` | Refreshes `Resources/AppIcon.icns` from the Icon Composer document (needs Xcode 26) |
| `make clean` | Removes the build folders |

SwiftPM compiles; the Makefile wraps the binary into an app bundle and signs it. There are no package dependencies.

### Only the Command Line Tools

Everything but `make icon` has to work on a Mac with just the Command Line Tools, since that is all the README asks people to install. Three things differ from Xcode:

- **SwiftUI macros.** In the macOS 27 SDK, `@State`, `@Entry`, `@Animatable`, `@Previewable` and `#Preview` are macros, and the plugin that expands them ships with Xcode only. Write `@ViewState` (a typealias for the `State` property wrapper, in [`ViewState.swift`](../Sources/Tideline/Support/ViewState.swift)) instead of `@State`, and leave the others out. `make app` checks for them first (`make check-sources`), so a slip shows on a Mac with Xcode too.
- **Tests.** The Command Line Tools have Swift Testing but not XCTest, so the tests use Swift Testing. `make test` names Swift Testing's macro plugin folder for the compiler, which SwiftPM leaves out when only the tests have changed.
- **The icon.** `actool` comes with Xcode; without it, or with an Xcode older than 26, the build uses the ready-made `Resources/AppIcon.icns`.

Newer SDK classes need a compiler check as well as `#available`, so the code still builds with the older tools a Mac on macOS 14 can run: `NSGlassEffectView` sits inside `#if compiler(>=6.2)`.

### Signing

macOS keys the Screen Recording and Accessibility grants to the app's code signature. An ad-hoc signature changes on every build, so the grants would be lost each time. [`tools/setup-signing.sh`](../tools/setup-signing.sh) (`make setup`) creates `Tideline Local Signing`, a self-signed certificate in the login keychain trusted for code signing only, and names it in `Config/Local.mk` (gitignored). It reuses an identity this Mac already has rather than making another. It also adds `apple:` to the key's partition list (`security set-key-partition-list`, which asks for the login password in Terminal): `security import` leaves only `apple-tool:` there, and without `apple:` macOS stops each build's `codesign` to ask for the password in a dialog. Running it again checks both and fixes only what is missing. To use one of your own, copy [`Config/Local.mk.example`](../Config/Local.mk.example) to `Config/Local.mk` and name it. Without `Config/Local.mk` the build signs ad hoc and still works.

The designated requirement of a self-signed build pins that certificate (`certificate leaf = H"…"`), which is what lets a grant carry over from one build to the next.

### Icon

The icon is [`Resources/Tideline.icon`](../Resources/Tideline.icon), an Icon Composer document: a sun setting on a wave, in glass layers over a coral to plum gradient, with its own darker gradient for dark mode. `make app` compiles it with `actool`, which comes with Xcode, so macOS draws every appearance (light, dark, clear and tinted). Without Xcode the build uses `Resources/AppIcon.icns`, which `make icon` refreshes. The menu-bar icon is the same sun and wave drawn as a template image. The PNGs in [`docs/images`](images) are exported from the same document with `ictool`.

## The command-line tool

The app binary doubles as a command-line tool:

```bash
B=build/Tideline.app/Contents/MacOS/Tideline

$B --plan [manifest.yaml]
$B --fetch [url]
$B --edit-check [url]
$B --save-manifest edited.yaml [url] [--sha <blob sha>]
$B --add-mas 1451685025 [more IDs or apps.apple.com links]
$B --catalog <search terms>
$B --add-homebrew
$B --uninstall-plan
$B --routines [manifest.yaml]
$B --set-routines routines.yaml
$B --run-routine "Start Work" [manifest.yaml]
$B --install-to /tmp/test-apps thaw [manifest.yaml]
$B --build-launcher /tmp/launchers com.brave.Browser Brave [icon.png]
```

- `--plan` changes nothing. It reports what a sync would do, resolves each GitHub source to the exact file it would download, and flags any installed app no longer signed by its pinned team. Run it after editing the manifest.
- `--fetch` reads the configured manifest source (or `url`) the way a sync does, credentials included, and reports the status, which credential was used, and what parsed. It writes nothing.
- `--edit-check` reports what the editor would see: where a save goes, the file's current version, whether this Mac's credential may write, and whether the file parses. `--save-manifest` saves a file there, as the editor does.
- `--add-mas` adds App Store apps to the manifest in one change, skipping any already listed. `--catalog` prints what Add Apps finds and the entry each result would add. `--add-homebrew` adds the Homebrew entry.
- `--uninstall-plan` prints what **Uninstall…** would remove, removing nothing.
- `--install-to` runs the real download, unpack and verify pipeline, but places the app in a scratch folder and leaves Launch Services alone. Homebrew sources are skipped.
- `--build-launcher` builds one launcher, optionally with an icon.
- `--routines` lists each routine's steps and the app every name finds on this Mac, changing nothing. `--set-routines` replaces the manifest's routines with those in a file, as Save does. `--run-routine` runs one for real.

## Logs and diagnostics

```bash
/usr/bin/log stream --level info --predicate 'subsystem == "com.gregg.tideline"'
```

The full path matters in zsh, where `log` is a builtin. Trackpad diagnostics are written to `~/Library/Caches/com.gregg.tideline/gestures-status.json`.

The `tideline://diagnose/…` links are off unless you turn them on, since any web page can open a `tideline://` link. Turn them off again afterwards:

```bash
defaults write com.gregg.tideline debug.diagnostics -bool YES
```

```bash
defaults write com.gregg.tideline debug.diagnostics -bool NO
```

| Link | Does |
| --- | --- |
| `diagnose/snapshot/settings/<page>` | Opens that page and saves a picture of just Tideline's window |
| `diagnose/snapshot/switcher` | The same for the switches, shown on their own |
| `diagnose/snapshot/editor[/<snapshot>]` | Opens the capture editor on a sample, or on an earlier snapshot such as `settings-routines`, marks it up, saves a picture and closes it |
| `diagnose/spotlight` | Presses ⌘Space, records how Search or Ask's windows appear and close (frames, opacity, accessibility tree, notifications) to `spotlight-probe.txt`, and presses Esc |
| `diagnose/spotlight/hover` | The same, with the pointer still for 5 seconds first and then moved, which brings in Siri's categories under the bar. Also saves the bar and the switches together, over the desktop picture |
| `diagnose/spotlight/type` | The same, typing a search instead, which brings in results |
| `diagnose/browser-dialog/<bundle id>` | Asks macOS to switch to that browser, then presses **Keep**, testing the dialog handling without changing anything |

Pictures and probe output go to `~/Library/Caches/com.gregg.tideline/`. Snapshots use Tideline's own Screen Recording grant and capture only Tideline's windows (and, for the hover probe, Siri's bar and the desktop picture), never other apps. While the screen is locked they fall back to drawing the window, which then looks inactive.

## The README's pictures

With the screen unlocked and diagnostics on:

```bash
for page in routines browsers github apps gestures general; do open "tideline://diagnose/snapshot/settings/$page"; sleep 3; done
open "tideline://diagnose/snapshot/editor/settings-routines"; sleep 4
open "tideline://diagnose/spotlight/hover"; sleep 13
```

Then copy them from `~/Library/Caches/com.gregg.tideline/` into [`docs/images`](images): `snapshot-settings-<page>.png` as `<page>.png`, `snapshot-editor-settings-routines.png` as `capture-editor.png`, and `snapshot-switches-above-search.png` as `switches-above-search.jpg` (a JPEG, since the desktop picture makes the PNG large).

## How some of it works

**Following Search or Ask.** On macOS 27 the bar belongs to Siri's process (`com.apple.campo`). Its accessibility notifications say when the search field takes the keyboard (the earliest sign of opening) and when the window moves, resizes and goes away. The window fills the screen while the bar animates in, shrinks to the bar once it has arrived, and fills the screen again both when it closes and when it makes room for its categories or results. Closing fades the window out at once and the others leave it opaque, so while it fills the screen after arriving, its opacity is read every 50 ms. See [`SearchBarWatcher.swift`](../Sources/Tideline/Modules/Switcher/SearchBarWatcher.swift).

**Claude accounts.** The Claude app has no account switcher, and signed builds ignore `CLAUDE_USER_DATA_DIR`, so the account lives in its data folder, `~/Library/Application Support/Claude`. A switch asks the app to quit (never forcing it) and waits for it and its Claude Code sessions. It then moves that folder's account files into `~/Library/Application Support/Tideline/Claude Accounts/<account>/App` and the other account's back, and opens the app. Moves within one volume are renames, so this takes no time whatever the size. The VM images, Claude Code's program files and shader caches stay put for both; everything else, including anything a later version adds, belongs to the account (see [`ClaudeAccounts.swift`](../Sources/TidelineCore/ClaudeAccounts.swift), which puts back anything already moved if a move fails). Claude Code's login is the Keychain item `Claude Code-credentials`, whose access list trusts only `/usr/bin/security`, so Tideline reads and writes it through that tool (written with `security -i`, so the login goes over a pipe rather than in arguments), and keeps the other account's in its own Keychain item. Who Claude Code is signed in as is `oauthAccount` in `~/.claude.json`, swapped the same way; a copy of the file from before the last switch is kept beside the accounts.

**Switching the default browser.** Tideline steps to the front (macOS only shows the confirmation for the app in front), asks through `NSWorkspace`'s default-application API, and presses the dialog's **Use …** button with Accessibility. The dialog names apps by their short bundle name ("Chrome", not "Google Chrome"). If a question is already waiting, Tideline answers it rather than stacking another. If no button can be matched, the dialog's structure is written to `~/Library/Caches/com.gregg.tideline/browser-dialog.txt`.

**GitHub accounts.** Switching runs `gh auth switch` and sets git's global `user.name` and `user.email` to the account's. For `git` in any terminal to follow, git has to ask `gh` for github.com logins, which **Let git Use gh** arranges (`gh auth setup-git`, two lines in `~/.gitconfig`). Until then git keeps whatever its own credential helper saved. Tideline never changes that on its own.

**The YAML reader.** [`YAML.swift`](../Sources/TidelineCore/YAML.swift) reads the subset hand-written config files use: block mappings and lists, quoted and plain scalars, `|`/`>` blocks, one-line `[...]`/`{...}`, and comments. It rejects anchors, aliases, tags and multiple documents with an error that names the line, rather than guessing. Writing it kept the build free of package dependencies.

## Layout

```
Package.swift                SwiftPM: CMultitouch, TidelineCore, Tideline, tests
Makefile                     wraps the binary into Tideline.app and signs it
install.sh                   the installer the README walks through
manifest.yaml                the maintainer's own app list, read from GitHub
Resources/starter-manifest.yaml, icons/
                             bundled: what ~/.config/tideline/manifest.yaml starts as
tools/setup-signing.sh       make setup: the local code-signing identity
tools/IconGen/               the icon generator
docs/                        these pages and the README's pictures
Sources/CMultitouch/         the MTTouch struct layout for MultitouchSupport
Sources/TidelineCore/        no AppKit, unit tested:
  YAML.swift                   the YAML subset reader
  Manifest.swift               entries, sources, validation
  GitHubRelease.swift          which release file to download
  ManifestWriter.swift         saving edits back to the file
  Routines.swift               routines: parsing, writing the section back
  Catalog.swift                Add Apps' App Store and Homebrew search
  SwitchStripLayout.swift      how many switch rows fit above the bar
  ClaudeAccounts.swift         moving the Claude app's account files, Claude Code's account
  Inventory.swift, Versions.swift, ManifestLocation.swift
Sources/Tideline/
  App/                       entry point, delegate, menu, links, CLI commands
  Settings/                  the Tideline window, one page per part
  Support/                   paths, logging, processes, permissions, migration, snapshots
  Modules/Capture/           shortcut, region selection, editor, export
  Modules/Gestures/          trackpad reading, edge gestures, system controls
  Modules/Browsers/          switching, icons, launchers
  Modules/Apps/              manifest sync, locating, downloading, installing
  Modules/Routines/          running routines, finding apps by name
  Modules/Switcher/          the switches, and following macOS's Search or Ask bar
  Modules/Git/               gh accounts, switching, commit identities
  Modules/Claude/            Claude accounts: quitting, swapping and reopening the app, Claude Code's login
Resources/Tideline.icon      the app icon (Icon Composer), compiled by actool
```
