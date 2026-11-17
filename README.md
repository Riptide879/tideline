<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/icon-dark.png">
    <img src="docs/images/icon-light.png" width="128" height="128" alt="The Tideline icon: a sun setting on a wave">
  </picture>
</p>

<h1 align="center">Tideline</h1>

<p align="center">
  One menu-bar app that keeps a work Mac and a personal Mac in step,<br>
  and puts the line between work and the rest of the day where you want it.
</p>

<p align="center">
  macOS 14 or later &nbsp;·&nbsp; Apple silicon &nbsp;·&nbsp; Swift and Apple's frameworks, no third-party code
</p>

<p align="center">
  <img src="docs/images/switches-above-search.jpg" width="600" alt="Tideline's switches for routines, default browser and GitHub account, sitting above macOS's Search or Ask bar">
</p>

<p align="center"><sub>Press ⌘Space as usual: your routines, default browser and GitHub account are one click away, right above Search or Ask.</sub></p>

---

## What it does

| Part | What it does |
| --- | --- |
| **Quick Switcher** | Press ⌘Space and one-click switches appear above Search or Ask: run a routine, change the default browser or the GitHub account. ⌥Space shows them on their own. |
| **Routines** | Start Work, Stop Work and the like: open, hide and quit sets of apps, then switch browser, GitHub account and Focus, all in one go. |
| **Default Browser** | Switch from the menu bar, the switcher or a launcher app, with the macOS confirmation answered for you. |
| **GitHub Accounts** | Move `gh` and `git` between accounts in one click, each committing under its own name and email. |
| **Claude Accounts** | Move the Claude app and Claude Code between your personal and work accounts in one click, from a fourth column of switches. |
| **App Manager** | Keeps the apps in your manifest installed, on one Mac or on every Mac that shares it, from GitHub releases, Homebrew or the App Store, checking every download before it is installed. Off until you turn it on. |
| **Screen Capture** | A shortcut, a dragged region, then arrows, boxes, text, numbered steps, emoji stamps, blur and crop before you copy or save. |
| **Trackpad Edges** | Hold a modifier and slide along the trackpad's edge for volume, display brightness and keyboard backlight. |

Each part has its own page in the Tideline window (**Open Tideline…** in the menu-bar menu). Screen Capture, Trackpad Edges, Default Browser, App Manager and Claude Accounts can each be switched off on **General**, and one that is off registers nothing: no shortcut, no trackpad reader, no timer. App Manager and Claude Accounts start off.

## A closer look

### Quick Switcher and routines

The switches sit above Search or Ask without taking its keyboard, and close with it. Search, ask and Siri work as they always do. **Columns** on the Routines & Switcher page picks which of Routines, Browser, GitHub and Claude they show; a column whose part is off on General (Default Browser, Claude Accounts) stays hidden, and with none chosen nothing appears above the bar. A routine is a named set of changes made together. Routines live in your manifest, so Macs that share a manifest share them.

<p align="center"><img src="docs/images/routines.png" width="760" alt="The Routines and Switcher page, editing the Start Work routine"></p>

Every routine has a link, such as `tideline://routine/start-work`, so a Shortcut, a Focus automation, Raycast or a desktop button can run it too.

### Default browser

Every installed browser is listed, with the ones you want in the menu. A click makes it the default and presses **Use …** in the system's confirmation dialog. **Build Launcher** makes a `Set Safari Default.app`-style app for the Dock or Spotlight, and you can drop your own icon onto any browser.

<p align="center"><img src="docs/images/browsers.png" width="760" alt="The Default Browser page listing Safari, Chrome, Firefox and others"></p>

### GitHub accounts

Every account the GitHub CLI is signed in to, with the active one marked. Switching changes what `gh` uses and sets git's commit name and email. **Let git Use gh** makes `git clone`, `pull` and `push` in any terminal and in VS Code follow the active account too.

<p align="center"><img src="docs/images/github.png" width="760" alt="The GitHub Accounts page with two accounts, one active"></p>

### Claude accounts

Turn on **Claude Accounts** on General and the switches get a fourth column, Claude, with your Personal and Work accounts. One click moves both the Claude app and Claude Code in Terminal to the other account.

