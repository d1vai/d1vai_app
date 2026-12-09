#!/usr/bin/env bash
# Archive and export the App Store builds (iOS .ipa and macOS .pkg) of D1V.
#
# By default this only packages: nothing is sent to App Store Connect unless --validate
# or --upload is passed explicitly.
#
# Usage:
#   source ~/.appstoreconnect/<name>.env && export ASC_KEY_PATH ASC_KEY_ID ASC_ISSUER_ID
#   apple/scripts/archive_appstore.sh [--platform ios|macos|all] [--signing auto|manual]
#                                     [--validate] [--upload]
#
#   --platform  what to package (default: all)
#   --signing   manual = installed App Store provisioning profiles + Apple Distribution;
#                        works offline, the API key is not used (default)
#               auto   = Xcode cloud-managed signing with the API key, falling back to
#                        manual when the key is not allowed to do it. The key needs cloud
#                        signing rights ("Cloud signing permission error" otherwise).
#                        WARNING: with a key, `xcodebuild -exportArchive` talks to App
#                        Store Connect even for a local export: it may refresh managed
#                        profiles and it registers a pending build-upload record
#                        (POST /v1/buildUploads, state AWAITING_UPLOAD) for this
#                        version/build. No binary is sent, but it is not a dry run.
#   --validate  run `altool --validate-app` on each exported package (submits nothing)
#   --upload    run `altool --upload-app` on each exported package (creates a build in
#               App Store Connect / TestFlight). Never implied by anything else.
#
# Environment (App Store Connect API key; required for --signing auto, --validate and
# --upload, unused otherwise):
#   ASC_KEY_PATH, ASC_KEY_ID, ASC_ISSUER_ID
#
# Output: apple/build/release/appstore/{ios,macos}/ (git-ignored).
set -euo pipefail

TEAM_ID="UYKKNPYQCG"
BUNDLE_ID="ai.d1v.d1vaiapp"
SCHEME="D1V"
APP_NAME="D1V"
CONFIGURATION="Release"
DISTRIBUTION_IDENTITY="Apple Distribution"
INSTALLER_IDENTITY="3rd Party Mac Developer Installer"

PLATFORM="all"
SIGNING="manual"
DO_VALIDATE=0
DO_UPLOAD=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --platform) PLATFORM="${2:-}"; shift 2 ;;
    --signing)  SIGNING="${2:-}"; shift 2 ;;
    --validate) DO_VALIDATE=1; shift ;;
    --upload)   DO_UPLOAD=1; shift ;;
    -h|--help)  sed -n '2,31p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "error: unknown argument: $1" >&2; exit 2 ;;
  esac
done
case "${PLATFORM}" in ios|macos|all) ;; *) echo "error: --platform must be ios, macos or all" >&2; exit 2 ;; esac
case "${SIGNING}" in auto|manual) ;; *) echo "error: --signing must be auto or manual" >&2; exit 2 ;; esac

APPLE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${APPLE_DIR}/build/release/appstore"
DERIVED_DATA="${APPLE_DIR}/build/DerivedData-appstore"

