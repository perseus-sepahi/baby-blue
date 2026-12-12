#!/bin/bash
# Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0).
#
# Makes and publishes Baby Blue release VERSION in one go:
#   1. builds the app and its disk image, signed with your Developer ID (package_app.py);
#   2. notarizes and staples both (notarize_baby_blue.sh, keychain profile lagoon-notary: the
#      Keychain items keep the app's first name);
#   3. writes the update feed, appcast.xml, signed with Baby Blue's update key (Sparkle's
#      generate_appcast, keychain account lagoon-updates);
#   4. publishes the release on GitHub with the disk image, and the feed on the fork's `updates`
#      branch, where every Baby Blue checks for updates.
#
#   dev/tools/release_baby_blue.sh 0.8.5 [--prerelease] [--notes notes.md]
#
# OPENCODE=/path/to/opencode uses an OpenCode binary on this Mac in place of downloading the
# pinned one; SIGN_IDENTITY picks the Developer ID (its name or SHA-1).
set -euo pipefail

VERSION="${1:?the version, such as 0.8.5}"
shift
# Empty unless --prerelease; expanded with ${…+…}, as macOS's bash 3.2 takes an empty array
# for an unbound variable under set -u.
PRERELEASE=()
NOTES=""
while [ $# -gt 0 ]; do
    case "$1" in
        --prerelease) PRERELEASE=(--prerelease) ;;
        --notes) NOTES="$2"; shift ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
REPOSITORY="perseus-sepahi/baby-blue"
IDENTITY="${SIGN_IDENTITY:-Developer ID Application}"
PYTHON="${PYTHON:-/opt/homebrew/opt/splash/libexec/python/bin/python3}"
SPARKLE="$ROOT/app/.build/artifacts/sparkle/Sparkle/bin"
DIST="$ROOT/dist/release-$VERSION"
IMAGE="$DIST/Baby-Blue.dmg"

if gh release view "v$VERSION" --repo "$REPOSITORY" >/dev/null 2>&1; then
    echo "v$VERSION is published already" >&2
    exit 1
fi
[ -x "$SPARKLE/generate_appcast" ] || (cd app && swift package resolve >/dev/null)

echo "Building Baby Blue $VERSION…"
rm -rf "$DIST"
"$PYTHON" -B dev/tools/package_app.py dmg --version "$VERSION" --macos-min 26.4 --dist "$DIST" \
    --sign "$IDENTITY" ${OPENCODE:+--opencode "$OPENCODE"}

SIGN_IDENTITY="$IDENTITY" dev/tools/notarize_baby_blue.sh "$DIST/Baby Blue.app" "$IMAGE"

echo "Writing the update feed…"
FEED="$DIST/feed"
mkdir -p "$FEED"
cp "$IMAGE" "$FEED/"
[ -n "$NOTES" ] && cp "$NOTES" "$FEED/Baby-Blue.md"
"$SPARKLE/generate_appcast" --account lagoon-updates \
    --download-url-prefix "https://github.com/$REPOSITORY/releases/download/v$VERSION/" \
    --link "https://github.com/$REPOSITORY" ${NOTES:+--embed-release-notes} \
    -o "$FEED/appcast.xml" "$FEED"
grep -q 'sparkle:edSignature' "$FEED/appcast.xml" || { echo "the feed isn't signed" >&2; exit 1; }

echo "Publishing v$VERSION…"
NOTES_ARGS=(--notes "Baby Blue $VERSION. SHA-256 of Baby-Blue.dmg: $(shasum -a 256 "$IMAGE" | cut -d' ' -f1)")
[ -n "$NOTES" ] && NOTES_ARGS=(--notes-file "$NOTES")
gh release create "v$VERSION" "$IMAGE" --repo "$REPOSITORY" --target baby-blue --title "Baby Blue $VERSION" \
    ${PRERELEASE[@]+"${PRERELEASE[@]}"} "${NOTES_ARGS[@]}"

# The feed: the `updates` branch holds appcast.xml alone, replaced by each release.
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cp "$FEED/appcast.xml" "$WORK/"
(
    cd "$WORK"
    git init -q -b updates
    git add appcast.xml
    git -c commit.gpgsign=false commit -q -m "Update feed: Baby Blue $VERSION"
    git push -q --force "https://github.com/$REPOSITORY.git" updates
)
echo "Done: https://github.com/$REPOSITORY/releases/tag/v$VERSION, and the feed offers $VERSION."
