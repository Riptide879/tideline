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
| **App Manager** | Keeps the apps listed in a file on GitHub installed on every Mac, from GitHub releases, Homebrew or the App Store, checking every download before it is installed. |
| **Screen Capture** | A shortcut, a dragged region, then arrows, boxes, text, numbered steps, emoji stamps, blur and crop before you copy or save. |
| **Trackpad Edges** | Hold a modifier and slide along the trackpad's edge for volume, display brightness and keyboard backlight. |

Each part has its own page in the Tideline window (**Open Tideline…** in the menu-bar menu). Screen Capture, Trackpad Edges, Default Browser, App Manager and Claude Accounts can each be switched off on **General**, and one that is off registers nothing: no shortcut, no trackpad reader, no timer. Claude Accounts starts off.

## A closer look

### Quick Switcher and routines

The switches sit above Search or Ask without taking its keyboard, and close with it. Search, ask and Siri work as they always do. A routine is a named set of changes made together, and both Macs share them through the manifest.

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

A YAML manifest in this repository lists the apps every Mac should have. Tideline syncs it, shows what is missing, and installs from GitHub releases, a fixed download or Homebrew, or opens the App Store page for App Store apps. Before anything reaches `/Applications` it checks the bundle ID, the code signature, the signing team and notarization. **Add Apps…** searches the App Store and Homebrew together, so you rarely write YAML by hand. The details are in [docs/manifest.md](docs/manifest.md).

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

Tideline is built from source on your Mac rather than downloaded. That takes a few minutes, needs no Apple developer account, and leaves nothing for Gatekeeper to quarantine.

**You need:**

