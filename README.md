# Tideline

One menu-bar app for keeping a work Mac and a personal Mac in step, and the
line between work and the rest of the day where you want it. It started as the
productivity setup that used to be three projects and a handful of scripts:

| Module | What it does | Was |
| --- | --- | --- |
| **Screen Capture** | Hotkey, drag a region, annotate (arrows, text, counters, emoji, blur), copy or save | Glimpse |
| **Trackpad Edges** | Hold a modifier and slide along a trackpad edge for volume, brightness and keyboard backlight | EdgeSlide |
| **Default Browser** | Switch the default browser from the menu bar, with per-browser icons and "Set X Default" launcher apps | `set-default-browser.applescript` + `build-browser-applets.sh` |
| **App Manager** | Keeps the apps listed in a YAML file on GitHub installed on every Mac. An MDM-lite for your own machines | new |
| **Routines** | Start Work, Stop Work and the like: open, hide and quit sets of apps, switch the default browser and GitHub account, run a Shortcut | Apple Shortcuts |
| **Quick Switcher** | ⌥Space: one click for a routine, the default browser or the GitHub account, above a search that finds apps and asks Apple Intelligence | new |

Everything is managed in the **Tideline window** (**Open Tideline…** in the menu,
or ⌘, while it is open): a sidebar with About, General, Routines & Switcher,
Default Browser, GitHub Accounts, App Manager, Screen Capture and Trackpad Edges.
"Settings → X" below means that page. Each component has an on/off switch at the
top of its page; one that is off registers nothing: no hotkey, no trackpad
reader, no timer. **About** explains what each part does and what Tideline is
built for.

Requires macOS 14 or later. Built on Apple silicon; no dependencies beyond Xcode
or the Command Line Tools. Where it is headed is in [ROADMAP.md](ROADMAP.md).

Tideline was called SuperApp until October 2026. See "Moving over from SuperApp"
below.

---

## Build and install

```bash
make install        # builds build/Tideline.app, copies it to /Applications, opens it
```

Other targets: `make app` (build only), `make run` (build and open from
`build/`), `make test`, `make icon`, `make clean`.

### Icon

The icon is [`Resources/Tideline.icon`](Resources/Tideline.icon), an Icon
Composer document: a sun setting on a wave, in glass layers over a coral to plum
gradient, with its own darker gradient for dark mode. macOS draws every
appearance from it (light, dark, clear and tinted) at every size. `make app`
compiles it with `actool`, which comes with Xcode; without Xcode the build uses
`Resources/AppIcon.icns`, which `make icon` refreshes. The menu-bar icon is the
same sun and wave drawn as a template image, so it follows the menu bar's
light or dark appearance.

### Signing

macOS keys the Screen Recording and Accessibility grants to the app's code
signature. An ad-hoc signature changes on every build, so the grants are lost
each time. `Config/Local.mk` (gitignored) names a stable identity instead:

```bash
cp Config/Local.mk.example Config/Local.mk   # SIGN_ID := Glimpse Local Signing
```

That is the self-signed certificate already made for Glimpse and EdgeSlide; the
Glimpse README's "Why signing matters here" shows how to create one on a new
Mac. Without `Config/Local.mk` the build signs ad-hoc and still works.

### Permissions

| Grant | Needed by |
| --- | --- |
| Screen & System Audio Recording | Screen Capture |
| Accessibility | Trackpad Edges (media keys, pointer freeze) and Default Browser (pressing "Use …" in the confirmation dialog) |

Settings → General shows both and opens the right pane. Quit and reopen Tideline
after granting Screen Recording.

### Moving over from SuperApp

Tideline has its own bundle identifier (`com.gregg.tideline`) and link scheme
(`tideline://`). On a Mac that ran SuperApp, the first Tideline launch:

- copies SuperApp's settings, moves its Application Support folder (the app
  list cache, icons, Homebrew catalog and install log), and moves a saved
  GitHub token to Tideline's Keychain item
- quits SuperApp, rebuilds its "Set X Default" launchers as Tideline's (the old
  ones open `superapp://` links, which nothing answers any more), moves
  SuperApp to the Trash, and clears its privacy grants

macOS ties privacy permissions to the bundle identifier, so grant Screen
Recording and Accessibility again; the first-run window opens for it. If
SuperApp opened at login, turn **Open Tideline at login** on in Settings →
General.

