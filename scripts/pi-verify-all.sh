#!/usr/bin/env bash
# 全量功能回归。详细日志和 Xcode 结果各自保留在本次运行目录。
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPORT="${PI_VERIFY_REPORT:-/tmp/pi-verify-report.txt}"
FAILED_STAGES=()

say() { printf '%s\n' "$@" | tee -a "$REPORT"; }

record_failure() {
  local stage
  for stage in "${FAILED_STAGES[@]:-}"; do
    if [ "$stage" = "$1" ]; then return; fi
  done
  FAILED_STAGES+=("$1")
}

run_stage() {
  local stage=$1
  shift
  say "=== $stage ==="
  "$@" > "$LOG_DIR/$stage.log" 2>&1
  local status=$?
  say "$stage EXIT=$status log=$LOG_DIR/$stage.log"
  if [ "$status" -ne 0 ]; then record_failure "$stage"; fi
}

is_expected_offline_skip() {
  case "$1" in
    PIiOSNetTests.RealBootstrapInstallTests/testInstallsPairsStartsUnitAndVerifiesDeviceToken|\
    PIiOSNetTests.RealLongHistoryConnectionTests/testRealLongHistoryAttachesPagesAndStaysOnline|\
    PIiOSNetTests.RealLongHistoryConnectionTests/testRealLongHistoryAutomaticallyRestoresAfterIsolatedRestart|\
    PIiOSNetTests.RealLongHistoryConnectionTests/testRealLongHistoryAutomaticallyRestoresAfterLocalTransportDrop|\
    PIiOSNetTests.RealModelDiscoveryTests/testRemoteModelDiscoveryUsesActiveDirectRACP|\
    PIiOSNetTests.RealProviderImportTests/testProviderImportUsesRACPV2AgainstIsolatedHost|\
    PIiOSNetTests.RealProviderRemoveTests/testRACPV2ProviderRemoveAndIdempotentAbsent|\
    PIiOSNetTests.RealRemoteDirectIntegrationTests/testRemoteDirectReachesOnlineAndListsProjectsWithoutSSH|\
    PIiOSNetTests.RealServerSmokeTests/testHandshakeExecAndTunnelAgainstRealServer|\
    PIiOSNetTests.RealServerStabilityTests/testRealServerConnectionStaysOnline|\
    PI_IOSTests.RealAppConnectionTests/testAppLayerConnectionStaysOnline|\
    PI_IOSTests.WorkspaceLoopbackTests/testGroupStreamApprovalAndDelivery|\
    PI_IOSTests.WorkspaceLoopbackTests/testSoloRoutinePostsToPrivateChat|\
    PI_IOSUITests.ConnectionCodefixE2ETests/testAC08StreamingThenRunStateClearedOnCompletion|\
    PI_IOSUITests.ConnectionCodefixE2ETests/testAC09InterruptStopsTurnAndClearsRunningState|\
    PI_IOSUITests.HostDeletionIsolationUITests/testDeletingHostBOnlyRemovesLocalRecord|\
    PI_IOSUITests.LiveChatUITests/testLiveChatRoundTrip|\
    PI_IOSUITests.ProjectsLaunchUITests/testEditedProjectNameSurvivesDirectoryNavigation|\
    PI_IOSUITests.ProjectsLaunchUITests/testLiveProviderImportUsingEnvironment|\
    PI_IOSUITests.ProjectsLaunchUITests/testLiveSessionHistoryMatchesHostContent|\
    PI_IOSUITests.ProjectsLaunchUITests/testSettingsShowHostVersionAndSystemdState|\
    PI_IOSUITests.ProjectsLaunchUITests/testUnreadableChildClearsStaleParentAndDisablesRegistration|\
    PI_IOSUITests.RealTwoHostKeychainUITests/testPairTwoRealHostsAndReconnectEachScopedToken|\
    PI_IOSUITests.ServerInstallLatestUITests/testInstallsBundledFallbackOnRealServer|\
    PI_IOSUITests.ServerInstallLatestUITests/testInstallsLatestStableReleaseOnRealServer|\
    PI_IOSUITests.UIRegressionSuiteTests/testLiveHostSubstitute) return 0 ;;
    *) return 1 ;;
  esac
}

