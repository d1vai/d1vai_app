#!/usr/bin/env bash
# Build, sign, notarize and staple the macOS Developer ID build for one kind of Mac, with the
# local daemon (d1vd) bundled, and optionally install it into /Applications.
#
# Usually run through the two wrappers:
#   apple/scripts/build_dmg_apple_silicon.sh   # D1V-AppleSilicon.dmg (arm64)
#   apple/scripts/build_dmg_intel.sh           # D1V-Intel.dmg (x86_64)
#
# Usage:
#   apple/scripts/build_dmg.sh --arch arm64|x86_64 [--install | --install-only] [options]
#
# Options:
#   --arch ARCH      arm64 (Apple silicon) or x86_64 (Intel). Required.
#   --env-file PATH  App Store Connect API key file defining ASC_KEY_PATH, ASC_KEY_ID and
#                    ASC_ISSUER_ID (default: $ASC_ENV_FILE, else ~/.appstoreconnect/admin.env).
#                    Variables already exported take precedence over the file.
#   --install        After building, quit D1V, move the installed copy to the Trash, copy the
#                    new app to /Applications and open it.
#                    Only on a Mac of that kind.
#   --install-only   Skip the build and install the last build of that kind.
#   --app-only       Notarize and staple the app but make no dmg: one wait for Apple instead
#                    of two. For installing work in progress on this Mac (with --install);
#                    a build that is handed to anyone else needs the dmg.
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

# Each stage says how long the one before it took; the totals are listed at the end.
STAGE=""
STAGE_START=${SECONDS}
TIMINGS=()
log() {
  if [[ -n "${STAGE}" ]]; then
    TIMINGS+=("$(printf '%4d s  %s' $((SECONDS - STAGE_START)) "${STAGE}")")
    printf '    (%d s)\n' $((SECONDS - STAGE_START))
  fi
  STAGE="$*"
  STAGE_START=${SECONDS}
  printf '\n==> %s\n' "$*"
}
timings() {
  log "Timings"
  printf '%s\n' "${TIMINGS[@]}"
  printf '%4d s  total\n' "${SECONDS}"
}
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# Runs a command up to 4 times, 10 s apart: signing needs Apple's timestamp server and the
# daemon build may download a Rust target, and a short network drop should not fail a build.
retry() {
  local attempt
  for attempt in 1 2 3 4; do
    "$@" && return 0
    [[ ${attempt} -lt 4 ]] && { echo "retrying in 10 s: $1 …" >&2; sleep 10; }
  done
  return 1
}

ARCH=""
INSTALL=0
BUILD=1
BUNDLE_DAEMON=1
APP_ONLY=0
ENV_FILE="${ASC_ENV_FILE:-${HOME}/.appstoreconnect/admin.env}"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --install) INSTALL=1 ;;
    --install-only) INSTALL=1; BUILD=0 ;;
    --no-daemon) BUNDLE_DAEMON=0 ;;
    --app-only) APP_ONLY=1 ;;
    --arch) [[ $# -ge 2 ]] || die "--arch needs arm64 or x86_64."; ARCH="$2"; shift ;;
    --env-file) [[ $# -ge 2 ]] || die "--env-file needs a path."; ENV_FILE="$2"; shift ;;
    -h|--help) sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed -e '$d' -e 's/^# \{0,1\}//'; exit 0 ;;
    *) die "Unknown option: $1 (see --help)" ;;
  esac
  shift
done

case "${ARCH}" in
  arm64) KIND="AppleSilicon"; RUST_TARGET="aarch64-apple-darwin" ;;
  x86_64) KIND="Intel"; RUST_TARGET="x86_64-apple-darwin" ;;
  "") die "Give --arch arm64 or --arch x86_64 (or run build_dmg_apple_silicon.sh / build_dmg_intel.sh)." ;;
  *) die "Unknown --arch ${ARCH}: use arm64 or x86_64." ;;
