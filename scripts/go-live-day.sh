#!/usr/bin/env bash
# Day-of / night-before operator helper for CacheLens go-live.
# Never prints secret values. Secrets stay out of git.
#
# Usage:
#   bash scripts/go-live-day.sh tonight          # do-now prep (token + dry-runs)
#   bash scripts/go-live-day.sh set-secrets      # interactive gh secret set (6 names)
#   bash scripts/go-live-day.sh check            # go-live-check [--post-apple if cert present]
#   bash scripts/go-live-day.sh release [VER]    # dispatch + watch Actions release (default 0.1.1)
#   bash scripts/go-live-day.sh confirm-assets [VER]
#   bash scripts/go-live-day.sh enable-download  # exact Pages env + smoke curls
#   bash scripts/go-live-day.sh all-after-cert   # set-secrets → check → release → confirm → enable hints
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

REPO="${REPO:-ggxx39/cachelens}"
RELEASES_REPO="${RELEASES_REPO:-ggxx39/cachelens-releases}"
PUBLIC_SITE_URL="${PUBLIC_SITE_URL:-https://getcachelens.pages.dev}"
PUBLIC_DOWNLOAD_URL="${PUBLIC_DOWNLOAD_URL:-https://github.com/ggxx39/cachelens-releases/releases/latest/download/CacheLens.dmg}"
VERSION_DEFAULT="0.1.1"

REQUIRED_SECRETS=(
  DEVELOPER_ID_CERTIFICATE_P12_BASE64
  DEVELOPER_ID_CERTIFICATE_PASSWORD
  APPLE_ID
  APPLE_TEAM_ID
  APPLE_APP_SPECIFIC_PASSWORD
  RELEASES_REPO_TOKEN
)

usage() {
  sed -n '2,14p' "$0"
}

have_dev_id() {
  security find-identity -v -p codesigning 2>/dev/null | grep -q 'Developer ID Application'
}

cmd_tonight() {
  cat <<EOF
== Tonight / before Welcome (do now) ==

1) Create RELEASES_REPO_TOKEN (Apple not required)
   GitHub → Settings → Developer settings → Personal access tokens → Fine-grained
   - Resource owner: ggxx39
   - Repository access: Only select repositories → cachelens-releases
   - Permissions: Contents = Read and write
   - Expiration: 90 days (or custom)
   Then set it (value never echoed by gh):

     gh secret set RELEASES_REPO_TOKEN -R $REPO

2) Confirm public releases repo is empty of secrets and reachable:

     gh api repos/$RELEASES_REPO --jq .full_name

3) Dry-run the packaging + nested-sign path (ad-hoc; no Apple cert needed):

     bash scripts/go-live-check.sh
     # expect READY_EXCEPT_APPLE=1 and exit 0

4) Keep these tabs ready for Welcome day:
   - https://developer.apple.com/account/resources/certificates/list
   - https://appleid.apple.com/account/manage  (app-specific password)
   - https://github.com/$REPO/settings/secrets/actions
   - https://github.com/$REPO/actions/workflows/release.yml
   - Cloudflare Pages → project getcachelens → Settings → Environment variables
   - https://github.com/$RELEASES_REPO/releases

Canonical timed checklist: docs/release/go-live-runbook.md
EOF
}

cmd_set_secrets() {
  command -v gh >/dev/null || { echo "gh required" >&2; exit 1; }
  echo "== Set GitHub Actions secrets on $REPO (values never printed) =="
  echo "Have ready: .p12 path, .p12 password, Apple ID, Team ID, app-specific password, RELEASES_REPO_TOKEN."
  echo ""

  read -r -p "Path to Developer ID .p12: " P12_PATH
  [[ -f "$P12_PATH" ]] || { echo "FAIL: file not found: $P12_PATH" >&2; exit 1; }
  base64 < "$P12_PATH" | gh secret set DEVELOPER_ID_CERTIFICATE_P12_BASE64 -R "$REPO"
  echo "  set DEVELOPER_ID_CERTIFICATE_P12_BASE64"

  read -r -s -p "P12 password: " P12_PASS
  echo
  printf '%s' "$P12_PASS" | gh secret set DEVELOPER_ID_CERTIFICATE_PASSWORD -R "$REPO"
  unset P12_PASS
  echo "  set DEVELOPER_ID_CERTIFICATE_PASSWORD"

  read -r -p "APPLE_ID email: " APPLE_ID_VAL
  printf '%s' "$APPLE_ID_VAL" | gh secret set APPLE_ID -R "$REPO"
  echo "  set APPLE_ID"

  read -r -p "APPLE_TEAM_ID: " TEAM_ID_VAL
  printf '%s' "$TEAM_ID_VAL" | gh secret set APPLE_TEAM_ID -R "$REPO"
  echo "  set APPLE_TEAM_ID"

  read -r -s -p "APPLE_APP_SPECIFIC_PASSWORD: " APP_PASS
  echo
  printf '%s' "$APP_PASS" | gh secret set APPLE_APP_SPECIFIC_PASSWORD -R "$REPO"
  unset APP_PASS
  echo "  set APPLE_APP_SPECIFIC_PASSWORD"

  if gh secret list -R "$REPO" 2>/dev/null | awk '{print $1}' | grep -qx RELEASES_REPO_TOKEN; then
    echo "  RELEASES_REPO_TOKEN already present (skip). Re-set with: gh secret set RELEASES_REPO_TOKEN -R $REPO"
  else
    echo "Paste RELEASES_REPO_TOKEN (input hidden), then Enter:"
    gh secret set RELEASES_REPO_TOKEN -R "$REPO"
    echo "  set RELEASES_REPO_TOKEN"
  fi

  echo ""
  echo "Secret names now on $REPO:"
  gh secret list -R "$REPO" | awk '{print "  " $1}'
}

