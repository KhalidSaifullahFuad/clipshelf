#!/usr/bin/env bash
# Wrap the SwiftPM binary in a real .app so macOS TCC (Accessibility,
# Screen Recording) can track the grant.
#
# Signing matters: TCC ties the Accessibility grant to the code signature.
#  - Ad-hoc signature → identity changes on EVERY rebuild → the old grant
#    silently stops applying (System Settings still shows the toggle ON).
#  - Stable certificate → grant survives rebuilds. Run scripts/create-dev-cert.sh once.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
APP=.build/ClipShelf.app      # hidden, so Spotlight only offers the copy in Applications
BUNDLE_ID=dev.clipshelf.ClipShelf
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/ClipShelf "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"
cp Resources/Copycat.icns "$APP/Contents/Resources/"

if [[ -z "${SIGN_ID:-}" ]] && security find-identity -p codesigning 2>/dev/null | grep -q '"Typist Dev"'; then
  SIGN_ID="Typist Dev"
fi

if [[ -n "${SIGN_ID:-}" ]]; then
  codesign --force --deep --sign "$SIGN_ID" "$APP"
  echo "Signed with \"$SIGN_ID\" — Accessibility grant survives rebuilds."
else
  codesign --force --deep --sign - "$APP"
  # Drop the now-stale grant so System Settings doesn't show a misleading ON toggle.
  tccutil reset Accessibility "$BUNDLE_ID" >/dev/null 2>&1 || true
  echo "Ad-hoc signed: Accessibility was reset for $BUNDLE_ID — grant it again after launch."
  echo "Tip: run scripts/create-dev-cert.sh once to stop re-granting after every build."
fi
echo "Built $APP  →  open $APP"
