# The manifest

[`manifest.yaml`](../manifest.yaml) is the list of apps, browsers and routines every Mac should have. Tideline reads it from this repository on GitHub, so a change made on one Mac reaches the other at its next sync. Its header documents every key.

- [Apps](#apps)
- [Where it is read from](#where-it-is-read-from)
- [Editing it](#editing-it)
- [What installs on its own](#what-installs-on-its-own)
- [Trust model](#trust-model)
- [Browsers](#browsers)
- [Routines](#routines)
- [Not yet](#not-yet)

## Apps

A typical entry:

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

Sources are tried in the order written:

| Source | Installs |
| --- | --- |
| `github:` | The newest release, with an optional `asset:` glob and `tag:` pin |
| `url:` | A fixed https download, with an optional `sha256:` pin |
| `brew:` | A Homebrew cask |
| `mas:` | A Mac App Store app, by the number in its apps.apple.com link |

`.dmg`, `.zip`, `.tar.gz` and `.pkg` all install.

### Homebrew itself

The first entry in `apps:` installs Homebrew on a Mac that does not have it:

```yaml
  - name: Homebrew
    path: [/opt/homebrew/bin/brew, /usr/local/bin/brew]
    team_id: 927JGANW46
    github: Homebrew/brew
    asset: "Homebrew*.pkg"
```

It is a command-line tool, so it is found by path rather than bundle ID, and it installs from the signed, notarized package Homebrew publishes with each release. Like any package, that needs your administrator password, so it waits for one click on **Install**. An app whose only remaining source is `brew:` shows **Waiting for Homebrew** with an **Install Homebrew** button, and retries on its own once Homebrew is there. If a manifest uses `brew:` sources without a Homebrew entry, App Manager offers to add one.

### Mac App Store apps

```yaml
  - name: WireGuard
    bundle_id: com.wireguard.macos
    mas: 1451685025
```

The App Store only installs from its own window, signed in to your Apple Account, so Tideline cannot install these unattended. A missing one shows **Get in App Store**, which opens its page so installing takes one click on **Get**. You get one notification when it goes missing, not one per launch. App Store apps need no `team_id`, since Apple signs and delivers them. With the [`mas`](https://github.com/mas-cli/mas) tool installed, right-click the row for **Install with mas in Terminal**.

### Adding apps without writing YAML

**Add Apps…** (on App Manager, in the menu-bar menu, or `tideline://catalog/<search>`) searches the Mac App Store and Homebrew's catalog of about 7,000 apps together. Click **Add…** on a result to:

- choose **Apps** or **Browsers**, whether it installs automatically, and whether it opens once installed
- see how Tideline will detect it (its bundle ID, from the App Store, Homebrew's uninstall rules, or the copy already on this Mac) and whether it is pinned to a signing team
- preview the exact YAML, then **Add & Commit**

For a Homebrew app that also publishes GitHub releases, the entry gets a `github:` source ahead of `brew:`, so Tideline's own checks run on the download. When the app is already installed here, its real bundle ID and signing team are used, so it can install unattended on your other Macs.

In the Apps list, right-click a row for:

- **Pin Team…**: pins an installed, unpinned app to the team that signed this Mac's copy, so it can install unattended.
- **Remove from Manifest…**: removes the entry for every Mac. It does not uninstall anything.
- **Edit in Manifest…**: opens the editor at that entry.

Homebrew's catalog is cached in `~/Library/Application Support/Tideline/Catalog` and refreshed daily, about 2 MB per download.

### Hiding rows

Hover over a row in the Apps list and click the eye, or right-click it and choose **Hide on This Mac**. The Browsers section's **Show** menu hides every browser this Mac does not have in one go. **Show N hidden** at the bottom brings them back.

Hiding only affects what this Mac shows. Hidden rows leave the list, the menu and the badge, and **Install All Missing** skips them. The manifest still decides what installs on its own; to stop that, edit the entry.

## Where it is read from

By default:

```
https://raw.githubusercontent.com/Riptide879/tideline/main/manifest.yaml
```

That is this repository's `main` branch. For a file on GitHub, Tideline reads it through the contents API rather than the raw host, which caches for five minutes and could otherwise hand back the old file just after a change. Until the source can be reached, Tideline uses the copy bundled into the app, which is this file at build time.

Change the source on App Manager. It takes any https URL, or a local file (point it at your clone while editing, then switch back).

Tideline re-reads the manifest on launch, every `sync_interval_hours` (default 6), after the Mac wakes, and on **Sync Now**. It sends an ETag, so an unchanged file costs a 304. It caches the last copy that parsed, so an offline launch still knows the list, and a copy that fails to parse never replaces one that worked. A bad entry is skipped and reported; the rest still apply.

### Private repositories

This repository is private, so reading the manifest needs a GitHub credential. Tideline uses, in order:

1. A token saved with **Add Token…** on App Manager, kept in the Keychain. The narrowest choice is a fine-grained token with read-only **Contents** access to this one repository.
2. Otherwise, the GitHub CLI's login (`gh auth token`). On a Mac where you have run `gh auth login`, nothing else is needed. Turn this off with **Use the gh login** if you would rather it were never read.

`gh` can be signed in to several accounts at once, a work one and a personal one, with only one *active*. Tideline asks `gh` for the account that owns the repository it is reading (`Riptide879` for this manifest), whichever is active, and only falls back to the active account when no signed-in account owns it. It never switches the active account.

A credential is only attached to https requests for `raw.githubusercontent.com` and `api.github.com`: the manifest, icons next to it, and release lookups (where it also lifts the rate limit from 60 to 5,000 an hour). Downloads never carry it, and neither does any other host.

GitHub answers a private file fetched without a token with a 404, so a 404 on App Manager usually means "not signed in" rather than "not there".

## Editing it

**Edit Manifest…** (on App Manager, in the menu-bar menu, or `tideline://manifest`) opens the manifest in an editor:

- It checks the YAML as you type. A syntax error names its line (click it to jump there), and the status bar sums up what your edit changes ("adds Brave, removes Opera").
- **Commit** saves to GitHub as a commit on the source's branch, with a message you can edit. **Save** writes a local file in place. Either way Tideline applies the new list at once, and every other Mac picks it up on its next sync.

Tideline only saves on top of the version you opened. If someone changed the file on GitHub in the meantime, it refuses, and offers to copy your edits to the clipboard and reload. It never saves YAML that does not parse. Committing needs a credential that can push: the `gh` login can; a fine-grained token needs **Contents: Read and write**.

A save made here is a commit your local clone does not have yet, so `git pull` before pushing from the clone.

## What installs on its own

A missing app installs without a click only when all of these hold:

- automatic installs are on (**Install missing apps automatically** on App Manager, and `settings.auto_install` in the manifest does not turn them off)
- the entry has `auto_install` on (the default for apps; browsers default off)
- the entry pins a `team_id`
- no password is needed. A `.pkg` always waits for **Install**

Anything else is listed with the reason and an **Install** button. Installs run one at a time. A failure stays failed until you click Retry, relaunch Tideline, or change the manifest. Editing the entry is usually the fix, so a changed manifest retries everything.

Every attempt is appended to `~/Library/Application Support/Tideline/install-log.jsonl` (**Show Install Log** on App Manager).

## Trust model

Whoever can edit the manifest decides what gets installed on your Macs, so treat the repository like a credential: enable 2FA and protect `main`. Within that, Tideline checks every download before it goes anywhere near `/Applications`:

1. The bundle identifier must be one the entry names.
2. `codesign --verify --deep --strict` must pass.
3. The signing team must equal `team_id`, when one is pinned.
4. Gatekeeper (`spctl --assess`) must accept it as notarized, unless the entry says `allow_unnotarized: true`.
5. A `url:` download must match `sha256:`, when one is pinned.

For packages, `pkgutil --check-signature` and `spctl --assess --type install` cover the same checks. A download that fails any check is deleted; nothing is installed.

The rest of the design follows the same principles:

- Plain http is refused for both the manifest and downloads.
- Commands run with argument arrays, never through a shell.
- The password prompt comes from macOS itself.
- A disk image with a licence agreement fails to mount rather than being accepted on your behalf.
- No `tideline://` link can trigger an install.

## Browsers

Default Browser lists everything installed that can open both web links and HTML files, plus the entries in the manifest's `browsers:` section, installed or not.

```yaml
browsers:
  - name: Brave
    bundle_id: com.brave.Browser
    icon: icons/brave.icns     # optional; relative to manifest.yaml, or an https URL
    brew: brave-browser        # optional; lets Tideline install it
```

Find a bundle identifier with `osascript -e 'id of app "Brave Browser"'`. Browsers are never installed on their own unless the entry says `auto_install: true`.

**Icons**, two ways:

- **For every Mac**: put the file in [`icons/`](../icons), reference it with `icon:`, and push.
- **For this Mac**: drop an `.icns`, PNG, JPEG, or even an `.app` onto the browser's icon on Default Browser. That overrides the manifest's icon.

Either way it becomes the menu icon and the launcher's icon. Changing an icon rebuilds that browser's launcher if one exists.

**Launchers**: **Build Launcher** writes `Set <Browser> Default.app` into `/Applications` (changeable). A launcher only opens a `tideline://browser/…` link, so it needs no permissions of its own.

## Routines

A routine is a named set of changes made together:

- apps to **quit**, **open**, **open hidden** (launched without a window in the way, or hidden if already running) and **hide**, run in that order
- then, optionally, a **default browser**, a **GitHub account** to make active, and an **Apple Shortcut** to run (to turn a Focus on, say)

```yaml
routines:
  - name: Start Work
    open: [1Password, Claude]
    open_hidden: [Mail, Notion, Notion Calendar, Slack, WhatsApp, Zoom, Google Chrome]
    github: work-account
  - name: Stop Work
    quit: [Mail, Notion, Notion Calendar, Slack, WhatsApp, Zoom, Google Chrome, 1Password, Claude]
    github: Riptide879
```

Apps are named as Finder shows them; one missing on a Mac is skipped there and named in the report. Edit routines on the Routines & Switcher page, where **Save** is a commit. It rewrites the whole `routines:` section, so comments inside that section are not kept; the rest of the file is left alone.

Run one from the quick switcher, the menu, **Run Now**, or its link: a Shortcut with one **Open URLs** action set to `tideline://routine/start-work` is how a Focus automation, a desktop button or Raycast runs it.

## Not yet

- **Release downloads from private repositories.** The manifest can live in a private repo, but `github:` sources must be public releases.
- **Removing apps.** The manifest can only add. An `absent` state is the obvious next step, but uninstalling unattended deserves care.
- **Upgrades.** Apps with their own updater (most use Sparkle) keep themselves current. `min_version` flags an older copy for a one-click update, but Tideline does not chase every release.
- **Command-line tools.** Only apps; Homebrew formulae would be a small addition.