esac
# One run per kind of Mac: two would write the same work folder and DerivedData. The two
# kinds may run side by side. The lock of a run that no longer exists is taken over.
LOCK="${OUT_DIR}/.lock-${ARCH}"
mkdir -p "${OUT_DIR}"
if ! (set -C; echo $$ >"${LOCK}") 2>/dev/null; then
  holder="$(cat "${LOCK}" 2>/dev/null || true)"
  [[ -n "${holder}" ]] && kill -0 "${holder}" 2>/dev/null \
    && die "Another ${KIND} build or install is running (pid ${holder}); wait for it."
  echo $$ >"${LOCK}"
fi
trap 'rm -f "${LOCK}"' EXIT
WORK_DIR="${OUT_DIR}/dmg-work-${ARCH}"
ARCHIVE_PATH="${WORK_DIR}/${APP_NAME}-direct.xcarchive"
DERIVED_DATA="${APPLE_DIR}/build/DerivedData-direct-${ARCH}"
APP_PATH="${WORK_DIR}/${APP_NAME}.app"
DMG_PATH="${OUT_DIR}/${APP_NAME}-${KIND}.dmg"

CLI_DIR="${D1V_CLI_DIR:-${APPLE_DIR}/../../d1v-cli}"
BUNDLE_ID="ai.d1v.d1vaiapp"
INSTALL_PATH="/Applications/${APP_NAME}.app"

