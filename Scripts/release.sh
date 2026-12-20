#!/bin/bash
#
# Builds a Developer ID–signed, notarized Windlass.app and zips it for a GitHub Release.
#
#   Scripts/release.sh                 # archive, export, notarize, staple, zip
#   Scripts/release.sh --no-notarize   # stop after signing, to check signing on its own
#
# Output: build/release/Windlass-<version>.zip, where <version> is MARKETING_VERSION.
#
# Needs the "Developer ID Application" certificate (with its private key) in a keychain, and
# notarization credentials, either:
#   - a keychain profile, saved once with
#       xcrun notarytool store-credentials windlass-notary \
#         --key AuthKey_XXXX.p8 --key-id XXXX --issuer <issuer-id>
#     (set NOTARY_PROFILE to use a profile with another name), or
#   - NOTARY_KEY_PATH, NOTARY_KEY_ID and NOTARY_ISSUER_ID in the environment (used in CI).

set -euo pipefail

cd "$(dirname "$0")/.."

NOTARIZE=1
case "${1:-}" in
"") ;;
--no-notarize) NOTARIZE=0 ;;
*) echo "usage: $0 [--no-notarize]" >&2; exit 2 ;;
esac

OUT=build/release
ARCHIVE="$OUT/Windlass.xcarchive"
APP="$OUT/export/Windlass.app"

if [ "$NOTARIZE" = 1 ]; then
    if [ -n "${NOTARY_KEY_PATH:-}" ]; then
        NOTARY_AUTH=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")
    else
        NOTARY_AUTH=(--keychain-profile "${NOTARY_PROFILE:-windlass-notary}")
    fi
    # Fail now, not after a full build, if the credentials are missing or wrong.
    xcrun notarytool history "${NOTARY_AUTH[@]}" >/dev/null
fi

rm -rf "$OUT"
mkdir -p "$OUT"

# SwiftPM's git checkouts fail under a global `safe.bareRepository = explicit`; allow them
# for these commands only, without touching any git config.
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.bareRepository GIT_CONFIG_VALUE_0=all

echo "==> Archiving"
# Command-line settings apply to every target, the Swift packages' resource bundles
# included, so the team has to be given here too, not only the identity.
xcodebuild archive \
    -project Windlass.xcodeproj -scheme Windlass -configuration Release \
    -destination 'generic/platform=macOS' -archivePath "$ARCHIVE" \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Developer ID Application" DEVELOPMENT_TEAM=4FGF8EF8MG \
    -quiet

echo "==> Exporting for Developer ID"
xcodebuild -exportArchive \
    -archivePath "$ARCHIVE" -exportOptionsPlist Scripts/ExportOptions.plist \
    -exportPath "$OUT/export" -quiet

VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")
ZIP="$OUT/Windlass-$VERSION.zip"

codesign --verify --deep --strict "$APP"
if codesign -d --entitlements - --xml "$APP" 2>/dev/null | grep -q "get-task-allow"; then
    echo "error: the exported app still has the get-task-allow entitlement; notarization would reject it" >&2
    exit 1
fi
echo "Signed: $(codesign -dvv "$APP" 2>&1 | grep -E '^Authority=Developer ID Application')"

if [ "$NOTARIZE" = 0 ]; then
    ditto -c -k --keepParent "$APP" "$ZIP"
    echo "==> Not notarized: $ZIP (Gatekeeper will block it on other Macs)"
    exit 0
fi

echo "==> Notarizing (usually a few minutes)"
ditto -c -k --keepParent "$APP" "$OUT/notarize.zip"
xcrun notarytool submit "$OUT/notarize.zip" "${NOTARY_AUTH[@]}" --wait --output-format json \
    > "$OUT/notarization.json" || true
STATUS=$(plutil -extract status raw "$OUT/notarization.json" 2>/dev/null || echo "unknown")
if [ "$STATUS" != "Accepted" ]; then
    echo "error: notarization status is '$STATUS':" >&2
    cat "$OUT/notarization.json" >&2
    if ID=$(plutil -extract id raw "$OUT/notarization.json" 2>/dev/null); then
        xcrun notarytool log "$ID" "${NOTARY_AUTH[@]}" >&2
    fi
    exit 1
fi
rm "$OUT/notarize.zip"

echo "==> Stapling"
xcrun stapler staple "$APP"
spctl --assess -vv "$APP"

ditto -c -k --keepParent "$APP" "$ZIP"
echo "==> Done: $ZIP"
