#!/usr/bin/env bash
# Build, sign, notarize and staple the macOS Developer ID build (D1V.dmg), with the local
# daemon (d1vd) bundled, and optionally install it into /Applications.
#
# Usage:
#   apple/scripts/build_dmg.sh                 # build D1V.dmg
#   apple/scripts/build_dmg.sh --install       # build, then replace /Applications/D1V.app
#   apple/scripts/build_dmg.sh --install-only  # replace /Applications/D1V.app with the last build
#
# Options:
#   --env-file PATH  App Store Connect API key file defining ASC_KEY_PATH, ASC_KEY_ID and
#                    ASC_ISSUER_ID (default: $ASC_ENV_FILE, else ~/.appstoreconnect/admin.env).
#                    Variables already exported take precedence over the file.
#   --install        After building, quit D1V, move the installed copy to the Trash, copy the
#                    new app to /Applications and open it.
#   --install-only   Skip the build and install apple/build/release/dmg-work/D1V.app.
#   --no-daemon      Do not bundle d1vd (the app then looks for an installed d1v CLI).
#
# Optional environment:
#   DEVELOPER_ID_IDENTITY  signing identity (default: the team's Developer ID Application)
#   D1V_CLI_DIR            d1v-cli checkout that builds d1vd (default: ../../d1v-cli)
#
# Output: apple/build/release/D1V.dmg (git-ignored). Nothing is uploaded anywhere except
# to Apple's notary service.
set -euo pipefail

TEAM_ID="UYKKNPYQCG"
SCHEME="D1V"
CONFIGURATION="ReleaseDirect"
APP_NAME="D1V"
IDENTITY="${DEVELOPER_ID_IDENTITY:-Developer ID Application: HASH CLOUD LIMITED (${TEAM_ID})}"

APPLE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${APPLE_DIR}/build/release"
WORK_DIR="${OUT_DIR}/dmg-work"
ARCHIVE_PATH="${WORK_DIR}/${APP_NAME}-direct.xcarchive"
DERIVED_DATA="${APPLE_DIR}/build/DerivedData-direct"
APP_PATH="${WORK_DIR}/${APP_NAME}.app"
DMG_PATH="${OUT_DIR}/${APP_NAME}.dmg"

log() { printf '\n==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

INSTALL=0
BUILD=1
BUNDLE_DAEMON=1
ENV_FILE="${ASC_ENV_FILE:-${HOME}/.appstoreconnect/admin.env}"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --install) INSTALL=1 ;;
    --install-only) INSTALL=1; BUILD=0 ;;
    --no-daemon) BUNDLE_DAEMON=0 ;;
    --env-file) [[ $# -ge 2 ]] || die "--env-file needs a path."; ENV_FILE="$2"; shift ;;
    -h|--help) sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed -e '$d' -e 's/^# \{0,1\}//'; exit 0 ;;
    *) die "Unknown option: $1 (see --help)" ;;
  esac
  shift
done

CLI_DIR="${D1V_CLI_DIR:-${APPLE_DIR}/../../d1v-cli}"
BUNDLE_ID="ai.d1v.d1vaiapp"
INSTALL_PATH="/Applications/${APP_NAME}.app"

# Quit the running app, move the installed copy to the Trash (recoverable), copy the new
# build in and open it.
install_app() {
  [[ -d "${APP_PATH}" ]] || die "No build at ${APP_PATH}; run without --install-only first."
  log "Installing ${APP_NAME}.app into /Applications"
  if pgrep -xq "${APP_NAME}"; then
    osascript -e "tell application id \"${BUNDLE_ID}\" to quit" >/dev/null 2>&1 || true
    for _ in $(seq 1 50); do pgrep -xq "${APP_NAME}" || break; sleep 0.2; done
    pgrep -xq "${APP_NAME}" && die "${APP_NAME} is still running (it may be asking to save); quit it and run with --install-only."
  fi
  # A daemon started from the old bundle would keep its files open; stop only that one.
  pkill -f "^${INSTALL_PATH}/Contents/Helpers/d1vd" 2>/dev/null || true
  if [[ -e "${INSTALL_PATH}" ]]; then
    local trashed
    trashed="${HOME}/.Trash/${APP_NAME} $(date +%Y-%m-%d-%H%M%S).app"
    mv "${INSTALL_PATH}" "${trashed}"
    echo "old copy moved to ${trashed}"
  fi
  ditto "${APP_PATH}" "${INSTALL_PATH}"
  codesign --verify --deep --strict "${INSTALL_PATH}"
  spctl -a -vv "${INSTALL_PATH}"
  open "${INSTALL_PATH}"
  echo "installed $(defaults read "${INSTALL_PATH}/Contents/Info" CFBundleShortVersionString) ($(defaults read "${INSTALL_PATH}/Contents/Info" CFBundleVersion))"
}

if [[ ${BUILD} -eq 0 ]]; then
  install_app
  exit 0
fi

