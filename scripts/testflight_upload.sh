#!/usr/bin/env bash
#
# AirPad → TestFlight, headless.
#   1. archive (Release)  2. export (App Store)  3. upload via altool
#
# Credentials are NEVER hardcoded — read from env vars or a gitignored config
# file (default ~/.config/airpad/testflight.env). See scripts/testflight.env.example.
#
# Usage:  ~/Developer/AirPad/scripts/testflight_upload.sh
#
#   AIRPAD_MARKETING_VERSION=1.2 — TestFlight-only marketing version (MARKETING_VERSION on the command line)
#   AIRPAD_TF_DEV_TUNERS=1  — compile the `#if DEBUG` dev tuners INTO the Release archive
#   (SWIFT_ACTIVE_COMPILATION_CONDITIONS gains DEBUG, still -O). This is how T dials a spike
#   on TestFlight, where neither print() nor os_log reaches him. It is deliberately a FLAG and
#   never project.yml, so an App Store build can't pick it up by accident — and it verifies a
#   known tuner symbol is actually in the binary afterwards rather than trusting the flag.
#
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

# Stable Xcode 26.6 — never the broken 26.5 beta; no sudo needed.
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

SCHEME="AirPad"
CONFIG="Release"
TEAM_ID="8XM4B5F42Y"
ARCHIVE_PATH="/tmp/AirPad.xcarchive"
EXPORT_DIR="/tmp/AirPad_export"
EXPORT_PLIST="$REPO_ROOT/scripts/ExportOptions.plist"

die() { printf '\033[31m✗ %s\033[0m\n' "$*" >&2; exit 1; }
say() { printf '\033[36m→ %s\033[0m\n' "$*"; }

# 2d stage 8 · 8.7 (review L2) — structural: the two flags together would archive an App Store build with DEBUG in
# SWIFT_ACTIVE_COMPILATION_CONDITIONS (the testing panels, the Map renderer switch, every self-test and DEBUG hook back
# in). Refused before anything else runs (no config read, no xcodebuild).
if [[ "${AIRPAD_APP_STORE_BUILD:-0}" == "1" && "${AIRPAD_TF_DEV_TUNERS:-0}" == "1" ]]; then
  die "dev tuners never go into an App Store build: AIRPAD_APP_STORE_BUILD=1 with AIRPAD_TF_DEV_TUNERS=1 is refused"
fi