### Moving over from Glimpse, EdgeSlide and the applets

On first launch Tideline copies your Glimpse and EdgeSlide settings (including a
custom capture shortcut) and offers to quit both apps. Left running, they would
hold the capture hotkey and double every trackpad-edge step. Remove them from
**System Settings → General → Login Items** so they stay gone.

The old `Set Safari Default.app` / `Set Chrome Default.app` applets can be
replaced from **Settings → Browsers → Build All Launchers**. The builder
overwrites only launchers it made itself, or ones the old script made
(`com.gregg.set-*`). The new launchers need no permissions, and the
`defaultbrowser` Homebrew formula is no longer used.

---

## The manifest

[`manifest.yaml`](manifest.yaml) is the list of apps and browsers every Mac
should have. Its header documents every key. A typical entry:

```yaml
apps:
  - name: Thaw
    bundle_id: com.stonerl.Thaw        # how Tideline knows it is installed
    team_id: 456BPWQ6U5                 # who must have signed it
    github: thaw-app/Thaw               # newest release...
    asset: "Thaw_*.zip"                 # ...this file from it
    brew: thaw                          # fallback, tried second
    open_after_install: true
```

Sources are tried in the order written: `github:` (the newest release, with an
optional `asset:` glob and `tag:` pin), `url:` (a fixed https download, with an
optional `sha256:` pin), `brew:` (a Homebrew cask) and `mas:` (a Mac App Store
app, by the number in its apps.apple.com link). `.dmg`, `.zip`, `.tar.gz` and
`.pkg` all install.

### Homebrew itself

The first entry in `apps:` installs Homebrew on a Mac that does not have it:

```yaml
  - name: Homebrew
    path: [/opt/homebrew/bin/brew, /usr/local/bin/brew]
    team_id: 927JGANW46
    github: Homebrew/brew
    asset: "Homebrew*.pkg"
```

It is a command-line tool, so it is found by path rather than bundle ID, and it
installs from the signed, notarized package Homebrew publishes with each
release. Like any package, that needs your administrator password, so it waits
for one click on **Install**. An app whose only remaining source is `brew:`
shows **Waiting for Homebrew** with an **Install Homebrew** button, and retries
on its own once Homebrew is there, whether Tideline installed it or you did. If
a manifest uses `brew:` sources without a Homebrew entry, Settings → Apps offers
to add one (`--add-homebrew` does the same from Terminal).

### Mac App Store apps

```yaml
  - name: WireGuard
    bundle_id: com.wireguard.macos
    mas: 1451685025
```

