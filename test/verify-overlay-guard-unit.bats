#!/usr/bin/env bats
# Overlay-box removal guard (unit; engine stubbed). SLUICE_WORKSPACE=overlay keeps the agent's work in an
# anonymous volume that `rm -v` deletes with the container, so stop/rm/rebuild/start must refuse while
# that copy has - or may have - unapplied changes. The real overlay_guard, remove_container,
# workspace_counts, running and _audit_readable run; only the engine CLI is a stub. Every rm the stub
# receives is logged, so "nothing was deleted" is asserted on the log, not on a message.
load test_helper/common

setup() {
  local src; src="$(cd "$BATS_TEST_DIRNAME/.." && pwd)/src"
  # shellcheck disable=SC1090
  source "$src/00-prelude.sh"; source "$src/10-egress-helpers.sh"; source "$src/70-build-run.sh"
  container=sluice-ov; PROJECT_DIR=/work; RUNNER=fake; ENGINE=fake
  RMLOG="$BATS_TEST_TMPDIR/rm.log"; : > "$RMLOG"
  EXISTS=1 RUNNING=1 EXEC_OK=1 RM_OK=1 COUNTS="0 0 0"
  SLUICE_WORKSPACE=overlay; unset SLUICE_YES
}
fake() {
  case "$1 $2" in
    "container inspect") [ "$EXISTS" = 1 ] ;;
    "ps --filter") [ "$RUNNING" = 1 ] && echo "$container" ;;
    "exec -e") [ "$EXEC_OK" = 1 ] || return 1; case "$*" in *"sh -c"*) echo "$COUNTS" ;; esac ;;
    "rm -f") echo "rm $*" >> "$RMLOG"; [ "$RM_OK" = 1 ] ;;
    *) return 99 ;;
  esac
}
_rms() { wc -l < "$RMLOG" | tr -d ' '; }

@test "overlay-guard: unapplied changes refuse the removal and delete nothing" {
  COUNTS="2 1 0"
  run remove_container
  assert_failure
  assert_output --partial "unapplied overlay changes (+2 ~1 -0)"
  [ "$(_rms)" -eq 0 ]
}

@test "overlay-guard: a clean overlay copy is removed (positive control)" {
  run remove_container
  assert_success
  [ "$(_rms)" -eq 1 ]
}

@test "overlay-guard: a stopped overlay box cannot be checked, so it is not removed" {
  RUNNING=0
  run remove_container
  assert_failure
  assert_output --partial "can't be checked"
  [ "$(_rms)" -eq 0 ]
}

@test "overlay-guard: a running box whose exec fails reads as unknown, not as zero changes" {
  EXEC_OK=0
  run remove_container
  assert_failure
  [ "$(_rms)" -eq 0 ]
}

@test "overlay-guard: SLUICE_YES=1 discards deliberately" {
  COUNTS="5 0 0"; export SLUICE_YES=1
  run remove_container
  assert_success
  [ "$(_rms)" -eq 1 ]
}

@test "overlay-guard: a direct-workspace box is removed without a check" {
  unset SLUICE_WORKSPACE; COUNTS="9 9 9"
  run remove_container
  assert_success
  [ "$(_rms)" -eq 1 ]
}

@test "remove_container: no container is rc 2 and an engine refusal is rc 1 (never reported as removed)" {
  EXISTS=0
  run remove_container
  [ "$status" -eq 2 ]
  [ "$(_rms)" -eq 0 ]
  EXISTS=1; RM_OK=0; unset SLUICE_WORKSPACE
  run remove_container
  [ "$status" -eq 1 ]
}
