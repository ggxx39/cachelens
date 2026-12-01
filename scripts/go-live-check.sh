#!/usr/bin/env bash
# Pre/post Apple go-live readiness gate for CacheLens.
#
# Default (pre-Apple): fail hard on trust/package/site/releases-repo.
# Soft-wait when Developer ID Application is absent: exit 0 + READY_EXCEPT_APPLE=1.
#
# Exit codes:
#   0  — ready, or ready except Apple (soft-wait; see READY_EXCEPT_APPLE)
#   1  — trust / package / site / releases-repo / icon failure
#   2  — post-Apple mode and Developer ID still missing (hard block)
#
# Env / flags:
#   --post-apple           Require Developer ID; exit 2 if missing
#   GO_LIVE_SKIP_TRUST=1   Skip scripts/verify-trust.sh (CI already ran it)
#   GO_LIVE_SKIP_PACKAGE=1 Skip scripts/package-app.sh (CI already packaged)
#   GO_LIVE_SKIP_SITE=1    Skip website verify (CI website job covers it)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

POST_APPLE=0
for arg in "$@"; do
  case "$arg" in
    --post-apple) POST_APPLE=1 ;;
    -h|--help)
      sed -n '2,20p' "$0"
      exit 0
      ;;
    *)
      echo "unknown arg: $arg" >&2
      exit 1
      ;;
  esac
done

REQUIRED_SECRETS=(
  DEVELOPER_ID_CERTIFICATE_P12_BASE64
  DEVELOPER_ID_CERTIFICATE_PASSWORD
  APPLE_ID
  APPLE_TEAM_ID
  APPLE_APP_SPECIFIC_PASSWORD
  RELEASES_REPO_TOKEN
)

PUBLIC_SITE_URL="${PUBLIC_SITE_URL:-https://getcachelens.pages.dev}"
APP="${APP:-dist/CacheLens.app}"
READY_EXCEPT_APPLE=0

echo "== go-live-check (post_apple=$POST_APPLE) =="

if [[ "${GO_LIVE_SKIP_TRUST:-0}" != "1" ]]; then
  echo "-- trust --"
  bash scripts/verify-trust.sh
else
  echo "-- trust skipped (GO_LIVE_SKIP_TRUST=1) --"
fi

if [[ "${GO_LIVE_SKIP_PACKAGE:-0}" != "1" ]]; then
  echo "-- package --"
  scripts/package-app.sh
else
  echo "-- package skipped (GO_LIVE_SKIP_PACKAGE=1) --"
  [[ -d "$APP" ]] || { echo "FAIL: $APP missing after skip" >&2; exit 1; }
fi

echo "-- AppIcon.icns in bundle --"
ICON="$APP/Contents/Resources/AppIcon.icns"
if [[ ! -f "$ICON" ]]; then
  echo "FAIL: missing $ICON" >&2
  exit 1
fi
echo "PASS $ICON"

echo "-- AppIcon.icns built from the committed SVG sources --"
# Without this, editing the mark would leave the app shipping the previous icon.
if command -v shasum >/dev/null 2>&1; then
  ICON_SUM=(shasum -a 256 -c)
else
  ICON_SUM=(sha256sum -c)
fi
if ! (cd packaging/icon && "${ICON_SUM[@]}" AppIcon.icns.sources.sha256 >/dev/null 2>&1); then
  echo "FAIL: packaging/icon SVG sources changed since AppIcon.icns was built" >&2
  echo "      run packaging/icon/build-icns.sh and commit the result" >&2
  exit 1
fi
echo "PASS AppIcon.icns matches AppIcon.svg + AppIcon-small.svg"