The App Store only installs from its own window, signed in to your Apple
Account, so Tideline cannot install these unattended. A missing one shows
**Get in App Store**, which opens its page so installing takes one click on
**Get**. You get one notification when it goes missing, not one per launch.
App Store apps need no `team_id`, since Apple signs and delivers them. With the
[`mas`](https://github.com/mas-cli/mas) tool installed, right-click the row
for **Install with mas in Terminal**; `mas` asks for an administrator
password there.

### Adding apps without writing YAML

**Add Apps…** (in Settings → Apps, the menu-bar menu, or
`tideline://catalog/<search terms>`) searches the Mac App Store and Homebrew's
catalog of about 7,000 apps together. Click **Add…** on a result to:

- choose **Apps** or **Browsers**, whether it installs automatically, and
  whether it opens once installed
- see how Tideline will detect it (its bundle ID, from the App Store,
  Homebrew's uninstall rules, or the copy already on this Mac) and whether it
  is pinned to a signing team
- preview the exact YAML, then **Add & Commit**

For a Homebrew app that also publishes GitHub releases, the entry gets a
`github:` source ahead of `brew:`, so Tideline's own checks run on the
download. When the app is already installed here, its real bundle ID and
signing team are used, so it can install unattended on your other Macs.

In the Apps list, right-click a row for:

- **Pin Team…**: pins an installed, unpinned app to the team that signed this
  Mac's copy, so it can install unattended.
- **Remove from Manifest…**: removes the entry for every Mac. It does not
  uninstall anything.

Homebrew's catalog is cached in `~/Library/Application Support/Tideline/Catalog`
and refreshed daily, about 2 MB per download.

### Where it is read from

By default:

```
https://raw.githubusercontent.com/Riptide879/tideline/main/manifest.yaml
```

That is this repository's `main` branch, so every Mac running Tideline picks up
edits on its next sync. For a file on GitHub, Tideline reads it through the
contents API rather than the raw host, which caches for five minutes and
could otherwise hand back the old file just after a change. Until the source can be reached, Tideline uses the copy
bundled into the app, which is this file at build time.

### Private repositories

The repository is private, so reading the manifest needs a GitHub credential.
Tideline uses, in order:

1. A token saved in **Settings → Apps → Add Token…**, kept in the Keychain. The
   narrowest choice is a fine-grained token with read-only **Contents** access
   to this one repository.
2. Otherwise, the GitHub CLI's login (`gh auth token`). On a Mac where you have
   run `gh auth login`, nothing else is needed. Turn this off with **Use the gh
   login** if you would rather it were never read.

`gh` can be signed in to several accounts at once, a work one and a personal
one, with only one *active*. Tideline asks `gh` for the account that owns the
repository it is reading (`Riptide879` for this manifest), whichever is active,
and only falls back to the active account when no signed-in account owns it.
It never switches the active account.

A credential is only attached to https requests for `raw.githubusercontent.com`
and `api.github.com`: the manifest, icons next to it, and release lookups (where
it also lifts the rate limit from 60 to 5,000 an hour). Downloads never carry
it, and neither does any other host.

GitHub answers a private file fetched without a token with a 404, so a 404 in
Settings → Apps usually means "not signed in" rather than "not there".

**Settings → Apps** changes the source. It takes any https URL, or a local file
(point it at your clone while editing, then switch back).

### Editing it in Tideline

**Edit Manifest…** (in Settings → Apps, the menu-bar menu, or
`tideline://manifest`) opens the manifest in an editor:

- It checks the YAML as you type. A syntax error names its line (click it to
  jump there), and the status bar sums up what your edit changes ("adds Brave,
  removes Opera").
- **Commit** saves to GitHub as a commit on the source's branch, with a message
  you can edit. **Save** writes a local file in place. Either way Tideline
  applies the new list at once, and every other Mac picks it up on its next
  sync.
- Right-click any row in the Apps list and choose **Edit in Manifest…** to jump
  to that entry.

Tideline only saves on top of the version you opened. If someone changed the
file on GitHub in the meantime, it refuses, and offers to copy your edits to
the clipboard and reload. It never saves YAML that does not parse. Committing
needs a credential that can push: the `gh` login can; a fine-grained token
needs **Contents: Read and write**.

A save made here is a commit your local clone does not have yet, so
`git pull` before pushing from the clone.

### Hiding rows

Hover over a row in the Apps list and click the eye, or right-click it and
choose **Hide on This Mac**. The Browsers section's **Show** menu hides every
browser this Mac does not have in one go. **Show N hidden** at the bottom
brings them back.

Hiding only affects what this Mac shows. Hidden rows leave the list, the menu
and the badge, and **Install All Missing** skips them. The manifest still
decides what installs on its own; to stop that, edit the entry.

Tideline re-reads the manifest on launch, every `sync_interval_hours` (default
6), after the Mac wakes, and on **Sync Now**. It sends an ETag, so an unchanged
file costs a 304. It caches the last copy that parsed, so an offline launch
still knows the list, and a copy that fails to parse never replaces one that
worked. A bad entry is skipped and reported; the rest still apply.

### What installs on its own

A missing app installs without a click only when all of these hold:

- automatic installs are on (Settings → Apps, and `settings.auto_install` in the
  manifest does not turn them off)
- the entry has `auto_install` on (the default for apps; browsers default off)
- the entry pins a `team_id`
- no password is needed. A `.pkg`, such as NetBird's, always waits for **Install**

Anything else is listed with the reason and an **Install** button. Installs run
one at a time. A failure stays failed until you click Retry, relaunch Tideline,
or change the manifest. Editing the entry is usually the fix, so a changed
manifest retries everything.

Every attempt is appended to
`~/Library/Application Support/Tideline/install-log.jsonl`.

### Trust model

Whoever can edit the manifest decides what gets installed on your Macs, so treat
the repository like a credential: enable 2FA and protect `main`. Within that,
Tideline checks every download before it goes anywhere near `/Applications`:

1. The bundle identifier must be one the entry names.
2. `codesign --verify --deep --strict` must pass.
3. The signing team must equal `team_id`, when one is pinned.
4. Gatekeeper (`spctl --assess`) must accept it as notarized, unless the entry
   says `allow_unnotarized: true`.
5. A `url:` download must match `sha256:`, when one is pinned.

For packages, `pkgutil --check-signature` and `spctl --assess --type install`
cover the same checks. A download that fails any check is deleted; nothing is
installed.

The rest of the design follows the same principles:

- Plain http is refused for both the manifest and downloads.
- Commands run with argument arrays, never through a shell.
- The password prompt comes from macOS itself.
- A disk image with a licence agreement fails to mount rather than being
  accepted on your behalf.
- No `tideline://` link can trigger an install.

---

## Browsers

Everything installed that can open both web links and HTML files is listed, as
are the entries in the manifest's `browsers:` section, whether installed or not.
The menu shows the installed ones; a click switches the default and presses
"Use …" in the system's confirmation dialog.

How a switch works: Tideline steps to the front (macOS only shows the
confirmation for the app in front), asks through `NSWorkspace`'s
default-application API, and presses the dialog's "Use …" button with
Accessibility. The dialog names apps by their short bundle name ("Chrome", not
"Google Chrome"); within the system's own dialog the verb alone is enough. If
a question is already waiting, Tideline answers it rather than stacking
another. If no button can be matched, the dialog's structure is written to
`~/Library/Caches/com.gregg.tideline/browser-dialog.txt`.

To test the dialog handling without changing anything, turn on diagnostics and
ask for a switch that Tideline then declines with "Keep …":

```bash
defaults write com.gregg.tideline debug.diagnostics -bool YES
open tideline://diagnose/browser-dialog/com.apple.Safari
defaults delete com.gregg.tideline debug.diagnostics
```

Leave diagnostics off otherwise; any web page can open a `tideline://` link.

### Adding a browser

```yaml
browsers:
  - name: Brave
    bundle_id: com.brave.Browser
    icon: icons/brave.icns     # optional; relative to manifest.yaml, or an https URL
    brew: brave-browser        # optional; lets Settings install it
```

Find a bundle identifier with `osascript -e 'id of app "Brave Browser"'`. Browsers
are never installed on their own unless the entry says `auto_install: true`.

### Icons

Two ways, the same as the old `defaultbrowser/icons` folder:

- **For every Mac**: put the file in [`icons/`](icons), reference it with
  `icon:`, and push.
- **For this Mac**: drop an `.icns`, PNG, JPEG, or even an `.app` onto the
  browser's icon in **Settings → Browsers**. That overrides the manifest's icon.

Either way it becomes the menu icon and the launcher's icon. Changing an icon
rebuilds that browser's launcher if one exists.

### Launchers and links

**Build Launcher** writes `Set <Browser> Default.app` into `/Applications`
(changeable). A launcher only opens a link:

| Link | Does |
| --- | --- |
| `tideline://browser/<bundle id or manifest id>` | Makes that browser the default |
| `tideline://routine/<id>` | Runs a routine, such as `start-work` |
| `tideline://switcher` | Opens or closes the quick switcher |
| `tideline://capture` | Starts a region capture |
| `tideline://sync` | Re-reads the manifest |
| `tideline://manifest` | Opens the manifest editor |
| `tideline://catalog/<terms>` | Opens Add Apps, optionally searching |
| `tideline://settings/<general\|capture\|gestures\|browsers\|apps\|routines\|github>` | Opens Settings |

The same links work from Raycast, Shortcuts or `open tideline://browser/safari`.

---

## Screen Capture

The capture shortcut (⌘. unless changed) freezes the screen; drag a region and
the editor opens with Select, Draw, Line, Arrow, Rectangle, Ellipse,
Highlight, Text, Counter, Emoji, Blur, Pixelate and Crop, then Copy or Save.

The **Emoji** button shows the emoji it will place. Click it for a picker
(recent picks, a set chosen for marking up screenshots, and a field that takes
any emoji from ⌃⌘Space), then click the capture to stamp it. It lands
selected, so drag it into place or size it with the width slider.

## Quick Switcher

**⌥Space** (change it in **Settings → Routines & Switcher**) opens a panel where
Spotlight would be. Across the top, three columns of one-click switches:
routines, the default browser and the GitHub account, with what is active
ticked. Below them is the search box. Typing finds those switches and the apps
in `/Applications`, and offers to **Ask Apple Intelligence**; ↑↓ and ↩ pick, Esc
closes.

Asking streams the answer into the panel from Apple Intelligence's on-device
model, the one Siri uses (Siri itself cannot be embedded in another app). It
knows your routines, browsers and GitHub accounts, so "what does Start Work do?"
works, and a follow-up can build on the answer before it until the panel
closes. Nothing leaves the Mac. A question (ending in "?", starting with "how" or
"what", or several words that match no app) puts Ask first, so ↩ answers it. It
needs macOS 26 or later with Apple Intelligence turned on; otherwise the row says
why.

To put it on ⌘Space, first move Spotlight's own shortcut in System Settings →
Keyboard → Keyboard Shortcuts → Spotlight, then record ⌘Space in Tideline.

## Routines

A routine is a named set of changes made together, edited in **Settings →
Routines**:

- apps to **quit**, **open**, **open hidden** (launched without a window in the
  way, or hidden if already running) and **hide**, run in that order
- then, optionally, a **default browser**, a **GitHub account** to make active,
  and an **Apple Shortcut** to run (to turn a Focus on, say)

Routines live in the manifest, so both Macs share them and Save is a commit.
Apps are named as Finder shows them; one missing on a Mac is skipped there and
named in the report. Run one from the quick switcher, the menu, **Run Now** in
Settings, or its link, which is how Shortcuts, a Focus automation, a desktop
button or Raycast runs it: a Shortcut with one **Open URLs** action set to
`tideline://routine/start-work`.

```yaml
routines:
  - name: Start Work
    open: [1Password, Claude]
    open_hidden: [Mail, Notion, Notion Calendar, Slack, WhatsApp, Zoom, Google Chrome]
    github: greggd-asec
  - name: Stop Work
    quit: [Mail, Notion, Notion Calendar, Slack, WhatsApp, Zoom, Google Chrome, 1Password, Claude]
    github: Riptide879
```

Settings rewrites the whole `routines:` section when it saves, so comments
inside that section are not kept; the rest of the file is left alone. Any web
page can open a `tideline://` link, though browsers ask first; a routine only
does what it lists.

## GitHub accounts

**Settings → GitHub** lists the accounts the GitHub CLI is signed in to
(`gh auth login` adds one) and switches the active one, as do the menu and the
quick switcher. Each account can carry a commit name and email (**Use GitHub
No-Reply** fills in the private address); switching sets them as git's global
`user.name` and `user.email`.

Switching changes what `gh` uses. For `git clone`, `pull` and `push` in any
terminal to follow, git has to ask `gh` for github.com logins, which **Let git
Use gh** arranges (`gh auth setup-git`, two lines in `~/.gitconfig`). Until then
git keeps whatever its own credential helper saved, usually one account in the
Keychain. Tideline never changes that on its own.

---

## Developer commands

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

- `--plan` changes nothing. It reports what a sync would do, resolves each
  GitHub source to the exact file it would download, and flags any installed app
  no longer signed by its pinned team. Run it after editing the manifest.
- `--fetch` reads the configured manifest source (or `url`) the way a sync
  does, credentials included, and reports the status, which credential was
  used, and what parsed. It writes nothing.
- `--edit-check` reports what the editor would see: where a save goes, the
  file's current version, whether this Mac's credential may write, and whether
  the file parses. `--save-manifest` saves a file there, as the editor does.
- `--add-mas` adds App Store apps to the manifest in one change, skipping any
  already listed. `--catalog` prints what Add Apps finds and the entry each
  result would add.
- `--install-to` runs the real download → unpack → verify pipeline, but places
  the app in a scratch folder and leaves Launch Services alone. Homebrew sources
  are skipped.
- `--build-launcher` builds one launcher, optionally with an icon.
- `--routines` lists each routine's steps and the app every name finds on this
  Mac, changing nothing. `--set-routines` replaces the manifest's routines with
  those in a file, as Save does. `--run-routine` runs one for real.

`make test` runs the unit tests for the YAML reader, manifest validation,
routines, release-asset selection and version comparison.

Logs: `/usr/bin/log stream --level info --predicate 'subsystem == "com.gregg.tideline"'`
(the full path matters in zsh, where `log` is a builtin). Trackpad diagnostics
are written to `~/Library/Caches/com.gregg.tideline/gestures-status.json`.

Pictures of the windows, for checking a layout: with
`defaults write com.gregg.tideline debug.diagnostics -bool YES`, the links
`tideline://diagnose/snapshot/switcher[/ask]/<text>`,
`…/snapshot/settings/<page>` and `…/snapshot/editor` open that window and save
just it (no other app) to `~/Library/Caches/com.gregg.tideline/snapshot-*.png`.
Turn diagnostics off again afterwards; any web page can open a `tideline://` link.

---

## Layout

```
Package.swift                SwiftPM: CMultitouch, TidelineCore, Tideline, tests
Makefile                     wraps the binary into Tideline.app and signs it
manifest.yaml, icons/        the app list; bundled as the first-run fallback
Sources/CMultitouch/         MTTouch struct layout (EdgeSlide's bridging header)
Sources/TidelineCore/        no AppKit, unit tested:
  YAML.swift                   the YAML subset reader
  Manifest.swift               entries, sources, validation
  GitHubRelease.swift          which release file to download
  Routines.swift               routines: parsing, writing the section back
  Inventory.swift, Versions.swift, ManifestLocation.swift
Sources/Tideline/
  App/                       entry point, delegate, menu, links, CLI commands
  Settings/                  SwiftUI settings window, one tab per module
  Support/                   paths, logging, processes, permissions, migration
  Modules/Capture/           Glimpse, unchanged apart from naming
  Modules/Gestures/          EdgeSlide, unchanged apart from naming
  Modules/Browsers/          switching, icons, launchers
  Modules/Apps/              manifest sync, locating, downloading, installing
  Modules/Routines/          running routines, finding apps by name
  Modules/Switcher/          the quick switcher panel and Apple Intelligence answers
  Modules/Git/               gh accounts, switching, commit identities
Resources/Tideline.icon      the app icon (Icon Composer), compiled by actool
tools/IconGen/               the icon generator shared with Glimpse and EdgeSlide
```

The capture and gesture code is Glimpse's and EdgeSlide's with the app shells
removed. Their READMEs' notes on coordinate spaces, the single render path,
multitouch device lifetimes and the keyboard-backlight caveat still apply.

### The YAML reader

`TidelineCore/YAML.swift` reads the subset hand-written config files use: block
mappings and lists, quoted and plain scalars, `|`/`>` blocks, one-line
`[...]`/`{...}`, and comments. It rejects anchors, aliases, tags and multiple
documents with an error that names the line, rather than guessing. Writing it
kept the build free of package dependencies, as Glimpse and EdgeSlide are.

---

## Uninstalling

Dragging Tideline to the Trash leaves things behind, so use **Settings → General
→ Uninstall…**. It lists what it will remove on this Mac, then moves to the
Trash or removes:

- the "Set X Default" launcher apps it built
- the login item and the GitHub token saved in Tideline
- its settings, caches and Application Support folder
- its Screen Recording and Accessibility permissions
- Tideline itself

and switches keyboard auto-brightness back on if Trackpad Edges turned it off.
Apps Tideline installed, your default browser, the manifest on GitHub and
Homebrew stay as they are. `--uninstall-plan` prints the list without removing
anything.

## Not yet

- **Release downloads from private repositories.** The manifest can live in a
  private repo, but `github:` sources must be public releases.
- **Removing apps.** The manifest can only add. An `absent` state is the obvious
  next step, but uninstalling unattended deserves care.
- **Upgrades.** Apps with their own updater (most of these use Sparkle) keep
  themselves current. `min_version` flags an older copy for a one-click update,
  but Tideline does not chase every release.
- **Command-line tools.** Only apps; Homebrew formulae would be a small addition.
- **The EdgeSlide probe** (`edgeslide-probe`) was not carried over; the
  diagnostics file covers most of what it showed.
- The browser dialog clicker matches the English "Use …" button title.