# The key file fills in what is not already exported.
if [[ -z "${ASC_KEY_PATH:-}" || -z "${ASC_KEY_ID:-}" || -z "${ASC_ISSUER_ID:-}" ]]; then
  [[ -f "${ENV_FILE}" ]] || die "No App Store Connect key file at ${ENV_FILE} (use --env-file)."
  saved_path="${ASC_KEY_PATH:-}" saved_id="${ASC_KEY_ID:-}" saved_issuer="${ASC_ISSUER_ID:-}"
  # shellcheck disable=SC1090
  source "${ENV_FILE}"
  ASC_KEY_PATH="${saved_path:-${ASC_KEY_PATH:-}}"
  ASC_KEY_ID="${saved_id:-${ASC_KEY_ID:-}}"
  ASC_ISSUER_ID="${saved_issuer:-${ASC_ISSUER_ID:-}}"
  ASC_KEY_PATH="${ASC_KEY_PATH/#\~/${HOME}}"
fi

for var in ASC_KEY_PATH ASC_KEY_ID ASC_ISSUER_ID; do
  [[ -n "${!var:-}" ]] || die "${var} is not set (not exported and not in ${ENV_FILE})."
done
[[ -f "${ASC_KEY_PATH}" ]] || die "ASC_KEY_PATH does not point to a file."
command -v xcodegen >/dev/null || die "xcodegen is not installed (brew install xcodegen)."
security find-identity -v -p codesigning | grep -qF "\"${IDENTITY}\"" \
  || die "Signing identity not found in the keychain: ${IDENTITY}"

# Never let the key id or issuer id reach the terminal or a kept log.
redact() { sed -e "s/${ASC_KEY_ID}/<key-id>/g" -e "s/${ASC_ISSUER_ID}/<issuer-id>/g"; }

# Submit a file to the notary service and wait. Fails (and prints the notary log) unless
# the submission is accepted: `notarytool submit --wait` can exit 0 for an Invalid result.
notarize() {
  local file="$1" result="${WORK_DIR}/notary-$(basename "$1").json" id status
  log "Notarizing $(basename "${file}")"
  xcrun notarytool submit "${file}" \
    --key "${ASC_KEY_PATH}" --key-id "${ASC_KEY_ID}" --issuer "${ASC_ISSUER_ID}" \
    --wait --output-format json >"${result}" 2> >(redact >&2) || true
  id="$(plutil -extract id raw -o - "${result}" 2>/dev/null || true)"
  status="$(plutil -extract status raw -o - "${result}" 2>/dev/null || true)"
  echo "submission ${id:-<none>}: ${status:-<no status>}"
  if [[ "${status}" != "Accepted" ]]; then
    if [[ -n "${id}" ]]; then
      xcrun notarytool log "${id}" \
        --key "${ASC_KEY_PATH}" --key-id "${ASC_KEY_ID}" --issuer "${ASC_ISSUER_ID}" 2>&1 | redact >&2 || true
    else
      redact <"${result}" >&2 || true
    fi
    die "Notarization of $(basename "${file}") was not accepted."
  fi
}

# Every Mach-O file in the bundle must carry a valid Developer ID signature of this team
# with a secure timestamp; nested code bundles must verify on their own.
verify_nested_code() {
  local app="$1" count=0 info f
  while IFS= read -r -d '' f; do
    file -b "${f}" | grep -q 'Mach-O' || continue
    count=$((count + 1))
    codesign --verify --strict "${f}" || die "Invalid signature: ${f}"
    info="$(codesign -dvv "${f}" 2>&1)"
    grep -q "^TeamIdentifier=${TEAM_ID}$" <<<"${info}" || die "Not signed by team ${TEAM_ID}: ${f}"
    grep -q '^Authority=Developer ID Application' <<<"${info}" || die "Not signed with Developer ID: ${f}"
    grep -q '^Timestamp=' <<<"${info}" || die "No secure timestamp: ${f}"
  done < <(find "${app}" -type f -print0)
  [[ ${count} -gt 0 ]] || die "No Mach-O files found in ${app}"
  while IFS= read -r -d '' f; do
    codesign --verify --strict "${f}" || die "Invalid nested code signature: ${f}"
  done < <(find "${app}/Contents" \( -name '*.framework' -o -name '*.dylib' -o -name '*.appex' -o -name '*.xpc' -o -name '*.app' \) -print0)
  # Resource-only bundles (e.g. SwiftTerm_SwiftTerm.bundle) have no signature of their own;
  # they are sealed by the app's resource envelope, which --deep --strict checks above.
  echo "checked ${count} Mach-O file(s)"
}

log "Generating the Xcode project"
cd "${APPLE_DIR}"
xcodegen generate --quiet

rm -rf "${WORK_DIR}" "${DMG_PATH}"
mkdir -p "${WORK_DIR}"

log "Archiving ${SCHEME} (${CONFIGURATION}, macOS, Developer ID)"
xcodebuild archive \
  -project "${APP_NAME}.xcodeproj" \
  -scheme "${SCHEME}" \
  -configuration "${CONFIGURATION}" \
  -destination 'generic/platform=macOS' \
  -archivePath "${ARCHIVE_PATH}" \
  -derivedDataPath "${DERIVED_DATA}" \
  -quiet \
  DEVELOPMENT_TEAM="${TEAM_ID}" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="${IDENTITY}" \
  PROVISIONING_PROFILE_SPECIFIER="" \
  ENABLE_HARDENED_RUNTIME=YES \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  OTHER_CODE_SIGN_FLAGS="--timestamp"