<p align="center"><img src="docs/images/switcher-claude.png" width="560" alt="The switches with a fourth column, Claude, offering Personal and Work"></p>

The Claude app has no account switcher of its own, so Tideline quits it, swaps in the other account's sign-in, chats, Code sessions and settings, and opens it again; Code sessions running in the app stop. The VM images and Claude Code's program files are shared, so nothing is downloaded twice. Claude Code's login and account are swapped at once; sessions already open in a terminal keep the old one until restarted, and Tideline warns you about them first.

The first time, say which account Claude is signed in to now. The other starts signed out: switch to it once, then sign in to it in the Claude app, and with `/login` in Claude Code.

### App Manager

Your manifest, a YAML file, lists the apps a Mac should have: at first `~/.config/tideline/manifest.yaml` on that Mac, or one file on GitHub that several Macs share. Turned on, App Manager syncs it, shows what is missing, and installs from GitHub releases, a fixed download or Homebrew, or opens the App Store page for App Store apps. Before anything reaches `/Applications` it checks the bundle ID, the code signature, the signing team and notarization. **Add Apps…** searches the App Store and Homebrew together, so you rarely write YAML by hand. The details are in [docs/manifest.md](docs/manifest.md).

<p align="center"><img src="docs/images/apps.png" width="760" alt="The App Manager page listing installed apps from the manifest"></p>

### Screen capture

Press the capture shortcut (⌘⇧2 unless you change it), drag a region, and the editor opens. Mark it up with Draw, Line, Arrow, Rectangle, Ellipse, Highlight, Text, numbered Counters, Emoji, Blur, Pixelate and Crop, then **Copy** or **Save**.

For emoji, pick one from the Mac's emoji picker (the Emoji button or ⌃⌘Space). Each click on the image then stamps it, and holding the click lets you drag it into place.

<p align="center"><img src="docs/images/capture-editor.png" width="760" alt="The capture editor with a box, an arrow, a label, numbered steps and emoji stamps on a screenshot"></p>

### Trackpad edges

Hold ⌘ and slide one finger along the right edge of the trackpad for volume, or the left edge for display brightness. ⌥⌘ on either edge sets the keyboard backlight. The modifiers, edge width, sensitivity and sides can all be changed.

<p align="center"><img src="docs/images/gestures.png" width="760" alt="The Trackpad Edges page with the gestures and their settings"></p>

---

## Install

Tideline is built from source on each Mac rather than downloaded. On a Mac that has never had developer tools that takes about 15 minutes, mostly downloads. It needs no Apple developer account and no Xcode, and leaves nothing for Gatekeeper to quarantine.

**You need:**