report_xctest() {
  local stage=$1 bundle=$2 log=$3 summary total skipped failures
  local test_module=${bundle//-/_} identifier identified_skips=0
  summary=$(awk -v suite="Test Suite '$bundle.xctest'" '
    index($0, suite " passed") == 1 || index($0, suite " failed") == 1 {
      if (getline && $0 ~ /Executed [0-9]+ tests?/) result = $0
    }
    END { if (result != "") { sub(/^[[:space:]]+/, "", result); print result } }
  ' "$log" 2>/dev/null)
  if [[ "$summary" =~ ^Executed\ ([0-9]+)\ tests?,\ with\ (([0-9]+)\ tests?\ skipped\ and\ )?([0-9]+)\ failures? ]]; then
    total=${BASH_REMATCH[1]}
    skipped=${BASH_REMATCH[3]:-0}
    failures=${BASH_REMATCH[4]}
    if [[ $stage == L2-* ]]; then
      executed=$((executed + total))
      skipped_count=$((skipped_count + skipped))
      failures_count=$((failures_count + failures))
    fi
    say "$stage $summary"
    if [ "$total" -le "$skipped" ] || [ "$failures" -ne 0 ]; then record_failure "$stage"; fi
    while IFS= read -r identifier; do
      identified_skips=$((identified_skips + 1))
      if ! is_expected_offline_skip "$identifier"; then
        say "$stage 出现意外跳过 $identifier"
        record_failure "$stage"
      fi
    done < <(sed -nE "s|^Test Case '-\[(${test_module}\.[^ ]+) ([^]]+)\]' skipped .*|\1/\2|p" "$log")
    if [ "$identified_skips" -ne "$skipped" ]; then
      say "$stage 跳过报告不完整（汇总 ${skipped}，已识别 ${identified_skips}）"
      record_failure "$stage"
    fi
  else
    say "$stage 缺少 $bundle 的测试结果"
    record_failure "$stage"
  fi
}

report_swiftpm() {
  local log=$1
  local executed=0 skipped_count=0 failures_count=0
  report_xctest L2-core PIiOSCoreTests "$log"
  report_xctest L2-net PIiOSNetTests "$log"
  say "L2-swift Executed=$executed skipped=$skipped_count failures=$failures_count"
}

if [[ ${BASH_SOURCE[0]} != "$0" ]]; then return 0; fi
if [[ ${1-} != --all || $# != 1 ]]; then
  printf 'Use scripts/pi-one.py for one test or %s --all for a full offline run.\n' "$0" >&2
  exit 2
fi
LOG_DIR=$(mktemp -d "${TMPDIR:-/tmp}/pi-verify.XXXXXX") || exit 1
: > "$REPORT" || exit 1
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
PI_SIM_UDID=$(python3 "$ROOT/scripts/pi_simulator.py") || exit 1
export PI_SIM_UDID
# Keep new live test flags and forwarded credentials out of the offline run too.
for key in ${!PI_@} ${!TEST_RUNNER_PI_@}; do
  case $key in PI_SIM_UDID|PI_VERIFY_REPORT) continue ;; esac
  unset "$key"
done
say "详细日志与 Xcode 结果目录 $LOG_DIR"
run_stage L1-typecheck pnpm --dir "$ROOT/apps/pi-adaptor" typecheck
run_stage L1-host env NO_COLOR=1 pnpm --dir "$ROOT/apps/pi-adaptor" test
if ! grep -E '^[[:space:]]*(Test Files|Tests)[[:space:]]' "$LOG_DIR/L1-host.log" | tee -a "$REPORT"; then
  say "L1-host 缺少 Vitest 测试结果"
  record_failure L1-host
fi

run_stage architecture python3 "$ROOT/scripts/check-ios-architecture.py" "$ROOT"
run_stage release-consistency python3 "$ROOT/scripts/check-host-release-consistency.py" --metadata-only

run_stage L2-swift arch -arm64 swift test --package-path "$ROOT/apps/ios/PIiOSKit" --disable-sandbox
report_swiftpm "$LOG_DIR/L2-swift.log"

run_stage L2b-state python3 "$ROOT/scripts/pi-one.py" state
grep -F 'StateFile regression checks passed' "$LOG_DIR/L2b-state.log" | tee -a "$REPORT"

run_stage L2b-app env PI_TEST_LOG="$LOG_DIR/app-xcode.log" PI_TEST_RESULT="$LOG_DIR/app.xcresult" \
  bash "$ROOT/scripts/pi-test.sh" --all PI-IOSTests
report_xctest L2b-app PI-IOSTests "$LOG_DIR/app-xcode.log"

# Both loopback cases require a fresh server and a different scripted model.
# The driver checks the XCTest result and the server state for each run.
for mode in team solo; do
  run_stage "L2c-$mode" env B5="$LOG_DIR" pnpm --dir "$ROOT/apps/pi-adaptor" exec tsx \
    "$ROOT/scripts/test-bots-loopback.mjs" "--$mode"
done

run_stage L3-ui env PI_TEST_LOG="$LOG_DIR/ui-xcode.log" PI_TEST_RESULT="$LOG_DIR/ui.xcresult" \
  bash "$ROOT/scripts/pi-test.sh" --all PI-IOSUITests
report_xctest L3-ui PI-IOSUITests "$LOG_DIR/ui-xcode.log"

run_stage L3-visual env PI_TEST_LOG="$LOG_DIR/visual-xcode.log" PI_TEST_RESULT="$LOG_DIR/visual.xcresult" \
  bash "$ROOT/scripts/pi-test.sh" PI-IOSUITests/VisualReviewUITests
report_xctest L3-visual PI-IOSUITests "$LOG_DIR/visual-xcode.log"

if [ "${#FAILED_STAGES[@]}" -gt 0 ]; then
  say "FAILED_STAGES:${FAILED_STAGES[*]}" "DONE"
  exit 1
fi
say "DONE"