cmd_check() {
  if have_dev_id; then
    bash scripts/go-live-check.sh --post-apple
  else
    bash scripts/go-live-check.sh
  fi
}

cmd_release() {
  local version="${1:-$VERSION_DEFAULT}"
  command -v gh >/dev/null || { echo "gh required" >&2; exit 1; }
  have_dev_id || echo "NOTE: local Keychain has no Developer ID yet; CI will use the imported .p12 secret."

  echo "== Dispatch release workflow version=$version on $REPO@main =="
  gh workflow run release.yml -R "$REPO" --ref main -f "version=$version"

  echo "Waiting for run to appear..."
  local run_id=""
  for _ in $(seq 1 30); do
    run_id="$(gh run list -R "$REPO" --workflow=release.yml --limit 1 --json databaseId,status,displayTitle \
      --jq ".[0] | select(.displayTitle|test(\"$version\")) | .databaseId" 2>/dev/null || true)"
    if [[ -z "$run_id" ]]; then
      run_id="$(gh run list -R "$REPO" --workflow=release.yml --limit 1 --json databaseId --jq '.[0].databaseId' 2>/dev/null || true)"
    fi
    [[ -n "$run_id" ]] && break
    sleep 2
  done
  [[ -n "$run_id" ]] || { echo "FAIL: could not find release run" >&2; exit 1; }
  echo "Watching run $run_id ..."
  gh run watch "$run_id" -R "$REPO" --exit-status
  echo "Release workflow succeeded. Next: bash scripts/go-live-day.sh confirm-assets $version"
}

cmd_confirm_assets() {
  local version="${1:-$VERSION_DEFAULT}"
  echo "== Confirm public assets for v$version on $RELEASES_REPO =="
  gh release view "v$version" -R "$RELEASES_REPO" --json tagName,assets,url \
    --jq '{tag:.tagName,url:.url,assets:[.assets[].name]}'
  local names
  names="$(gh release view "v$version" -R "$RELEASES_REPO" --json assets --jq '.assets[].name')"
  echo "$names" | grep -qx 'CacheLens.dmg' || { echo "FAIL: CacheLens.dmg missing" >&2; exit 1; }
  echo "$names" | grep -qx 'CacheLens.dmg.sha256' || { echo "FAIL: CacheLens.dmg.sha256 missing" >&2; exit 1; }
  echo "PASS assets present"
  echo "HEAD check:"
  curl -fsSIL "$PUBLIC_DOWNLOAD_URL" | head -n 8
}

cmd_enable_download() {
  cat <<EOF
== Enable download CTA (Cloudflare Pages project: getcachelens) ==

In Cloudflare Dashboard → Workers & Pages → getcachelens → Settings →
Environment variables (Production):

  PUBLIC_SITE_URL     = $PUBLIC_SITE_URL
  PUBLIC_DOWNLOAD_URL = $PUBLIC_DOWNLOAD_URL

Then Redeploy production (Deployments → … → Retry deployment, or push a no-op
website change only if you must).

Verify after deploy:

  curl -fsSL $PUBLIC_SITE_URL/ | grep -F 'href="$PUBLIC_DOWNLOAD_URL"'
  # must NOT contain aria-disabled="true" on the primary download CTA

Do NOT buy cachelens.app until the Pages download CTA works.
EOF
}

cmd_all_after_cert() {
  local version="${1:-$VERSION_DEFAULT}"
  have_dev_id || { echo "FAIL: install Developer ID Application cert first (T+0)" >&2; exit 2; }
  cmd_set_secrets
  bash scripts/go-live-check.sh --post-apple
  cmd_release "$version"
  cmd_confirm_assets "$version"
  cmd_enable_download
}

CMD="${1:-}"
shift || true
case "$CMD" in
  tonight) cmd_tonight ;;
  set-secrets) cmd_set_secrets ;;
  check) cmd_check ;;
  release) cmd_release "${1:-$VERSION_DEFAULT}" ;;
  confirm-assets) cmd_confirm_assets "${1:-$VERSION_DEFAULT}" ;;
  enable-download) cmd_enable_download ;;
  all-after-cert) cmd_all_after_cert "${1:-$VERSION_DEFAULT}" ;;
  -h|--help|"") usage; exit 0 ;;
  *) echo "unknown command: $CMD" >&2; usage; exit 1 ;;
esac