- macOS 14 or later. The switches above Search or Ask need macOS 27, where ⌘Space opens Search or Ask; on earlier versions ⌥Space shows them on their own.
- Your Mac login password, for the build tools and for code signing.
- Read access to this repository on GitHub. It is private, so ask its owner to add you ([Sharing Tideline](#sharing-tideline)), then accept the invitation from the email GitHub sends.

An administrator account installs Tideline in `/Applications`; a standard account, as on some managed work Macs, gets it in `~/Applications` instead. Every step below is safe to run again.

### 1. Install Apple's Command Line Tools

```bash
xcode-select --install
```

Click **Install** in the window that opens and wait for it to finish (5 to 15 minutes). If it says the tools are already installed, or you have Xcode, go on. Xcode is not needed.

### 2. Install Homebrew and the GitHub CLI

[Homebrew](https://brew.sh) installs command-line tools, and App Manager can install apps with it. If `brew --version` already works, skip to the last command.

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
```

It asks for your password and explains each thing it does. Then put `brew` on your PATH, in this window and every new one (on Apple silicon; Intel Macs have it already):

```bash
echo 'eval "$(/opt/homebrew/bin/brew shellenv)"' >> ~/.zprofile && eval "$(/opt/homebrew/bin/brew shellenv)"
```

```bash
brew install gh
```

### 3. Sign in to GitHub and get the code

```bash
gh auth login
```

Choose **GitHub.com**, then **HTTPS**, **Yes** to authenticating Git with your GitHub credentials, and **Login with a web browser**. Then clone Tideline wherever you keep code:

```bash
gh repo clone Riptide879/tideline ~/code/tideline
```

```bash
cd ~/code/tideline
```

### 4. Run the installer

```bash
./install.sh
```

[`install.sh`](install.sh) does the rest:

1. Checks macOS and the build tools, and installs the tools if they are missing.
2. Sets up code signing, once per Mac. macOS ties Accessibility and Screen Recording to an app's code signature, so this makes a certificate that exists only on this Mac (`Tideline Local Signing`, in your login keychain) and signs every build with it, and the permissions you grant survive updates. It asks for your Mac login password twice: in a dialog, to trust the certificate for code signing, and then in Terminal (`password to unlock …`; nothing shows as you type), so builds can sign without stopping to ask.
3. Builds Tideline (a minute or two the first time), copies it to Applications and opens it.

Tideline lives in the menu bar (the sun on a wave), with no Dock icon. The first time, it opens the Tideline window on **General**.

| Option | Does |
| --- | --- |
| `--manifest <source>` | Reads apps, browsers and routines from a file on GitHub, or a path on this Mac, instead of this Mac's own manifest ([step 7](#7-your-manifest)) |
| `--app-manager` | Turns App Manager on. Each missing app then waits for you to click **Install** |
| `--auto-install` | Turns App Manager on and lets it install missing apps by itself |

The installer's two halves are also `make setup` and `make install`.

### 5. Grant permissions

On **General**, click **Grant…** next to each permission. System Settings opens at the right list; turn **Tideline** on there. No script can do this for you.

| Permission | What uses it | Without it |
| --- | --- | --- |
| **Accessibility** | Trackpad Edges (volume and brightness keys), Default Browser (pressing **Use …**), Quick Switcher (noticing ⌘Space) | The edges do nothing, the browser confirmation waits for you, and the switches only open with ⌥Space |
| **Screen Recording** | Screen Capture | Captures cannot read the screen |
| **Notifications** (asked the first time) | App Manager, when an app is installed or needs a click | No banners; the menu still shows what is missing |

After granting Screen Recording, quit Tideline (**Quit Tideline** in its menu) and open it again from Applications. A new Screen Recording grant only takes effect on the next launch.

<p align="center"><img src="docs/images/general.png" width="760" alt="The General page with Screen Recording and Accessibility both granted"></p>

### 6. Turn on what you want

A new install has Screen Capture, Trackpad Edges, Default Browser and the Quick Switcher on. **App Manager** and **Claude Accounts** stay off until you turn them on under **General → Components**, since one installs software and the other moves your Claude sign-in.

- **Open at login:** turn on **Open Tideline at login** on General.
- **App Manager:** turn it on, and it lists the apps in your manifest with an **Install** button for each one missing. **Install missing apps automatically**, on its page, lets it install them without asking. Use **Add Apps…** there to add apps from the App Store and Homebrew.
- **GitHub accounts:** run `gh auth login` once more for each other account you use (a work and a personal one, say), then click **Let git Use gh** on the GitHub Accounts page.
- **Claude accounts:** turn on **Claude Accounts**, say which account Claude is signed in to now, then switch once to sign in to the other.
- **Shortcuts:** change the capture shortcut on Screen Capture and the switcher's on Routines & Switcher. If one is taken by another app, the menu says so.

### 7. Your manifest

The browsers in the Default Browser menu, your routines and App Manager's list of apps all live in one YAML file, the manifest. Each Mac starts with its own, at `~/.config/tideline/manifest.yaml`, made from [the starter](Resources/starter-manifest.yaml): the common browsers, and no apps or routines. The Routines & Switcher page and App Manager's **Add Apps…** save to it. Edit it by hand in any editor, then `open tideline://sync` to have Tideline read it again, or edit it in Tideline with `open tideline://manifest`. The format is in [docs/manifest.md](docs/manifest.md).

**One manifest for all your Macs.** Keep it in a private GitHub repository of your own, and point every Mac at it. On the first Mac:

```bash
cd ~/.config/tideline && git init -b main && git add manifest.yaml icons && git commit -m "My Tideline manifest"
```

(If git asks who you are, run `git config --global user.name "Your Name"` and `git config --global user.email you@example.com` first.)

```bash
gh repo create tideline-manifest --private --source ~/.config/tideline --push
```

Then, on that Mac and on each other one after installing:

```bash
cd ~/code/tideline && ./install.sh --manifest "https://github.com/$(gh api user --jq .login)/tideline-manifest/blob/main/manifest.yaml"
```

Tideline reads the file with your `gh` login and saves edits back to it as commits, so every Mac sees them at its next sync.

<details>
<summary><b>On the maintainer's Macs</b></summary>

<br>

[`manifest.yaml`](manifest.yaml) in this repository is the maintainer's own list. A Mac that should install everything in it:

```bash
./install.sh --manifest https://github.com/Riptide879/tideline/blob/main/manifest.yaml --auto-install
```

A Mac that ran Tideline before App Manager became opt-in keeps its settings: App Manager, automatic installs and this manifest stay on.

</details>

### 8. Check it works

- [ ] **General** shows Accessibility and Screen Recording as **Granted**.
- [ ] **⌘Space** opens Search or Ask with the switches above it (macOS 27). **⌥Space** shows them on their own.
- [ ] **⌘⇧2** freezes the screen for a region capture; dragging a region opens the editor.
- [ ] Holding **⌘** and sliding a finger up the right edge of the trackpad raises the volume.
- [ ] Choosing a browser in the menu makes it the default, with no dialog left waiting.
- [ ] With App Manager on, its page says **Synced** with no error under the manifest source.

<details>
<summary><b>Coming from SuperApp, Glimpse or EdgeSlide?</b></summary>

<br>

On its first launch, Tideline takes over from the tools it replaced:

- **SuperApp**: Tideline copies its settings, Application Support folder and saved GitHub token, rebuilds its "Set X Default" launchers, then quits SuperApp and moves it to the Trash. Permissions belong to each app, so grant them again for Tideline. If SuperApp opened at login, turn **Open Tideline at login** on.
- **Glimpse and EdgeSlide**: Tideline copies their settings, including a custom capture shortcut, and offers to quit both. Left running, they would hold the capture shortcut and double every trackpad step. Remove them from **System Settings → General → Login Items**.
- **The old browser applets**: **Build All Launchers** on Default Browser replaces them. It overwrites only launchers it made itself, or ones the old script made.

</details>

## Sharing Tideline

To let a coworker install Tideline, the repository's owner adds them on GitHub (**Settings → Collaborators → Add people**), or from Terminal with their GitHub login:

```bash
gh api -X PUT repos/Riptide879/tideline/collaborators/THEIR-LOGIN
```

They accept the invitation from GitHub's email, then follow [Install](#install) from step 1. Their Tideline starts with its own manifest and App Manager off, so it never lists or installs the owner's apps, and never writes to this repository. Collaborators on a personal repository can push to it, so add only people you would trust with that.

## Updating

```bash
make update
```

This pulls the newest code, builds it and installs it over the old copy. Settings, your manifest and permissions stay: the new build is signed with the same identity. If a build stops to ask for your password so `codesign` can use the key, run `make setup` once more and it will stop asking.

## Troubleshooting

**`gh repo clone` says "Could not resolve to a Repository".** Your GitHub account cannot read it yet. Accept the invitation (from GitHub's email, or [github.com/notifications](https://github.com/notifications)), and check with `gh auth status` that you are signed in as the invited account.

**`./install.sh: Permission denied`.** The file lost its executable bit, for example in a downloaded zip. Run `bash install.sh` instead.

**Tideline went to `~/Applications`, not `/Applications`.** Your account may not write to `/Applications` (a standard account on a managed Mac). It works the same from there. To choose, run `make install INSTALL_DIR=/Applications` as an administrator.

**`make install` sits at "Signing with …" and does nothing.** macOS is asking for your password so `codesign` can use the signing key, in a dialog that may be behind other windows. Enter it and click **Always Allow**. Or press Ctrl-C, run `make setup` (which sets this up once, in Terminal) and then `make install`.

**`make install` fails with "plugin for module 'SwiftUIMacros' not found".** The checkout predates the fix for building with just the Command Line Tools. Run `git pull` and try again.

**`xcrun: error: invalid active developer path`, or `make` asks to install developer tools.** The Command Line Tools are missing, or were removed by a macOS update. Run `xcode-select --install`, let it finish, then run the command again.

**A permission shows as granted in System Settings, but Tideline says it is not.** The build was signed with a different identity, usually because it was built before `make setup`. Run `make setup` and `make install`. Then, in **System Settings → Privacy & Security**, select Tideline in the Accessibility and Screen Recording lists, remove it with **−**, and click **Grant…** in Tideline again. To clear both grants from Terminal instead:

```bash
tccutil reset Accessibility com.gregg.tideline
```

```bash
tccutil reset ScreenCapture com.gregg.tideline
```

**Captures fail, or come out empty, right after granting Screen Recording.** Quit Tideline and open it again.

**No switches above Search or Ask.** They need macOS 27, Accessibility, **Show the switches above Search or Ask** on the Routines & Switcher page, and at least one of its **Columns** ticked (with its part on). **⌥Space** shows them on any macOS.

**A shortcut does nothing.** Another app has it; the menu-bar menu shows "⚠︎ … is taken by another app". Pick another on the Screen Capture or Routines & Switcher page.

**Switching browsers leaves the confirmation dialog open.** Tideline presses the dialog's button with Accessibility, and matches its English title ("Use …"). With Accessibility granted and macOS in another language, press it yourself.

**Trackpad edges do nothing.** Check Accessibility, and that Trackpad Edges is on. Its status is written to `~/Library/Caches/com.gregg.tideline/gestures-status.json`.

**App Manager shows a 404 for the manifest.** GitHub answers a private file fetched without a credential with 404. Sign in with `gh auth login` as an account that can read that repository, or add a token on the App Manager page.

**App Manager lists apps you did not add.** Its manifest source is someone else's file. Point it back at this Mac's own with **⋯ → Use This Mac's Own Manifest** on App Manager, or `./install.sh --manifest ~/.config/tideline/manifest.yaml`.

**Claude did not switch.** Tideline never forces Claude to quit. If Claude asked you something as it was quitting, or did not quit within 15 seconds, nothing changed; answer it and switch again. A notification says what happened.

**Anything else.** Tideline logs what it does:

```bash
/usr/bin/log stream --level info --predicate 'subsystem == "com.gregg.tideline"'
```

## Links

Everything Tideline does from its menu also has a `tideline://` link, for Shortcuts, Raycast, a Focus automation or `open` in Terminal:

| Link | Does |
| --- | --- |
| `tideline://routine/<id>` | Runs a routine, such as `start-work` |
| `tideline://browser/<bundle id or manifest id>` | Makes that browser the default |
| `tideline://switcher` | Shows or hides the switches on their own |
| `tideline://capture` | Starts a region capture |
| `tideline://sync` | Re-reads the manifest |
| `tideline://manifest` | Opens the manifest editor |
| `tideline://catalog/<search>` | Opens Add Apps, optionally searching |
| `tideline://settings/<page>` | Opens a page: `about`, `general`, `routines`, `browsers`, `github`, `claude`, `apps`, `capture` or `gestures` |

No link installs anything, and a routine only does what it lists.

## Uninstall

Use **Uninstall…** at the bottom of **General** rather than dragging Tideline to the Trash. It lists what it will remove, then removes the launcher apps it built, its login item and saved tokens, its settings, caches and permissions, and Tideline itself. If Claude Accounts is keeping the account not in use, switch to it first to keep using it; its files go to the Trash with Tideline's. Apps Tideline installed, your default browser and your manifest (`~/.config/tideline`, or the file on GitHub) stay as they are.

## More

- [docs/manifest.md](docs/manifest.md): the manifest, App Manager's sources and checks, browsers and routines in YAML
- [docs/development.md](docs/development.md): building, the command-line tool, diagnostics, and how these screenshots are made
- [ROADMAP.md](ROADMAP.md): what comes next
