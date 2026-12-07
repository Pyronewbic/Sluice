#!/usr/bin/env bats
# wait_ready (unit; no engine). The entrypoint prints "[sluice] ready" only after the firewall and its
# self-tests pass, so the launcher must never exec into a box that has not said it. The engine and
# sleep are stubbed (the dependencies); wait_ready itself is the real function from bin/sluice.
load test_helper/common

# $1 = body of the stubbed `logs`, $2 = body of the stubbed `ps`. Every logs call appends to CALLS.
_run_wait() {
  local t="$BATS_TEST_TMPDIR/w.sh"
  cat > "$t" <<STUBS
set -euo pipefail
RUNNER=fake; ENGINE=fake
CALLS="$BATS_TEST_TMPDIR/calls"; : > "\$CALLS"
sleep() { :; }
fake() {
  case "\$1" in
    logs) echo x >> "\$CALLS"; $1 ;;
    ps)   $2 ;;
  esac
}
STUBS
  sed -n '/^wait_ready()/,/^}/p' "$ROOT/bin/sluice" >> "$t"
  echo 'if wait_ready sluice-t; then echo READY; else echo NOTREADY; fi' >> "$t"
  run bash "$t"
}
_calls() { wc -l < "$BATS_TEST_TMPDIR/calls" | tr -d ' '; }

@test "ready-wait: a running box that never reports ready is refused after the full wait" {
  _run_wait 'echo booting' 'echo sluice-t'
  assert_success
  assert_output "NOTREADY"
  [ "$(_calls)" -eq 180 ]
}

@test "ready-wait: a box that reports ready on the third poll is accepted" {
  _run_wait '[ "$(wc -l < "$CALLS")" -ge 3 ] && echo "[sluice] ready. exec sessions" || echo booting' 'echo sluice-t'
  assert_output "READY"
  [ "$(_calls)" -eq 3 ]
}

@test "ready-wait: a box that exits during boot fails on the first poll, not after the full wait" {
  _run_wait 'echo "[firewall] FATAL"' 'true'
  assert_output "NOTREADY"
  [ "$(_calls)" -eq 1 ]
}

@test "ready-wait: a differently named running box does not count as this one" {
  _run_wait 'echo booting' 'echo sluice-t-other'
  assert_output "NOTREADY"
  [ "$(_calls)" -eq 1 ]
}

# Piping a large log into grep -q under pipefail can SIGPIPE the producer after the match and read a
# ready box as not ready. wait_ready captures the output first.
@test "ready-wait: a ready line followed by megabytes of log output is still seen under pipefail" {
  _run_wait 'echo "[sluice] ready."; head -c 2000000 /dev/zero | tr "\\0" x' 'echo sluice-t'
  assert_output "READY"
  [ "$(_calls)" -eq 1 ]
}

# running() decides whether `sluice` recreates the box. Piping ps into grep -q under pipefail can SIGPIPE
# ps after the match and report a running box as stopped; running() captures first.
@test "running: a box listed first in megabytes of ps output still reads as running under pipefail" {
  local t="$BATS_TEST_TMPDIR/r.sh"
  { echo 'set -euo pipefail'; echo 'RUNNER=fake; container=sluice-t'
    echo 'fake() { echo sluice-t; head -c 2000000 /dev/zero | tr "\0" x; echo; }'
    sed -n '/^running()/p' "$ROOT/bin/sluice"
    echo 'n=0; for i in 1 2 3 4 5; do running && n=$((n+1)); done; echo "running $n/5"'; } > "$t"
  run bash "$t"
  assert_output "running 5/5"
}
