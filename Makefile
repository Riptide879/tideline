# SwiftPM compiles; this wraps the binary into SuperApp.app, signs it, and
# installs it. Needs Xcode or the Command Line Tools, nothing else.

APP       := SuperApp
BUNDLE_ID := com.gregg.superapp
BUNDLE    := build/$(APP).app
INSTALL   := /Applications/$(APP).app

# Signing identity. Ad-hoc ("-") works on any Mac with no setup, but its
# signature changes on every build, so macOS drops the Screen Recording and
# Accessibility grants each time. Put a stable identity in Config/Local.mk
# (gitignored; see Config/Local.mk.example) and the grants survive rebuilds.
SIGN_ID := -
-include Config/Local.mk

BIN_DIR = $(shell swift build -c release --show-bin-path)

.PHONY: all app run install test icon clean

all: app

app:
	swift build -c release --product $(APP)
	@rm -rf $(BUNDLE)
	@mkdir -p $(BUNDLE)/Contents/MacOS $(BUNDLE)/Contents/Resources/icons
	@cp $(BIN_DIR)/$(APP) $(BUNDLE)/Contents/MacOS/$(APP)
	@cp Resources/Info.plist $(BUNDLE)/Contents/Info.plist
	@cp Resources/AppIcon.icns $(BUNDLE)/Contents/Resources/AppIcon.icns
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
icon:
	@mkdir -p build
	swift tools/IconGen/main.swift Resources/AppIcon.icns build/icon-family.png

clean:
	rm -rf build .build
