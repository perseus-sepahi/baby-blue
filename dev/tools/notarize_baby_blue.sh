#!/bin/bash
# Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0).
#
# Notarizes a Developer ID-signed Baby Blue build (package_app.py dmg --sign IDENTITY), the app and
# then its disk image, staples both tickets, and checks them as Gatekeeper would.
#
# Once, before the first run, store your notary credentials in the Keychain (you type the
# app-specific password from appleid.apple.com yourself):
#   xcrun notarytool store-credentials lagoon-notary --apple-id YOUR_APPLE_ID --team-id ZY74XX7D42
#
# Then:
#   dev/tools/notarize_baby_blue.sh dist/signed/Baby Blue.app dist/signed/Baby Blue-0.8.0.dmg
set -euo pipefail

APP="${1:?the signed Baby Blue.app}"
IMAGE="${2:?the signed disk image}"
PROFILE="${NOTARY_PROFILE:-lagoon-notary}"
IDENTITY="${SIGN_IDENTITY:-Developer ID Application}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "Notarizing $(basename "$APP")…"
ditto -c -k --keepParent "$APP" "$WORK/Baby Blue.zip"
xcrun notarytool submit "$WORK/Baby Blue.zip" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$APP"

# The disk image again, with the stapled app in it.
VOLUME="$(basename "$IMAGE" .dmg | cut -d- -f1)"
mkdir "$WORK/$VOLUME"
ditto "$APP" "$WORK/$VOLUME/$(basename "$APP")"
ln -s /Applications "$WORK/$VOLUME/Applications"
rm -f "$IMAGE"
hdiutil create -volname "$VOLUME" -srcfolder "$WORK/$VOLUME" -format ULFO "$IMAGE" >/dev/null
codesign --force --sign "$IDENTITY" --timestamp --identifier io.github.perseus-sepahi.lagoon.dmg "$IMAGE"

echo "Notarizing $(basename "$IMAGE")…"
xcrun notarytool submit "$IMAGE" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$IMAGE"

echo "Checking as Gatekeeper would…"
spctl --assess --type execute --verbose=2 "$APP"
spctl --assess --type open --context context:primary-signature --verbose=2 "$IMAGE"
echo "Done: $IMAGE is notarized and stapled."