ditto "${ARCHIVE_PATH}/Products/Applications/${APP_NAME}.app" "${APP_PATH}"

# The local daemon and its launch agent: Contents/Helpers/d1vd and
# Contents/Library/LaunchAgents/ai.d1v.d1vd.plist (see D1V/Resources/ai.d1v.d1vd.plist).
# Adding files breaks the archive's signature, so the helper is signed and the app re-signed
# with the entitlements it was archived with.
if [[ ${BUNDLE_DAEMON} -eq 1 ]]; then
  [[ -f "${CLI_DIR}/Cargo.toml" ]] || die "d1v-cli not found at ${CLI_DIR} (set D1V_CLI_DIR, or pass --no-daemon)."
  command -v cargo >/dev/null || die "cargo is not installed."
  log "Building d1vd (release) from ${CLI_DIR}"
  DAEMON_BINS=()
  for target in aarch64-apple-darwin x86_64-apple-darwin; do
    if rustup target list --installed 2>/dev/null | grep -qx "${target}"; then
      (cd "${CLI_DIR}" && cargo build --release --locked -q -p d1v-daemon --bin d1vd --target "${target}")
      DAEMON_BINS+=("${CLI_DIR}/target/${target}/release/d1vd")
    else
      echo "note: Rust target ${target} is not installed; d1vd will not run natively on those Macs (rustup target add ${target})."
    fi
  done
  [[ ${#DAEMON_BINS[@]} -gt 0 ]] || die "No Rust target to build d1vd for."
  mkdir -p "${APP_PATH}/Contents/Helpers" "${APP_PATH}/Contents/Library/LaunchAgents"
  lipo -create "${DAEMON_BINS[@]}" -output "${APP_PATH}/Contents/Helpers/d1vd"
  cp "${APPLE_DIR}/D1V/Resources/ai.d1v.d1vd.plist" "${APP_PATH}/Contents/Library/LaunchAgents/"
  codesign --force --sign "${IDENTITY}" --timestamp --options runtime --identifier ai.d1v.d1vd \
    "${APP_PATH}/Contents/Helpers/d1vd"
  codesign -d --entitlements - --xml "${APP_PATH}" >"${WORK_DIR}/app.entitlements" 2>/dev/null
  codesign --force --sign "${IDENTITY}" --timestamp --options runtime \
    --entitlements "${WORK_DIR}/app.entitlements" "${APP_PATH}"
  lipo -archs "${APP_PATH}/Contents/Helpers/d1vd" | sed 's/^/d1vd architectures: /'
fi

log "Verifying the app signature"
codesign --verify --deep --strict --verbose=2 "${APP_PATH}"
verify_nested_code "${APP_PATH}"
APP_INFO="$(codesign -dvv "${APP_PATH}" 2>&1)"
grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\(([a-z-]+,)*runtime(,[a-z-]+)*\)' <<<"${APP_INFO}" \
  || die "Hardened runtime is not enabled on the app."
ENTITLEMENTS="$(codesign -d --entitlements - --xml "${APP_PATH}" 2>/dev/null || true)"
if grep -q 'com.apple.security.get-task-allow' <<<"${ENTITLEMENTS}"; then
  die "The app is signed with get-task-allow; the notary service rejects it."
fi
if grep -q 'com.apple.security.app-sandbox' <<<"${ENTITLEMENTS}"; then
  die "The direct build must not be sandboxed (wrong entitlements file?)."
fi

# Notarize and staple the app first, so the copy users drag out of the dmg carries its
# own ticket and passes Gatekeeper offline.
APP_ZIP="${WORK_DIR}/${APP_NAME}.zip"
ditto -c -k --keepParent "${APP_PATH}" "${APP_ZIP}"
notarize "${APP_ZIP}"
xcrun stapler staple "${APP_PATH}"
xcrun stapler validate "${APP_PATH}"
spctl -a -vv "${APP_PATH}"

log "Building ${APP_NAME}.dmg"
STAGING="${WORK_DIR}/staging"
mkdir -p "${STAGING}"
ditto "${APP_PATH}" "${STAGING}/${APP_NAME}.app"
ln -s /Applications "${STAGING}/Applications"
hdiutil create -volname "${APP_NAME}" -srcfolder "${STAGING}" -fs HFS+ -format UDZO -ov "${DMG_PATH}"

codesign --force --sign "${IDENTITY}" --timestamp "${DMG_PATH}"
codesign --verify --strict --verbose=2 "${DMG_PATH}"

notarize "${DMG_PATH}"
xcrun stapler staple "${DMG_PATH}"

log "Validating the result"
xcrun stapler validate "${DMG_PATH}"
spctl -a -t open --context context:primary-signature -v "${DMG_PATH}"

log "Done"
ls -lh "${DMG_PATH}"
shasum -a 256 "${DMG_PATH}"

if [[ ${INSTALL} -eq 1 ]]; then
  install_app
fi
