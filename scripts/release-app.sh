#!/usr/bin/env bash
# Build, sign, notarize, and verify a public CacheLens DMG.
# Usage: SIGNING_IDENTITY="Developer ID Application: ..." \
#        NOTARY_PROFILE=CacheLens scripts/release-app.sh 0.1.0
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

VERSION="${1:?usage: scripts/release-app.sh <version> [output-dir]}"
OUT_DIR="${2:-dist}"
APP="$OUT_DIR/CacheLens.app"
DMG="$OUT_DIR/CacheLens.dmg"
CHECKSUM="$DMG.sha256"

: "${SIGNING_IDENTITY:?set SIGNING_IDENTITY to a Developer ID Application identity}"
: "${NOTARY_PROFILE:?set NOTARY_PROFILE to a notarytool keychain profile}"

if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.-]+)?$ ]]; then
	echo "error: invalid version: $VERSION" >&2
	exit 1
fi

SOURCE_MARKETING_VERSION="$(awk -F'"' '/public static let marketing/ {print $2}' Sources/CacheLensCore/Version.swift)"
if [[ -z "$SOURCE_MARKETING_VERSION" ]]; then
	echo "error: could not read CacheLensVersion.marketing from Sources/CacheLensCore/Version.swift" >&2
	exit 1
fi
if [[ "$SOURCE_MARKETING_VERSION" != "$VERSION" ]]; then
	echo "error: version mismatch: release arg is '$VERSION' but CacheLensVersion.marketing is '$SOURCE_MARKETING_VERSION'" >&2
	echo "       update Sources/CacheLensCore/Version.swift before cutting the release." >&2
	exit 1
fi

MARKETING_VERSION="$VERSION" scripts/package-app.sh "$OUT_DIR"

echo "==> signing $APP (inside-out: nested bundles, then .app)"
# SwiftPM resource bundles live under Contents/MacOS/*.bundle and are separate
# code objects. Signing only the outer .app leaves them unsigned and fails
# `codesign --verify --deep --strict` / notarization. Sign inside-out.
shopt -s nullglob
for nested in "$APP"/Contents/MacOS/*.bundle; do
	echo "    codesign $nested"
	codesign --force --options runtime --timestamp --sign "$SIGNING_IDENTITY" "$nested"
done
shopt -u nullglob
if [[ -f "$APP/Contents/MacOS/cachelens-cli" ]]; then
	echo "    codesign $APP/Contents/MacOS/cachelens-cli"
	codesign --force --options runtime --timestamp --sign "$SIGNING_IDENTITY" "$APP/Contents/MacOS/cachelens-cli"
fi
codesign --force --options runtime --timestamp --sign "$SIGNING_IDENTITY" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/CacheLens.app"
ln -s /Applications "$STAGE/Applications"

echo "==> creating $DMG"
rm -f "$DMG" "$CHECKSUM"
hdiutil create -quiet -volname CacheLens -srcfolder "$STAGE" -ov -format UDZO -imagekey zlib-level=9 "$DMG"
codesign --force --timestamp --sign "$SIGNING_IDENTITY" "$DMG"

echo "==> notarizing $DMG"
NOTARY_ARGS=(--keychain-profile "$NOTARY_PROFILE")
if [[ -n "${NOTARY_KEYCHAIN:-}" ]]; then
	NOTARY_ARGS+=(--keychain "$NOTARY_KEYCHAIN")
fi
xcrun notarytool submit "$DMG" "${NOTARY_ARGS[@]}" --wait
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"
hdiutil verify "$DMG"
spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"

(
	cd "$OUT_DIR"
	shasum -a 256 CacheLens.dmg > CacheLens.dmg.sha256
)

echo "==> release artifacts"
echo "    $DMG"
echo "    $CHECKSUM"