echo "-- nested codesign dry-run (ad-hoc inside-out) --"
# Catches the notarization-day failure mode where Contents/MacOS/*.bundle is left
# unsigned. Uses ad-hoc identity so this works before Apple Welcome.
shopt -s nullglob
NESTED_BUNDLES=("$APP"/Contents/MacOS/*.bundle)
shopt -u nullglob
if [[ ${#NESTED_BUNDLES[@]} -eq 0 ]]; then
  echo "FAIL: expected at least one Contents/MacOS/*.bundle (SwiftPM resources)" >&2
  exit 1
fi
for nested in "${NESTED_BUNDLES[@]}"; do
  codesign --force --options runtime --sign - "$nested" >/dev/null
done
if [[ -f "$APP/Contents/MacOS/cachelens-cli" ]]; then
  codesign --force --options runtime --sign - "$APP/Contents/MacOS/cachelens-cli" >/dev/null
fi
codesign --force --options runtime --sign - "$APP" >/dev/null
if ! codesign --verify --deep --strict "$APP" >/dev/null; then
  echo "FAIL: codesign --verify --deep --strict after inside-out ad-hoc sign" >&2
  exit 1
fi
echo "PASS nested bundles signed + deep verify (${#NESTED_BUNDLES[@]} bundle(s))"

if [[ "${GO_LIVE_SKIP_SITE:-0}" != "1" ]]; then
  echo "-- website verify (PUBLIC_SITE_URL=$PUBLIC_SITE_URL) --"
  # Do not set PUBLIC_DOWNLOAD_URL here — download CTA must stay disabled until notarized DMG.
  (
    cd website
    if [[ ! -d node_modules ]]; then
      npm ci
    fi
    PUBLIC_SITE_URL="$PUBLIC_SITE_URL" npm run verify
  )
else
  echo "-- website skipped (GO_LIVE_SKIP_SITE=1) --"
fi

echo "-- releases repo --"
RELEASES_NAME=""
if command -v gh >/dev/null 2>&1; then
  RELEASES_NAME="$(gh api repos/ggxx39/cachelens-releases --jq .full_name 2>/dev/null || true)"
fi
if [[ -z "$RELEASES_NAME" ]]; then
  # Public repo fallback when gh lacks a token (e.g. misconfigured CI).
  RELEASES_NAME="$(curl -fsSL https://api.github.com/repos/ggxx39/cachelens-releases \
    | python3 -c 'import json,sys; print(json.load(sys.stdin).get("full_name",""))' 2>/dev/null || true)"
fi
if [[ "$RELEASES_NAME" != "ggxx39/cachelens-releases" ]]; then
  echo "FAIL: unexpected releases repo: ${RELEASES_NAME:-<empty>}" >&2
  exit 1
fi
echo "PASS $RELEASES_NAME"

echo "-- GitHub secret names (values never printed) --"
SECRET_LIST=""
if command -v gh >/dev/null 2>&1; then
  SECRET_LIST="$(gh secret list -R ggxx39/cachelens 2>/dev/null || true)"
fi
MISSING=0
if [[ -z "$SECRET_LIST" ]]; then
  echo "  skip: cannot list secrets (no gh auth / insufficient token scope)"
  MISSING=${#REQUIRED_SECRETS[@]}
else
  for name in "${REQUIRED_SECRETS[@]}"; do
    if printf '%s\n' "$SECRET_LIST" | awk '{print $1}' | grep -qx "$name"; then
      echo "  present: $name"
    else
      echo "  missing: $name"
      MISSING=$((MISSING + 1))
    fi
  done
fi
echo "secret_names_missing=$MISSING"

echo "-- codesigning identities --"
IDENTITY_LINES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
DEV_ID_COUNT="$(printf '%s\n' "$IDENTITY_LINES" | grep -c 'Developer ID Application' || true)"
echo "developer_id_application_count=$DEV_ID_COUNT"

if [[ "$DEV_ID_COUNT" -lt 1 ]]; then
  READY_EXCEPT_APPLE=1
  echo ""
  echo "BLOCKED ON APPLE WELCOME"
  echo "  Apple Developer Program enrollment is still pending (or cert not installed)."
  echo "  Create Developer ID Application cert after the Welcome email, then set secrets."
  echo "  See docs/release/go-live-runbook.md"
  echo "READY_EXCEPT_APPLE=1"
  if [[ "$POST_APPLE" -eq 1 ]]; then
    echo "FAIL: --post-apple requires a Developer ID Application identity" >&2
    exit 2
  fi
  echo "soft-wait: exit 0 (CI may treat READY_EXCEPT_APPLE=1 as non-blocking)"
  exit 0
fi

echo ""
echo "READY_EXCEPT_APPLE=0"
if [[ "$MISSING" -gt 0 ]]; then
  echo "NOTE: Developer ID present but $MISSING GitHub secret name(s) still missing."
  echo "      Set them before Actions → release (see release-day-checklist.md §B)."
fi
echo "go-live-check passed."
exit 0