log()  { printf '\n==> %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }

command -v xcodegen >/dev/null || die "xcodegen is not installed (brew install xcodegen)."

NEEDS_KEY=0
[[ "${SIGNING}" == "auto" || ${DO_VALIDATE} -eq 1 || ${DO_UPLOAD} -eq 1 ]] && NEEDS_KEY=1
AUTH_ARGS=()
if [[ ${NEEDS_KEY} -eq 1 ]]; then
  for var in ASC_KEY_PATH ASC_KEY_ID ASC_ISSUER_ID; do
    [[ -n "${!var:-}" ]] || die "${var} is not set. Source the App Store Connect key env file and export the ASC_* variables."
  done
  [[ -f "${ASC_KEY_PATH}" ]] || die "ASC_KEY_PATH does not point to a file."
  AUTH_ARGS=(
    -allowProvisioningUpdates
    -authenticationKeyPath "${ASC_KEY_PATH}"
    -authenticationKeyID "${ASC_KEY_ID}"
    -authenticationKeyIssuerID "${ASC_ISSUER_ID}"
  )
fi

# Never let the key id or issuer id reach the terminal or a kept log. Xcode also writes
# them to $TMPDIR/*.xcdistributionlogs during an automatic export; those are not ours.
redact() {
  if [[ -n "${ASC_KEY_ID:-}" && -n "${ASC_ISSUER_ID:-}" ]]; then
    sed -e "s/${ASC_KEY_ID}/<key-id>/g" -e "s/${ASC_ISSUER_ID}/<issuer-id>/g"
  else
    cat
  fi
}

# Run xcodebuild with a redacted log file; on failure show the error lines.
run_xcodebuild() {
  local logfile="$1"; shift
  if xcodebuild "$@" 2>&1 | redact >"${logfile}"; then
    return 0
  fi
  grep -E 'error:|Error Domain|No profiles|No Accounts|permission|not allowed|requires a provisioning profile' "${logfile}" \
    | sort -u | head -20 >&2 || true
  echo "(full log: ${logfile})" >&2
  return 1
}

# Print "<name>|<uuid>|<path>" of the newest installed, unexpired App Store profile for
# the bundle id on the given platform (iOS or OSX). Prints nothing if there is none.
find_store_profile() {
  local want_platform="$1" dir f tmp name uuid appid expiry best="" best_expiry=0 now
  now="$(date +%s)"
  tmp="$(mktemp)"
  for dir in "${HOME}/Library/MobileDevice/Provisioning Profiles" \
             "${HOME}/Library/Developer/Xcode/UserData/Provisioning Profiles"; do
    [[ -d "${dir}" ]] || continue
    for f in "${dir}"/*.mobileprovision "${dir}"/*.provisionprofile; do
      [[ -f "${f}" ]] || continue
      security cms -D -i "${f}" >"${tmp}" 2>/dev/null || continue
      appid="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:application-identifier' "${tmp}" 2>/dev/null \
        || /usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.application-identifier' "${tmp}" 2>/dev/null || true)"
      [[ "${appid}" == "${TEAM_ID}.${BUNDLE_ID}" ]] || continue
      /usr/libexec/PlistBuddy -c 'Print :Platform' "${tmp}" 2>/dev/null | grep -qx " *${want_platform}" || continue
      # App Store profiles list no devices and are not enterprise (ProvisionsAllDevices).
      /usr/libexec/PlistBuddy -c 'Print :ProvisionedDevices' "${tmp}" >/dev/null 2>&1 && continue
      /usr/libexec/PlistBuddy -c 'Print :ProvisionsAllDevices' "${tmp}" >/dev/null 2>&1 && continue
      # Developer ID profiles are not App Store profiles either.
      [[ "${f}" == *.provisionprofile ]] && ! /usr/libexec/PlistBuddy -c 'Print :Entitlements:beta-reports-active' "${tmp}" >/dev/null 2>&1 \
        && ! plutil -extract DeveloperCertificates.0 raw -o - "${tmp}" 2>/dev/null | base64 -d 2>/dev/null \
             | openssl x509 -inform DER -noout -subject 2>/dev/null | grep -Eq 'Apple Distribution|3rd Party Mac Developer Application' \
        && continue
      # Skip stale profiles generated before Sign in with Apple was enabled on the App ID.
      /usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.developer.applesignin' "${tmp}" >/dev/null 2>&1 || continue
      expiry="$(date -j -f '%Y-%m-%dT%H:%M:%SZ' "$(plutil -extract ExpirationDate raw -o - "${tmp}")" +%s 2>/dev/null || echo 0)"
      [[ "${expiry}" -gt "${now}" && "${expiry}" -gt "${best_expiry}" ]] || continue
      name="$(/usr/libexec/PlistBuddy -c 'Print :Name' "${tmp}")"
      uuid="$(/usr/libexec/PlistBuddy -c 'Print :UUID' "${tmp}")"
      best="${name}|${uuid}|${f}"; best_expiry="${expiry}"
    done
  done
  rm -f "${tmp}"
  [[ -n "${best}" ]] && echo "${best}"
  return 0
}

# Entitlements under com.apple.developer.* must be granted by the profile; list the ones
# the profile lacks (empty output = the profile covers the entitlements file).
missing_profile_entitlements() {
  local entitlements_file="$1" profile_path="$2" tmp key
  tmp="$(mktemp)"
  security cms -D -i "${profile_path}" >"${tmp}" 2>/dev/null
  /usr/libexec/PlistBuddy -c 'Print' "${entitlements_file}" | sed -n 's/^    \(com\.apple\.developer\.[^ ]*\) = .*/\1/p' \
    | while read -r key; do
        /usr/libexec/PlistBuddy -c "Print :Entitlements:${key}" "${tmp}" >/dev/null 2>&1 || echo "${key}"
      done
  rm -f "${tmp}"
}

write_export_options() {
  local plist="$1" style="$2" platform="$3" profile_name="${4:-}"
  rm -f "${plist}"
  /usr/libexec/PlistBuddy \
    -c 'Add :method string app-store-connect' \
    -c 'Add :destination string export' \
    -c "Add :teamID string ${TEAM_ID}" \
    -c "Add :signingStyle string ${style}" \
    -c 'Add :manageAppVersionAndBuildNumber bool false' \
    -c 'Add :uploadSymbols bool true' \
    "${plist}" >/dev/null
  if [[ "${style}" == "manual" ]]; then
    /usr/libexec/PlistBuddy \
      -c "Add :signingCertificate string ${DISTRIBUTION_IDENTITY}" \
      -c 'Add :provisioningProfiles dict' \
      -c "Add :provisioningProfiles:${BUNDLE_ID} string ${profile_name}" \
      "${plist}" >/dev/null
    if [[ "${platform}" == "macos" ]]; then
      /usr/libexec/PlistBuddy -c "Add :installerSigningCertificate string ${INSTALLER_IDENTITY}" "${plist}" >/dev/null
    fi
  fi
}

# package_with <platform> <auto|manual>: archive + export. Returns non-zero on failure.
package_with() {
  local platform="$1" style="$2"
  local dir="${OUT_DIR}/${platform}" destination profile_platform entitlements_file
  local archive="${dir}/${APP_NAME}-${platform}.xcarchive" export_dir="${dir}/export"
  local plist="${dir}/ExportOptions.plist"
  if [[ "${platform}" == "ios" ]]; then
    destination='generic/platform=iOS'; profile_platform='iOS'
    entitlements_file="${APPLE_DIR}/D1V/Resources/D1V-iOS.entitlements"
  else
    destination='generic/platform=macOS'; profile_platform='OSX'
    entitlements_file="${APPLE_DIR}/D1V/Resources/D1V-macOS.entitlements"
  fi
  mkdir -p "${dir}"

  local common=(
    -project "${APPLE_DIR}/${APP_NAME}.xcodeproj" -scheme "${SCHEME}"
    -configuration "${CONFIGURATION}" -destination "${destination}"
    -archivePath "${archive}" -derivedDataPath "${DERIVED_DATA}"
    DEVELOPMENT_TEAM="${TEAM_ID}"
  )

  if [[ "${style}" == "auto" ]]; then
    warn "[${platform}] Automatic signing contacts App Store Connect and registers a pending build-upload record."
    rm -rf "${archive}" "${export_dir}"
    log "[${platform}] Archiving with automatic (cloud-managed) signing"
    run_xcodebuild "${dir}/archive-auto.log" archive "${common[@]}" \
      CODE_SIGN_STYLE=Automatic "${AUTH_ARGS[@]}" || return 1
    write_export_options "${plist}" automatic "${platform}"
    log "[${platform}] Exporting with automatic signing"
    run_xcodebuild "${dir}/export-auto.log" -exportArchive -archivePath "${archive}" \
      -exportOptionsPlist "${plist}" -exportPath "${export_dir}" "${AUTH_ARGS[@]}" || return 1
  else
    local found profile_name profile_path missing
    found="$(find_store_profile "${profile_platform}")"
    if [[ -z "${found}" ]]; then
      warn "[${platform}] No installed App Store provisioning profile for ${TEAM_ID}.${BUNDLE_ID} (${profile_platform})."
      return 1
    fi
    profile_name="${found%%|*}"; profile_path="${found##*|}"
    echo "[${platform}] Using profile: ${profile_name}"
    missing="$(missing_profile_entitlements "${entitlements_file}" "${profile_path}")"
    if [[ -n "${missing}" ]]; then
      warn "[${platform}] Profile \"${profile_name}\" does not grant: $(echo "${missing}" | tr '\n' ' ')"
      warn "[${platform}] Regenerate the profile after enabling the capability on the App ID."
      return 1
    fi
    rm -rf "${archive}" "${export_dir}"
    log "[${platform}] Archiving with manual signing"
    # D1V_PROVISIONING_PROFILE is read by the app target only (see project.yml); a bare
    # PROVISIONING_PROFILE_SPECIFIER on the command line would also hit the Swift packages.
    run_xcodebuild "${dir}/archive-manual.log" archive "${common[@]}" \
      CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="${DISTRIBUTION_IDENTITY}" \
      D1V_PROVISIONING_PROFILE="${profile_name}" || return 1
    write_export_options "${plist}" manual "${platform}" "${profile_name}"
    log "[${platform}] Exporting with manual signing"
    run_xcodebuild "${dir}/export-manual.log" -exportArchive -archivePath "${archive}" \
      -exportOptionsPlist "${plist}" -exportPath "${export_dir}" || return 1
  fi
}

# Print what App Review / the store will see in the exported package.
inspect_package() {
  local platform="$1" package="$2" tmp app
  tmp="$(mktemp -d)"
  log "[${platform}] Inspecting $(basename "${package}")"
  if [[ "${platform}" == "ios" ]]; then
    unzip -q "${package}" -d "${tmp}"
    app="$(find "${tmp}/Payload" -maxdepth 1 -name '*.app' | head -1)"
    local info="${app}/Info.plist"
    echo "bundle id:   $(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${info}")"
    echo "version:     $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${info}") ($(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "${info}"))"
    echo "url schemes: $(/usr/libexec/PlistBuddy -c 'Print :CFBundleURLTypes:0:CFBundleURLSchemes' "${info}" | tr -d '\n')"
    codesign -dvv "${app}" 2>&1 | grep -E '^(Authority|TeamIdentifier|Identifier)=' || true
    echo "entitlements:"
    codesign -d --entitlements - --xml "${app}" 2>/dev/null | plutil -p - || true
  else
    pkgutil --check-signature "${package}" | sed -n '1,6p' || true
    pkgutil --expand-full "${package}" "${tmp}/pkg" >/dev/null 2>&1 || true
    app="$(find "${tmp}/pkg" -name "${APP_NAME}.app" -maxdepth 4 | head -1)"
    if [[ -n "${app}" ]]; then
      local info="${app}/Contents/Info.plist"
      echo "bundle id:   $(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${info}")"
      echo "version:     $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${info}") ($(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "${info}"))"
      codesign -dvv "${app}" 2>&1 | grep -E '^(Authority|TeamIdentifier|Identifier)=' || true
      echo "entitlements:"
      codesign -d --entitlements - --xml "${app}" 2>/dev/null | plutil -p - || true
    fi
  fi
  rm -rf "${tmp}"
}

