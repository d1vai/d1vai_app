#!/usr/bin/env bash
# Build, sign, notarize and staple the macOS Developer ID build (D1V.dmg).
#
# Usage:
#   source ~/.appstoreconnect/<name>.env   # defines the three ASC_* variables
#   export ASC_KEY_PATH ASC_KEY_ID ASC_ISSUER_ID
#   apple/scripts/build_dmg.sh
#
# Required environment (App Store Connect API key, used only for notarization):
#   ASC_KEY_PATH    path to the .p8 private key
#   ASC_KEY_ID      key id
#   ASC_ISSUER_ID   issuer id
# Optional environment:
#   DEVELOPER_ID_IDENTITY  signing identity (default: the team's Developer ID Application)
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

for var in ASC_KEY_PATH ASC_KEY_ID ASC_ISSUER_ID; do
  [[ -n "${!var:-}" ]] || die "${var} is not set. Source the App Store Connect key env file and export the ASC_* variables."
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
