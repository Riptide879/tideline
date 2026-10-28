# SwiftPM compiles; this wraps the binary into Tideline.app, signs it, and
# installs it. Needs Xcode or the Command Line Tools, nothing else.

APP       := Tideline
BUNDLE_ID := com.gregg.tideline
BUNDLE    := build/$(APP).app
INSTALL   := /Applications/$(APP).app

# Signing identity. Ad-hoc ("-") works on any Mac with no setup, but its
# signature changes on every build, so macOS drops the Screen Recording and
# Accessibility grants each time. `make setup` makes a stable identity and
# names it in Config/Local.mk (gitignored), and the grants survive rebuilds.
SIGN_ID := -
-include Config/Local.mk

BIN_DIR = $(shell swift build -c release --show-bin-path)

.PHONY: all setup app run install test icon clean

all: app

# Once per Mac: a self-signed code-signing identity, named in Config/Local.mk.
setup:
	@tools/setup-signing.sh

app:
	swift build -c release --product $(APP)
	@rm -rf $(BUNDLE)
	@mkdir -p $(BUNDLE)/Contents/MacOS $(BUNDLE)/Contents/Resources/icons
	@cp $(BIN_DIR)/$(APP) $(BUNDLE)/Contents/MacOS/$(APP)
	@cp Resources/Info.plist $(BUNDLE)/Contents/Info.plist
	@# The icon is an Icon Composer document (default, dark, clear and tinted
	@# appearances). actool, which ships with Xcode, compiles it into an asset
	@# catalog plus an .icns for macOS 14-15. Without Xcode, the pre-built
	@# AppIcon.icns stands in (one appearance only).
	@if xcrun --find actool >/dev/null 2>&1; then \
		xcrun actool Resources/Tideline.icon --compile $(BUNDLE)/Contents/Resources \
			--platform macosx --minimum-deployment-target 14.0 --app-icon Tideline \
			--output-partial-info-plist build/icon-partial.plist >/dev/null && \
		plutil -replace CFBundleIconFile -string Tideline $(BUNDLE)/Contents/Info.plist && \
		plutil -replace CFBundleIconName -string Tideline $(BUNDLE)/Contents/Info.plist; \
	else \
		cp Resources/AppIcon.icns $(BUNDLE)/Contents/Resources/AppIcon.icns; \
	fi
	@# The first-run manifest, and the icons it refers to by relative path.
	@cp manifest.yaml $(BUNDLE)/Contents/Resources/manifest.yaml
	@cp icons/* $(BUNDLE)/Contents/Resources/icons/
	@printf 'APPL????' > $(BUNDLE)/Contents/PkgInfo
	@id='$(SIGN_ID)'; \
	if [ "$$id" != "-" ] && ! security find-identity -v -p codesigning | grep -qF "$$id"; then \
		echo "warning: signing identity '$$id' not found, signing ad-hoc."; \
		echo "         Screen Recording and Accessibility will need re-granting after each build."; \
		id=-; \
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
	@rm -rf $(INSTALL)
	ditto $(BUNDLE) $(INSTALL)
	@echo "Installed $(INSTALL)"
	open $(INSTALL)

test:
	swift test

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
