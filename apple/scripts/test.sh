#!/usr/bin/env bash
# Run the app's tests on this Mac.
#
#   apple/scripts/test.sh                 everything: the tests in parallel, then the performance
#                                         measurements alone, and the iOS Simulator build
#   apple/scripts/test.sh --changed       only test classes that concern the uncommitted changes
#   apple/scripts/test.sh NAME...         only these, as Class or Class/testMethod
#
# Use --changed or names while working, and the full run before a commit. The measurements
# (LocalPerformanceTests) have no pass mark; run beside other tests they are slow and wrong.
#
# The tests run in the background: the copy of D1V they start takes neither the focus nor the
# screen (see AppDelegate.applicationWillFinishLaunching).
#
# Options:
#   --workers N   test processes at once (default 3)
#   --no-ios      leave out the iOS Simulator build
#   --dry-run     print the chosen test classes and stop
#
# Environment: D1V_CLI_DIR, the d1v-cli checkout that builds d1vd (default ../../d1v-cli).
set -euo pipefail

APPLE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLI_DIR="${D1V_CLI_DIR:-${APPLE_DIR}/../../d1v-cli}"
DERIVED="${APPLE_DIR}/build/DerivedData-test"
LOGS="${APPLE_DIR}/build/test-logs"
PERFORMANCE="LocalPerformanceTests"
WORKERS=3
IOS=1
CHANGED=0
DRY_RUN=0
NAMES=()
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --changed) CHANGED=1 ;;
    --no-ios) IOS=0 ;;
    --dry-run) DRY_RUN=1 ;;
    --workers) [[ "${2:-}" =~ ^[1-9][0-9]*$ ]] || die "--workers needs a number."; WORKERS="$2"; shift ;;
    -h|--help) sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed -e '$d' -e 's/^# \{0,1\}//'; exit 0 ;;
    -*) die "Unknown option: $1 (see --help)" ;;
    *) NAMES+=("$1") ;;
  esac
  shift
done
cd "${APPLE_DIR}"

# The test classes in the given files.
classes_in() {
  [[ $# -gt 0 ]] || return 0
  sed -nE 's/^.*class ([A-Za-z0-9_]+): XCTestCase.*$/\1/p' "$@"
}

# Changed test files count themselves; a changed source file counts every test file that
# mentions a type it declares or extends.
changed_classes() {
  local file type tests
  { git diff --name-only --relative HEAD -- .; git ls-files --others --exclude-standard -- .; } |
    grep '\.swift$' | while read -r file; do
      [[ -f "${file}" ]] || continue
      if [[ "${file}" == D1VTests/* ]]; then
        classes_in "${file}"
        continue
      fi
      sed -nE 's/^ *(([a-z]+(\([a-z]+\))?|@[A-Za-z]+) +)*(class|struct|enum|actor|protocol|extension) ([A-Z][A-Za-z0-9_]*).*$/\5/p' "${file}" |
        grep -vxE 'View|String|Array|Color|Text|Image|Date|URL|Data' | sort -u | while read -r type; do
          tests="$(grep -rlw -- "${type}" D1VTests || true)"
          # shellcheck disable=SC2086 # file names here have no spaces
          [[ -z "${tests}" ]] || classes_in ${tests}
        done
    done | sort -u | grep -vx "${PERFORMANCE}" || true
}

if [[ ${CHANGED} -eq 1 ]]; then
  while read -r name; do [[ -z "${name}" ]] || NAMES+=("${name}"); done < <(changed_classes)
  [[ ${#NAMES[@]} -gt 0 ]] || { echo "No test mentions the changed code. Run the full tests before committing."; exit 0; }
fi
if [[ ${#NAMES[@]} -gt 0 ]]; then printf 'Selected: %s\n' "${NAMES[*]}"; fi
[[ ${DRY_RUN} -eq 0 ]] || exit 0

mkdir -p "${LOGS}"
step() { printf '%4d s  %s\n' "${SECONDS}" "$*"; }
SETTINGS=(D1V_DISTRIBUTION_FLAGS=DIRECT_DISTRIBUTION
          D1V_MACOS_ENTITLEMENTS=D1V/Resources/D1V-macOS-Direct.entitlements
          INFOPLIST_KEY_LSUIElement=YES) # start in the background: no Dock icon, never in front
MAC=(-project D1V.xcodeproj -scheme D1V -destination 'platform=macOS,arch=arm64' -derivedDataPath "${DERIVED}")

# Runs a command into its log and shows only what matters of it.
logged() {
  local name="$1" status=0
  shift
  "$@" >"${LOGS}/${name}.log" 2>&1 || status=$?
  grep -E "error: |: error:|^Test [Cc]ase .* failed|^PERF " "${LOGS}/${name}.log" | sort -u | head -60 || true
  if [[ ${status} -eq 0 ]]; then step "${name}: ok"; else step "${name}: FAILED, see ${LOGS}/${name}.log"; fi
  return "${status}"
}

step "building d1vd and the tests"
xcodegen generate >/dev/null
(cd "${CLI_DIR}" && cargo build -q -p d1v-daemon)
export TEST_RUNNER_D1VD_BIN="${CLI_DIR}/target/debug/d1vd"
logged build xcodebuild build-for-testing "${MAC[@]}" "${SETTINGS[@]}"

# Counts come from the result bundle: parallel output can break lines of the log.
run() {
  local result="${LOGS}/$1.xcresult" status=0
  rm -rf "${result}"
  logged "$1" xcodebuild test-without-building "${MAC[@]}" -resultBundlePath "${result}" "${@:2}" || status=$?
  xcrun xcresulttool get test-results summary --path "${result}" 2>/dev/null | python3 -c '
import json, sys
r = json.load(sys.stdin)
print("        %d passed, %d failed, %d skipped" % (r["passedTests"], r["failedTests"], r["skippedTests"]))
if not r["totalTestCount"]: sys.exit("error: no test ran; check the names")' || status=1
  return "${status}"
}
FAILED=0
if [[ ${#NAMES[@]} -gt 0 ]]; then
  run selected "${NAMES[@]/#/-only-testing:D1VTests/}"
  exit
fi

# StoreKitFlowTests needs the App Store build.
run tests -parallel-testing-enabled YES -parallel-testing-worker-count "${WORKERS}" \
  -skip-testing:D1VTests/StoreKitFlowTests "-skip-testing:D1VTests/${PERFORMANCE}" || FAILED=1
run performance "-only-testing:D1VTests/${PERFORMANCE}" || FAILED=1
if [[ ${IOS} -eq 1 ]]; then
  logged ios xcodebuild build -project D1V.xcodeproj -scheme D1V -derivedDataPath build/DerivedData-ios \
    -destination 'generic/platform=iOS Simulator' || FAILED=1
fi
exit "${FAILED}"