# ---- Credentials: real env vars win; otherwise a gitignored config file ----
for c in "${AIRPAD_TF_CONFIG:-}" "$HOME/.config/airpad/testflight.env" "$REPO_ROOT/.testflight.env"; do
  if [[ -n "$c" && -f "$c" ]]; then
    say "config: $c"
    while IFS='=' read -r k v; do
      [[ "$k" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
      [[ -n "${!k:-}" ]] || export "$k=${v//\"/}"
    done < <(grep -vE '^\s*#|^\s*$' "$c")
    break
  fi
done

missing=()
[[ -n "${ASC_KEY_ID:-}"    ]] || missing+=(ASC_KEY_ID)
[[ -n "${ASC_ISSUER_ID:-}" ]] || missing+=(ASC_ISSUER_ID)
[[ -n "${ASC_KEY_PATH:-}"  ]] || missing+=(ASC_KEY_PATH)
(( ${#missing[@]} == 0 )) || die "Missing credentials: ${missing[*]}
  Set them via env vars, or in ~/.config/airpad/testflight.env
  (copy scripts/testflight.env.example)."

ASC_KEY_PATH="${ASC_KEY_PATH/#\~/$HOME}"          # expand a leading ~
[[ -r "$ASC_KEY_PATH" ]] || die "Key not readable: $ASC_KEY_PATH"

# App Store rejects duplicate build numbers, so each run gets a unique one.
BUILD_NUMBER="${AIRPAD_BUILD_NUMBER:-$(date +%Y%m%d%H%M)}"

say "Xcode: $(xcodebuild -version | head -1)  |  Key $ASC_KEY_ID  Team $TEAM_ID  Build $BUILD_NUMBER"

# ---- 1. Archive (Release). API key lets xcodebuild provision the ----
#         distribution cert + App Store profile headlessly on first run.
# Vision amend (b), 2026-12-18 — a testing build must never go up under a LOWER version than the last one this branch
# uploaded: TestFlight files it under that older version and never offers it as the update (the first cut's
# 202612181246 went up as 1.0.7 beside 1.2 builds, and T couldn't find it). The last version per branch is kept in
# scripts/testflight_versions.tsv (tracked; written after each successful upload — commit it with the work).
VERSIONS_FILE="$REPO_ROOT/scripts/testflight_versions.tsv"
BRANCH="$(git -C "$REPO_ROOT" branch --show-current 2>/dev/null || true)"; BRANCH="${BRANCH:-detached}"
EFFECTIVE_VERSION="${AIRPAD_MARKETING_VERSION:-$(sed -n 's/^ *MARKETING_VERSION: *"\{0,1\}\([0-9.]*\)"\{0,1\}.*/\1/p' "$REPO_ROOT/project.yml" | head -1)}"
version_lt() { [[ "$1" != "$2" && "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -1)" == "$1" ]]; }
if [[ "${AIRPAD_APP_STORE_BUILD:-0}" != "1" && -r "$VERSIONS_FILE" ]]; then
  LAST_VERSION="$(awk -F'\t' -v b="$BRANCH" '$1==b {print $2}' "$VERSIONS_FILE" | sort -V | tail -1)"   # the highest on file
  if [[ -n "$LAST_VERSION" ]] && version_lt "$EFFECTIVE_VERSION" "$LAST_VERSION"; then
    die "This testing build would go up as $EFFECTIVE_VERSION, lower than $LAST_VERSION (already uploaded from '$BRANCH').
  TestFlight would file it under $EFFECTIVE_VERSION and never offer it as the update.
  Set AIRPAD_MARKETING_VERSION=$LAST_VERSION (or higher) and run again."
  fi
fi
say "Version check: $EFFECTIVE_VERSION on '$BRANCH' (highest uploaded from this branch: ${LAST_VERSION:-none on file})"
rm -rf "$ARCHIVE_PATH" "$EXPORT_DIR"
DEV_TUNER_ARGS=()
# live-19 (4) — TestFlight-only code (the speech-engine switch) compiles in via the TESTFLIGHT condition. The LAUNCH
# submission must be archived with AIRPAD_APP_STORE_BUILD=1 so it is compiled out (App Review never sees it).
if [[ "${AIRPAD_APP_STORE_BUILD:-0}" == "1" ]]; then
  say "App Store build: TestFlight-only code and the Mac feel switches compiled OUT"
  DEV_TUNER_ARGS+=("AIRPAD_DEVSWITCH_FLAG=")
else
  say "TestFlight build: TESTFLIGHT condition on (the speech-engine switch is compiled in)"
  DEV_TUNER_ARGS+=("AIRPAD_TF_FLAG=TESTFLIGHT")
fi
if [[ "${AIRPAD_TF_DEV_TUNERS:-0}" == "1" ]]; then
  say "dev tuners: ON — DEBUG code compiled into the Release archive"
  DEV_TUNER_ARGS+=("SWIFT_ACTIVE_COMPILATION_CONDITIONS=\$(inherited) DEBUG")
fi
# A TestFlight-only marketing version (project.yml's note: pass MARKETING_VERSION on the command line, never edit
# plists). Needed when App Store Connect has approved a higher version than project.yml's (2d stage 8: 1.1 approved).
if [[ -n "${AIRPAD_MARKETING_VERSION:-}" ]]; then
  [[ "$AIRPAD_MARKETING_VERSION" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || die "AIRPAD_MARKETING_VERSION must look like 1.2 or 1.2.3"
  say "Marketing version: $AIRPAD_MARKETING_VERSION (overrides project.yml for this archive only)"
  DEV_TUNER_ARGS+=("MARKETING_VERSION=$AIRPAD_MARKETING_VERSION")
fi
say "Archiving…"
xcodebuild \
  -project AirPad.xcodeproj \
  -scheme "$SCHEME" \
  -configuration "$CONFIG" \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE_PATH" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  "${DEV_TUNER_ARGS[@]+"${DEV_TUNER_ARGS[@]}"}" \
  -allowProvisioningUpdates \
  -authenticationKeyPath "$ASC_KEY_PATH" \
  -authenticationKeyID "$ASC_KEY_ID" \
  -authenticationKeyIssuerID "$ASC_ISSUER_ID" \
  archive || die "Archive failed — see xcodebuild output above."

# ── DEV-TUNER VERIFICATION PROBE — REMOVED 2026-09-15 ────────────────────────────────────────────
# The probe confirmed a known DEBUG-only tuner string was really in the archived Mach-O before
# uploading (with a positive control, because "0 hits" proves nothing on its own). The tuners were
# DELETED at the palette bake, so its target no longer exists and the check could only ever fail.
# AIRPAD_TF_DEV_TUNERS still compiles DEBUG code into a Release archive if you ever need it again —
# it is just no longer self-verifying. If you add a new DEBUG-only surface worth shipping to TF,
# restore this block with a LONG probe string (>15 UTF-8 bytes — short literals are stored inline in
# the String struct and never reach the binary) plus a control, and use `strings`, not `grep -r`.

# ---- 2. Export for the App Store (produces the .ipa) ----
say "Exporting (App Store)…"
xcodebuild \
  -exportArchive \
  -archivePath "$ARCHIVE_PATH" \
  -exportPath "$EXPORT_DIR" \
  -exportOptionsPlist "$EXPORT_PLIST" \
  -allowProvisioningUpdates \
  -authenticationKeyPath "$ASC_KEY_PATH" \
  -authenticationKeyID "$ASC_KEY_ID" \
  -authenticationKeyIssuerID "$ASC_ISSUER_ID" || die "Export failed — see xcodebuild output above."

IPA="$(/usr/bin/find "$EXPORT_DIR" -maxdepth 1 -name '*.ipa' | head -1)"
[[ -f "$IPA" ]] || die "No .ipa produced in $EXPORT_DIR"
say "IPA: $IPA"

# ---- 3. Upload via altool ----
# NOTE: altool has no --private-key-path. It finds AuthKey_<KeyID>.p8 inside
# API_PRIVATE_KEYS_DIR. The key is already named that in ~/.appstore, so point
# the dir there; if a non-standard filename is ever used, stage a temp copy.
if [[ "$(basename "$ASC_KEY_PATH")" == "AuthKey_${ASC_KEY_ID}.p8" ]]; then
  export API_PRIVATE_KEYS_DIR="$(dirname "$ASC_KEY_PATH")"
else
  KEYDIR="$(mktemp -d)"; trap 'rm -rf "$KEYDIR"' EXIT
  cp "$ASC_KEY_PATH" "$KEYDIR/AuthKey_${ASC_KEY_ID}.p8"
  chmod 600 "$KEYDIR/AuthKey_${ASC_KEY_ID}.p8"
  export API_PRIVATE_KEYS_DIR="$KEYDIR"
fi

say "Uploading to App Store Connect…"
xcrun altool --upload-app \
  -f "$IPA" \
  --type ios \
  --apiKey "$ASC_KEY_ID" \
  --apiIssuer "$ASC_ISSUER_ID" || die "Upload failed — see altool output above."

printf '\n\033[32m✅ Uploaded — check TestFlight in ~2-3 min\033[0m\n'
if [[ "${AIRPAD_APP_STORE_BUILD:-0}" != "1" ]]; then
  printf '%s\t%s\t%s\t%s\n' "$BRANCH" "$EFFECTIVE_VERSION" "$BUILD_NUMBER" "$(git -C "$REPO_ROOT" rev-parse --short HEAD)" >> "$VERSIONS_FILE"
  say "Recorded $EFFECTIVE_VERSION ($BUILD_NUMBER) for '$BRANCH' in scripts/testflight_versions.tsv — commit it with the work."
fi
