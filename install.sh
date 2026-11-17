#!/bin/bash
# Installs Tideline on this Mac: checks the build tools, sets up code signing,
# builds the app, copies it to Applications and opens it. Safe to run again at
# any time; each step checks what is already done.
#
#     ./install.sh                      new install: App Manager off, own manifest
#     ./install.sh --manifest <source>  read apps, browsers and routines from there
#     ./install.sh --app-manager        turn App Manager on (it asks before installing)
#     ./install.sh --auto-install       turn it on and let it install missing apps itself
#
# <source> is a GitHub file (https://github.com/<owner>/<repo>/blob/main/manifest.yaml)
# or a path on this Mac. Without --manifest, Tideline keeps its own manifest
# at ~/.config/tideline/manifest.yaml.
set -euo pipefail

cd "$(dirname "$0")"
BUNDLE_ID=$(sed -n 's/^BUNDLE_ID *:= *//p' Makefile)

manifest=""
app_manager=false
auto_install=false

usage() { sed -n '2,13s/^# \{0,1\}//p' "$0"; }

while [[ $# -gt 0 ]]; do
    case $1 in
        --manifest)
            [[ $# -ge 2 ]] || { echo "error: --manifest needs a GitHub URL or a path" >&2; exit 2; }
            manifest=$2; shift 2 ;;
        --manifest=*) manifest=${1#*=}; shift ;;
        --app-manager) app_manager=true; shift ;;
        --auto-install) app_manager=true; auto_install=true; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "error: unknown option $1" >&2; usage >&2; exit 2 ;;
    esac
done

step() { printf '\n\033[1m==> %s\033[0m\n' "$1"; }
fail() { printf '\nerror: %s\n' "$1" >&2; exit 1; }

# --- 1. This Mac ---------------------------------------------------------------

step "Checking this Mac"
major=$(sw_vers -productVersion | cut -d. -f1)
(( major >= 14 )) || fail "Tideline needs macOS 14 or later; this Mac has $(sw_vers -productVersion)."
echo "macOS $(sw_vers -productVersion) on $(uname -m)"

tools_ready() {
    local dir
    dir=$(xcode-select -p 2>/dev/null) && [[ -x $dir/usr/bin/swift || -x $dir/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift ]]
}

if ! tools_ready; then
    echo "Apple's Command Line Tools are not installed. A window will offer to install"
    echo "them: click Install. This waits for them to finish (5 to 15 minutes)."
    xcode-select --install 2>/dev/null || true
    waited=0
    until tools_ready; do
        sleep 10
        waited=$((waited + 10))
        (( waited % 120 == 0 )) && echo "  still waiting for the Command Line Tools…"
        (( waited < 3600 )) || fail "The Command Line Tools did not finish installing. Run xcode-select --install, then ./install.sh again."
    done
fi
echo "Build tools: $(xcode-select -p)"

# A full Xcode that was never opened has a licence still to accept, and
# refuses to build until it is.
if [[ $(xcode-select -p) == *.app/* ]] && ! xcodebuild -license check >/dev/null 2>&1; then
    fail "Xcode's licence has not been accepted yet. Run: sudo xcodebuild -license accept"
fi

# --- 2. Code signing -----------------------------------------------------------

step "Setting up code signing (once per Mac)"
tools/setup-signing.sh

# --- 3. Settings ---------------------------------------------------------------

if [[ -n $manifest || $app_manager == true ]]; then
    step "Saving settings"
    # Written while Tideline is not running, so it reads them at launch.
    pkill -x Tideline 2>/dev/null && sleep 1 || true
    if [[ -n $manifest ]]; then
        case $manifest in
            https://*|/*|"~"*|file://*) ;;
            *) fail "--manifest takes an https URL or a path, not \"$manifest\"." ;;
        esac
        defaults write "$BUNDLE_ID" apps.manifestSource -string "$manifest"
        echo "Manifest: $manifest"
        if [[ $manifest == https://*github* ]] && ! gh auth status >/dev/null 2>&1; then
            echo "note: a private GitHub file needs a GitHub login. Run 'gh auth login', or add a"
            echo "      token on Tideline's App Manager page."
        fi
    fi
    if [[ $app_manager == true ]]; then
        defaults write "$BUNDLE_ID" modules.apps.enabled -bool true
        echo "App Manager: on"
    fi
    if [[ $auto_install == true ]]; then
        defaults write "$BUNDLE_ID" apps.autoInstall -bool true
        echo "Install missing apps automatically: on"
    fi
fi

# --- 4. Build and install ------------------------------------------------------

step "Building and installing Tideline (a minute or two the first time)"
make install

# --- 5. What is left -----------------------------------------------------------

# As the Makefile chooses: ~/Applications when /Applications is not writable.
if [[ -n ${INSTALL_DIR:-} ]]; then dir=$INSTALL_DIR
elif [[ -w /Applications ]]; then dir=/Applications
else dir=$HOME/Applications; fi
step "Done: $dir/Tideline.app"
cat <<EOF
Tideline is in the menu bar (a sun on a wave). The first time, it opens its window
on General. Still to do there, by hand (macOS lets no script do it):

  1. Click Grant… next to Accessibility, and turn Tideline on in the list that opens.
  2. Click Grant… next to Screen Recording, and turn Tideline on.
  3. Quit Tideline from its menu and open it again, so Screen Recording takes effect.

Then turn on what you want under General > Components. To update later: make update
EOF