- macOS 14 or later. The switches above Search or Ask need macOS 27, where ⌘Space opens Search or Ask; on earlier versions ⌥Space shows them on their own.
- Apple's Command Line Tools or Xcode
- Optional: the [GitHub CLI](https://cli.github.com) (`gh`), for GitHub Accounts and for reading the manifest from this private repository

### 1. Get the build tools

```bash
xcode-select --install
```

If Xcode is already installed, skip this. With Xcode, the app icon is built in every appearance (light, dark, clear and tinted); with only the Command Line Tools it uses a ready-made icon.

### 2. Get the code

The repository is private, so clone it signed in as an account that can read it, with the GitHub CLI or git:

```bash
gh repo clone Riptide879/tideline
```

```bash
cd tideline
```

### 3. Set up signing, once per Mac

```bash
make setup
```

macOS ties Accessibility and Screen Recording to an app's code signature. This makes a code-signing certificate that only exists on this Mac (`Tideline Local Signing`, in your login keychain) and has every build use it, so the permissions you grant survive rebuilds and updates. macOS asks for your password once, to trust the certificate for code signing. If it later asks whether `codesign` may use the key, choose **Always Allow**.

If this Mac already has a signing identity from an earlier setup, `make setup` uses it and creates nothing.

### 4. Build and install

```bash
make install
```

This builds `Tideline.app`, copies it to `/Applications` and opens it. Tideline lives in the menu bar (the sun on a wave), with no Dock icon. The first time, it opens the Tideline window on **General**.

### 5. Grant permissions

On **General**, click **Grant…** next to each permission. System Settings opens at the right list; turn **Tideline** on there.

| Permission | What uses it | Without it |
| --- | --- | --- |
| **Accessibility** | Trackpad Edges (volume and brightness keys), Default Browser (pressing **Use …**), Quick Switcher (noticing ⌘Space) | The edges do nothing, the browser confirmation waits for you, and the switches only open with ⌥Space |
| **Screen Recording** | Screen Capture | Captures cannot read the screen |
| **Notifications** (asked the first time) | App Manager, when an app is installed or needs a click | No banners; the menu still shows what is missing |

After granting Screen Recording, quit Tideline (**Quit Tideline** in its menu) and open it again from Applications. A new Screen Recording grant only takes effect on the next launch.

<p align="center"><img src="docs/images/general.png" width="760" alt="The General page with Screen Recording and Accessibility both granted"></p>

### 6. Optional

- **Open at login:** turn on **Open Tideline at login** on General.
- **GitHub accounts:** run `gh auth login` once for each account, then click **Let git Use gh** on the GitHub Accounts page.
- **Claude accounts:** turn on **Claude Accounts** on General, say which account Claude is signed in to now, then switch once to sign in to the other.
- **Your own manifest:** App Manager reads [`manifest.yaml`](manifest.yaml) from this repository, using your `gh` login. To use another file, or a token instead of `gh`, see [docs/manifest.md](docs/manifest.md).
- **Shortcuts:** change the capture shortcut on Screen Capture and the switcher's on Routines & Switcher. If one is taken by another app, the menu says so.

### 7. Check it works

- [ ] **General** shows Accessibility and Screen Recording as **Granted**.
- [ ] **⌘Space** opens Search or Ask with the switches above it (macOS 27). **⌥Space** shows them on their own.
- [ ] **⌘⇧2** freezes the screen for a region capture; dragging a region opens the editor.
- [ ] Holding **⌘** and sliding a finger up the right edge of the trackpad raises the volume.
- [ ] Choosing a browser in the menu makes it the default, with no dialog left waiting.
- [ ] **App Manager** says **Synced** with no error under the manifest address.

<details>
<summary><b>Coming from SuperApp, Glimpse or EdgeSlide?</b></summary>

<br>

On its first launch, Tideline takes over from the tools it replaced:

- **SuperApp**: Tideline copies its settings, Application Support folder and saved GitHub token, rebuilds its "Set X Default" launchers, then quits SuperApp and moves it to the Trash. Permissions belong to each app, so grant them again for Tideline. If SuperApp opened at login, turn **Open Tideline at login** on.
- **Glimpse and EdgeSlide**: Tideline copies their settings, including a custom capture shortcut, and offers to quit both. Left running, they would hold the capture shortcut and double every trackpad step. Remove them from **System Settings → General → Login Items**.
- **The old browser applets**: **Build All Launchers** on Default Browser replaces them. It overwrites only launchers it made itself, or ones the old script made.

</details>

## Updating

```bash
git pull
```

```bash
make install
```

The new build is signed with the same identity, so the permissions stay granted.

## Troubleshooting

**A permission shows as granted in System Settings, but Tideline says it is not.** The build was signed with a different identity, usually because it was built before `make setup`. Run `make setup` and `make install`. Then, in **System Settings → Privacy & Security**, select Tideline in the Accessibility and Screen Recording lists, remove it with **−**, and click **Grant…** in Tideline again. To clear both grants from Terminal instead:

```bash
tccutil reset Accessibility com.gregg.tideline
```

```bash
tccutil reset ScreenCapture com.gregg.tideline
```

**Captures fail, or come out empty, right after granting Screen Recording.** Quit Tideline and open it again.

**No switches above Search or Ask.** They need macOS 27, Accessibility, and **Show the switches above Search or Ask** on the Routines & Switcher page. **⌥Space** shows them on any macOS.

**A shortcut does nothing.** Another app has it; the menu-bar menu shows "⚠︎ … is taken by another app". Pick another on the Screen Capture or Routines & Switcher page.

**Switching browsers leaves the confirmation dialog open.** Tideline presses the dialog's button with Accessibility, and matches its English title ("Use …"). With Accessibility granted and macOS in another language, press it yourself.

**Trackpad edges do nothing.** Check Accessibility, and that Trackpad Edges is on. Its status is written to `~/Library/Caches/com.gregg.tideline/gestures-status.json`.

**App Manager shows a 404 for the manifest.** GitHub answers a private file fetched without a credential with 404. Sign in with `gh auth login` as an account that can read this repository, or add a token on the App Manager page.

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

Use **Uninstall…** at the bottom of **General** rather than dragging Tideline to the Trash. It lists what it will remove, then removes the launcher apps it built, its login item and saved tokens, its settings, caches and permissions, and Tideline itself. If Claude Accounts is keeping the account not in use, switch to it first to keep using it; its files go to the Trash with Tideline's. Apps Tideline installed, your default browser and the manifest on GitHub stay as they are.

## More

- [docs/manifest.md](docs/manifest.md): the manifest, App Manager's sources and checks, browsers and routines in YAML
- [docs/development.md](docs/development.md): building, the command-line tool, diagnostics, and how these screenshots are made
- [ROADMAP.md](ROADMAP.md): what comes next
