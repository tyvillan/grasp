#!/usr/bin/env bash
# Builds GRASP and packages it into a minimal .app bundle.
# A bare loose Mach-O executable gets silently reaped by RunningBoardServices
# shortly after launch on modern macOS -- it needs a real bundle for the
# system to treat it as a legitimate long-lived app process.
set -euo pipefail
cd "$(dirname "$0")"

# This project lives in iCloud Drive, and iCloud will happily try to sync
# both .build and the packaged app under build/ -- thousands of churning
# compiler artifacts, plus this script's own rm-rf-then-recreate of the
# .app bundle on every run, are exactly the kind of rapid, mid-write
# filesystem activity iCloud syncs badly. .build got builds up to 400s+
# and sporadic "can't open file" errors; build/ got an outright corrupted
# duplicate ("GRASP 2.app", 0600 permissions, unusable) sitting unnoticed
# next to the real one. Keep both outside iCloud and leave symlinks
# behind, so plain `swift build`/`swift test` stay fast and `open build/
# GRASP.app` keeps working from the usual path. Only applies when the
# project actually is under iCloud -- a normal clone elsewhere is left
# alone and just uses regular local directories.
if [[ "$PWD" == *"/Mobile Documents/"* ]]; then
  for dir in .build build; do
    if [ ! -L "$dir" ]; then
      EXTERNAL_DIR="$HOME/Library/Developer/$(basename "$PWD")-$dir"
      echo "iCloud path detected -- relocating $dir to $EXTERNAL_DIR"
      rm -rf "$dir"
      mkdir -p "$EXTERNAL_DIR"
      ln -s "$EXTERNAL_DIR" "$dir"
    fi
  done
fi

# Both slices in one binary via lipo under the hood, so the app runs
# unmodified on Intel Macs too -- not just the Apple Silicon this is built
# on. SwiftPM puts a universal build under .build/apple/... rather than the
# plain .build/release used for a single-arch build, so the output path is
# asked for rather than assumed.
ARCH_FLAGS=(--arch arm64 --arch x86_64)
swift build -c release "${ARCH_FLAGS[@]}"
BIN_PATH="$(swift build -c release "${ARCH_FLAGS[@]}" --show-bin-path)"

APP_DIR="build/GRASP.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BIN_PATH/GRASP" "$APP_DIR/Contents/MacOS/GRASP"
cp Info.plist "$APP_DIR/Contents/Info.plist"
# GRASP's two typefaces (SIL OFL), registered at launch by GRASPFonts.
mkdir -p "$APP_DIR/Contents/Resources/Fonts"
cp Sources/GRASP/Shared/Fonts/*.ttf Sources/GRASP/Shared/Fonts/OFL-*.txt "$APP_DIR/Contents/Resources/Fonts/"
if [ -f Resources/AppIcon.icns ]; then
  cp Resources/AppIcon.icns "$APP_DIR/Contents/Resources/AppIcon.icns"
fi

# The brand yellow as the app's accent colour (gold in light mode), so the
# system's own selected states, such as the Settings tab strip, follow it.
# Info.plist's NSAccentColorName names it.
#
# Full paths, because actool hands the work to a helper process that can
# outlive the build that started it. One left over from an iPhone build
# resolved "Resources/..." inside GRASPiOS/ and found nothing. actool reports
# errors on stdout, so its output is kept and shown if no catalog comes out.
ACTOOL_LOG="$(mktemp -t grasp-actool)"
if ! xcrun actool "$PWD/Resources/Assets.xcassets" --compile "$PWD/$APP_DIR/Contents/Resources" \
    --platform macosx --minimum-deployment-target 14.0 --accent-color AccentColor \
    --output-partial-info-plist /dev/null >"$ACTOOL_LOG" 2>&1 \
    || [ ! -f "$APP_DIR/Contents/Resources/Assets.car" ]; then
  cat "$ACTOOL_LOG" >&2
  echo "Couldn't compile Resources/Assets.xcassets" >&2
  exit 1
fi
rm -f "$ACTOOL_LOG"

# Desktop widgets. A widget has to be an app extension (.appex), which
# SwiftPM can't produce, so it's built from the GRASPWidgetsMac target in the
# iOS Xcode project -- the same widget code the iPhone uses -- and embedded
# here. Signed below with the rest of the bundle, not by Xcode: this build
# signs everything itself. Derived data stays outside iCloud (see above).
WIDGET_DD="$HOME/Library/Developer/$(basename "$PWD")-widgets-dd"
xcodebuild -project GRASPiOS/GRASPiOS.xcodeproj -scheme GRASPWidgetsMac \
  -configuration Release -destination 'generic/platform=macOS' \
  -derivedDataPath "$WIDGET_DD" ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
  CODE_SIGNING_ALLOWED=NO -quiet build
mkdir -p "$APP_DIR/Contents/PlugIns"
cp -R "$WIDGET_DD/Build/Products/Release/GRASPWidgets.appex" "$APP_DIR/Contents/PlugIns/"

# This project lives on iCloud Drive: Finder/Spotlight sometimes re-stamps
# AppleDouble/resource-fork extended attributes on freshly-created files
# within moments of the cp above (a real race, not just a one-time cleanup),
# and codesign refuses to sign a bundle containing those ("resource fork,
# Finder information, or similar detritus not allowed"). Retry the
# strip+sign a few times to absorb that race rather than failing on it.
SIGNING_IDENTITY="$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')"
SIGN_OK=0
for attempt in 1 2 3 4 5; do
  xattr -cr "$APP_DIR"
  # No --options runtime: Hardened Runtime is meant to pair with Developer
  # ID signing plus notarization for distribution. This build never leaves
  # the machine, so hardening it buys nothing -- and actively costs
  # something real: an unnotarized hardened binary gets silently denied by
  # TCC for privacy-gated APIs (Calendar, Contacts, ...) with no prompt at
  # all, which is exactly the bug that sent us here.
  #
  # Inside out: the widget first (macOS only loads a sandboxed one), then
  # the app. Both carry the App Group they share the widget snapshot
  # through; it's team-prefixed, so no provisioning profile is needed.
  if [ -n "$SIGNING_IDENTITY" ]; then
    if codesign --force -s "$SIGNING_IDENTITY" \
         --entitlements GRASPiOS/WidgetSupport/GRASPWidgets-macOS.entitlements \
         "$APP_DIR/Contents/PlugIns/GRASPWidgets.appex" 2>/tmp/grasp-codesign-err \
       && codesign --force -s "$SIGNING_IDENTITY" --entitlements GRASP.entitlements \
         "$APP_DIR" 2>>/tmp/grasp-codesign-err; then
      echo "Signed with: $SIGNING_IDENTITY (attempt $attempt)"
      SIGN_OK=1
      break
    fi
  else
    # Ad-hoc can't claim a team's App Group; the widgets will just show
    # their "open GRASP" placeholder on such a build.
    if codesign --force -s - "$APP_DIR/Contents/PlugIns/GRASPWidgets.appex" 2>/tmp/grasp-codesign-err \
       && codesign --force -s - "$APP_DIR" 2>>/tmp/grasp-codesign-err; then
      echo "No local signing identity found -- signed ad-hoc"
      SIGN_OK=1
      break
    fi
  fi
  sleep 0.3
done
if [ "$SIGN_OK" -ne 1 ]; then
  cat /tmp/grasp-codesign-err >&2
  echo "codesign failed after retries" >&2
  exit 1
fi
rm -f /tmp/grasp-codesign-err

echo "Built: $APP_DIR"