altool_run() {
  local action="$1" platform="$2" package="$3"
  if [[ "${action}" == "--validate-app" ]]; then
    xcrun altool --validate-app "${package}" -t "${platform}" \
      --api-key "${ASC_KEY_ID}" --api-issuer "${ASC_ISSUER_ID}" --p8-file-path "${ASC_KEY_PATH}" 2>&1 | redact
  else
    xcrun altool --upload-app -f "${package}" -t "${platform}" \
      --api-key "${ASC_KEY_ID}" --api-issuer "${ASC_ISSUER_ID}" --p8-file-path "${ASC_KEY_PATH}" 2>&1 | redact
  fi
}

package_platform() {
  local platform="$1" package ext
  [[ "${platform}" == "ios" ]] && ext="ipa" || ext="pkg"
  if [[ "${SIGNING}" == "auto" ]]; then
    if ! package_with "${platform}" auto; then
      warn "[${platform}] Automatic signing failed; falling back to installed profiles."
      package_with "${platform}" manual || return 1
    fi
  else
    package_with "${platform}" manual || return 1
  fi
  package="$(find "${OUT_DIR}/${platform}/export" -maxdepth 1 -name "*.${ext}" | head -1)"
  [[ -n "${package}" ]] || { warn "[${platform}] Export produced no .${ext}."; return 1; }
  inspect_package "${platform}" "${package}"
  ls -lh "${package}"
  if [[ ${DO_VALIDATE} -eq 1 ]]; then
    log "[${platform}] Validating with App Store Connect (nothing is submitted)"
    altool_run --validate-app "${platform}" "${package}" || return 1
  fi
  if [[ ${DO_UPLOAD} -eq 1 ]]; then
    log "[${platform}] Uploading to App Store Connect"
    altool_run --upload-app "${platform}" "${package}" || return 1
  fi
}

log "Generating the Xcode project"
(cd "${APPLE_DIR}" && xcodegen generate --quiet)
mkdir -p "${OUT_DIR}"

FAILED=()
if [[ "${PLATFORM}" == "ios" || "${PLATFORM}" == "all" ]]; then
  package_platform ios || FAILED+=("ios")
fi
if [[ "${PLATFORM}" == "macos" || "${PLATFORM}" == "all" ]]; then
  package_platform macos || FAILED+=("macos")
fi

if [[ ${#FAILED[@]} -gt 0 ]]; then
  die "Packaging did not complete for: ${FAILED[*]}. See the messages above and the logs under ${OUT_DIR}."
fi
log "Done"
[[ ${DO_UPLOAD} -eq 1 ]] || echo "Nothing was uploaded. Pass --upload to send the packages to App Store Connect."
