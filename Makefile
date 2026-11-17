# SwiftPM compiles; this wraps the binary into Tideline.app, signs it, and
# installs it. Needs Xcode or the Command Line Tools, nothing else.

APP       := Tideline
BUNDLE_ID := com.gregg.tideline
BUNDLE    := build/$(APP).app
# Where `make install` puts the app: /Applications, or ~/Applications for an
# account that may not write there (a standard user on a managed Mac).
# `make install INSTALL_DIR=...` chooses.
INSTALL_DIR ?= $(shell [ -w /Applications ] && echo /Applications || echo "$(HOME)/Applications")
INSTALL   := $(INSTALL_DIR)/$(APP).app

# Signing identity. Ad-hoc ("-") works on any Mac with no setup, but its
# signature changes on every build, so macOS drops the Screen Recording and
# Accessibility grants each time. `make setup` makes a stable identity and
# names it in Config/Local.mk (gitignored), and the grants survive rebuilds.
SIGN_ID := -
-include Config/Local.mk

BIN_DIR = $(shell swift build -c release --show-bin-path)

.PHONY: all setup check-sources app run install update test icon clean

all: app

# SwiftUI's @State, @Entry, @Animatable, @Previewable and #Preview are macros
# in the macOS 27 SDK. Their plugin comes with Xcode, not the Command Line
# Tools, so on a Mac without Xcode the build fails. Caught here, where it shows
# with Xcode too. Write @ViewState for @State (Support/ViewState.swift).
XCODE_ONLY_MACROS := (@(State|Entry|Animatable|AnimatableIgnored|Previewable)|\#Preview)\b
check-sources:
	@if grep -rnE --include='*.swift' --exclude=ViewState.swift '$(XCODE_ONLY_MACROS)' Sources; then \
		echo "error: the lines above use SwiftUI macros that only build with Xcode."; \
		echo "       Write @ViewState instead of @State, and leave out #Preview, @Entry and @Animatable,"; \
		echo "       so Tideline still builds with just the Command Line Tools."; \
		exit 1; \
	fi

# Once per Mac: a self-signed code-signing identity, named in Config/Local.mk.
setup:
	@tools/setup-signing.sh

app: check-sources
	swift build -c release --product $(APP)
	@rm -rf $(BUNDLE)
	@mkdir -p $(BUNDLE)/Contents/MacOS $(BUNDLE)/Contents/Resources/icons
	@cp $(BIN_DIR)/$(APP) $(BUNDLE)/Contents/MacOS/$(APP)
	@cp Resources/Info.plist $(BUNDLE)/Contents/Info.plist
	@# The icon is an Icon Composer document (default, dark, clear and tinted
	@# appearances). actool, which ships with Xcode 26 or later, compiles it
	@# into an asset catalog plus an .icns for macOS 14-15. Without Xcode, or
	@# with an older one whose actool cannot read it, the pre-built
	@# AppIcon.icns stands in (one appearance only).
	@if xcrun --find actool >/dev/null 2>&1 && \
		xcrun actool Resources/Tideline.icon --compile $(BUNDLE)/Contents/Resources \
			--platform macosx --minimum-deployment-target 14.0 --app-icon Tideline \
			--output-partial-info-plist build/icon-partial.plist >/dev/null 2>&1 && \
		[ -f $(BUNDLE)/Contents/Resources/Assets.car ]; then \
		plutil -replace CFBundleIconFile -string Tideline $(BUNDLE)/Contents/Info.plist && \
		plutil -replace CFBundleIconName -string Tideline $(BUNDLE)/Contents/Info.plist; \
	else \
		cp Resources/AppIcon.icns $(BUNDLE)/Contents/Resources/AppIcon.icns; \
	fi
	@# The starter manifest a new install copies to ~/.config/tideline, and the
	@# icons it refers to by relative path. manifest.yaml in this folder is one
	@# person's own list, read from GitHub, and is not bundled.
	@cp Resources/starter-manifest.yaml $(BUNDLE)/Contents/Resources/starter-manifest.yaml
	@cp icons/* $(BUNDLE)/Contents/Resources/icons/
	@printf 'APPL????' > $(BUNDLE)/Contents/PkgInfo
	@id='$(SIGN_ID)'; \
	if [ "$$id" != "-" ] && ! security find-identity -v -p codesigning | grep -qF "$$id"; then \
		echo "warning: signing identity '$$id' not found, signing ad-hoc."; \
		echo "         Screen Recording and Accessibility will need re-granting after each build."; \
		id=-; \
	fi; \
	if [ "$$id" = "-" ]; then \
		echo "Signing ad hoc (run 'make setup' once so permissions survive rebuilds)."; \
	else \
		echo "Signing with \"$$id\". If macOS asks for your password so codesign can"; \
		echo "use the key, run 'make setup' once more and it will stop asking."; \
	fi; \
	codesign --force --sign "$$id" --identifier $(BUNDLE_ID) $(BUNDLE)
	@echo "Built $(BUNDLE)"

run: app
	@pkill -x $(APP) 2>/dev/null || true
	open $(BUNDLE)

# One copy, at a fixed path: two bundles with the same identifier compete for
# the same privacy grants.
install: app
	@pkill -x $(APP) 2>/dev/null || true
	@mkdir -p "$(INSTALL_DIR)"
	@rm -rf "$(INSTALL)"
	ditto $(BUNDLE) "$(INSTALL)"
	@echo "Installed $(INSTALL)"
	open "$(INSTALL)"

# The newest code, built and installed over this copy. Settings, the manifest
# and permissions stay.
update:
	git pull --ff-only
	$(MAKE) install

# The tests use Swift Testing, which comes with the Command Line Tools as well
# as Xcode (XCTest comes only with Xcode). SwiftPM does not always pass the
# compiler the folder of Swift Testing's macro plugin when only the tests
# changed ("plugin for module 'TestingMacros' not found"), so it is named here.
TESTING_PLUGINS = $(shell d="$$(dirname "$$(dirname "$$(xcrun --find swift)")")/lib/swift/host/plugins/testing"; [ -d "$$d" ] && echo "$$d")
test:
	swift test $(if $(TESTING_PLUGINS),-Xswiftc -plugin-path -Xswiftc "$(TESTING_PLUGINS)")

# Regenerates Resources/AppIcon.icns, plus a contact sheet of the icon family.
# Refreshes Resources/AppIcon.icns, the fallback for builds without Xcode,
# from Tideline.icon at every size, and draws the icon family preview.
ICONSET := build/icon/AppIcon.iconset
ICTOOL = $(shell xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool
icon:
	@rm -rf $(ICONSET) && mkdir -p $(ICONSET)
	@for size in 16 32 128 256 512; do \
		"$(ICTOOL)" Resources/Tideline.icon --export-image --output-file $(ICONSET)/icon_$${size}x$${size}.png \
			--platform macOS --rendition Default --width $$size --height $$size --scale 1 >/dev/null && \
		"$(ICTOOL)" Resources/Tideline.icon --export-image --output-file $(ICONSET)/icon_$${size}x$${size}@2x.png \
			--platform macOS --rendition Default --width $$size --height $$size --scale 2 >/dev/null; \
	done
	iconutil -c icns $(ICONSET) -o Resources/AppIcon.icns
	swift tools/IconGen/main.swift build/icon/family.icns build/icon-family.png

clean:
	rm -rf build .build