# Quit the running app, move the installed copy to the Trash (recoverable), copy the new
# build in and open it.
install_app() {
  [[ -d "${APP_PATH}" ]] || die "No build at ${APP_PATH}; run without --install-only first."
  # uname -m says x86_64 under Rosetta; the hardware is what matters.
  local host
  host="$(sysctl -n hw.optional.arm64 2>/dev/null | grep -qx 1 && echo arm64 || echo x86_64)"
  [[ "${host}" == "${ARCH}" ]] || die "This Mac is ${host}; the ${KIND} build is for ${ARCH} Macs. Copy ${DMG_PATH} to one instead."
  log "Installing ${APP_NAME}.app into /Applications"
  # By path: D1V in the iOS Simulator is a process of the same name.
  local app="^${INSTALL_PATH}/Contents/MacOS/${APP_NAME}"
  if pgrep -qf "${app}"; then
    osascript -e "tell application id \"${BUNDLE_ID}\" to quit" >/dev/null 2>&1 || true
    for _ in $(seq 1 50); do pgrep -qf "${app}" || break; sleep 0.2; done
    pgrep -qf "${app}" && die "${APP_NAME} is still running (it may be asking to save); quit it and run with --install-only."
  fi
  # A daemon started from the old bundle keeps running its binary from the Trash; stop only
  # that one. Builds before the signal fix could not see SIGTERM, hence the SIGKILL fallback.
  local daemon="^${INSTALL_PATH}/Contents/Helpers/d1vd"
  if pgrep -f "${daemon}" >/dev/null; then
    pkill -TERM -f "${daemon}" || true
    for _ in $(seq 1 50); do pgrep -f "${daemon}" >/dev/null || break; sleep 0.1; done
    if pgrep -f "${daemon}" >/dev/null; then
      echo "the old d1vd did not stop on SIGTERM; sending SIGKILL"
      pkill -KILL -f "${daemon}" || true
    fi
  fi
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
  local file="$1" result id status
  result="${WORK_DIR}/notary-$(basename "$1").json"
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
  OTHER_CODE_SIGN_FLAGS="--timestamp" \
  ARCHS="${ARCH}" \
  ONLY_ACTIVE_ARCH=NO

ditto "${ARCHIVE_PATH}/Products/Applications/${APP_NAME}.app" "${APP_PATH}"

retry codesign --force --sign "${IDENTITY}" --timestamp --options runtime --identifier ai.d1v.ios-sim "${APP_PATH}/Contents/Helpers/d1v-ios-sim"
# The local daemon and its launch agent: Contents/Helpers/d1vd and
# Contents/Library/LaunchAgents/ai.d1v.d1vd.plist (see D1V/Resources/ai.d1v.d1vd.plist).
# Adding files breaks the archive's signature, so the helper is signed and the app re-signed
# with the entitlements it was archived with.
if [[ ${BUNDLE_DAEMON} -eq 1 ]]; then
  [[ -f "${CLI_DIR}/Cargo.toml" ]] || die "d1v-cli not found at ${CLI_DIR} (set D1V_CLI_DIR, or pass --no-daemon)."
  command -v cargo >/dev/null || die "cargo is not installed."
  log "Building d1vd (release) from ${CLI_DIR}"
  # Asked inside the checkout: d1v-cli pins its toolchain (rust-toolchain.toml).
  if ! (cd "${CLI_DIR}" && rustup target list --installed 2>/dev/null | grep -qx "${RUST_TARGET}"); then
    log "Adding the Rust target ${RUST_TARGET}"
    (cd "${CLI_DIR}" && retry rustup target add "${RUST_TARGET}") || die "Could not add the Rust target ${RUST_TARGET}."
  fi
  # A clean checkout at a commit built before gives the same d1vd: keep it by commit.
  DAEMON_CACHE=""
  if commit="$(git -C "${CLI_DIR}" rev-parse HEAD 2>/dev/null)" && [[ -z "$(git -C "${CLI_DIR}" status --porcelain 2>/dev/null)" ]]; then
    DAEMON_CACHE="${APPLE_DIR}/build/d1vd-cache/${RUST_TARGET}/${commit}/d1vd"
  fi
  mkdir -p "${APP_PATH}/Contents/Helpers" "${APP_PATH}/Contents/Library/LaunchAgents"
  if [[ -n "${DAEMON_CACHE}" && -f "${DAEMON_CACHE}" ]]; then
    echo "d1vd of ${commit:0:7} was built before; using that copy"
    cp "${DAEMON_CACHE}" "${APP_PATH}/Contents/Helpers/d1vd"
  else
    (cd "${CLI_DIR}" && cargo build --release --locked -q -p d1v-daemon --bin d1vd --target "${RUST_TARGET}")
    cp "${CLI_DIR}/target/${RUST_TARGET}/release/d1vd" "${APP_PATH}/Contents/Helpers/d1vd"
    if [[ -n "${DAEMON_CACHE}" ]]; then
      rm -rf "${APPLE_DIR}/build/d1vd-cache/${RUST_TARGET}"
      mkdir -p "$(dirname "${DAEMON_CACHE}")"
      cp "${APP_PATH}/Contents/Helpers/d1vd" "${DAEMON_CACHE}"
    fi
  fi
  cp "${APPLE_DIR}/D1V/Resources/ai.d1v.d1vd.plist" "${APP_PATH}/Contents/Library/LaunchAgents/"
  retry codesign --force --sign "${IDENTITY}" --timestamp --options runtime --identifier ai.d1v.d1vd \
    "${APP_PATH}/Contents/Helpers/d1vd"
  codesign -d --entitlements - --xml "${APP_PATH}" >"${WORK_DIR}/app.entitlements" 2>/dev/null
  retry codesign --force --sign "${IDENTITY}" --timestamp --options runtime \
    --entitlements "${WORK_DIR}/app.entitlements" "${APP_PATH}"
fi
# Every executable must be for this kind of Mac only.
for binary in "${APP_PATH}/Contents/Helpers/d1v-ios-sim" "${APP_PATH}/Contents/MacOS/${APP_NAME}" "${APP_PATH}/Contents/Helpers/d1vd"; do
  [[ -f "${binary}" ]] || continue
  archs="$(lipo -archs "${binary}")"
  echo "$(basename "${binary}"): ${archs}"
  [[ "${archs}" == "${ARCH}" ]] || die "$(basename "${binary}") is built for ${archs}, expected ${ARCH}."
done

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

if [[ ${APP_ONLY} -eq 1 ]]; then
  echo "--app-only: no dmg was made (the last one was removed, so none is out of date)."
  if [[ ${INSTALL} -eq 1 ]]; then
    install_app
  fi
  timings
  exit 0
fi

log "Building ${APP_NAME}.dmg"
STAGING="${WORK_DIR}/staging"
mkdir -p "${STAGING}"
ditto "${APP_PATH}" "${STAGING}/${APP_NAME}.app"
ln -s /Applications "${STAGING}/Applications"
hdiutil create -volname "${APP_NAME}" -srcfolder "${STAGING}" -fs HFS+ -format UDZO -ov "${DMG_PATH}"
hdiutil verify "${DMG_PATH}"

retry codesign --force --sign "${IDENTITY}" --timestamp "${DMG_PATH}"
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
timings
