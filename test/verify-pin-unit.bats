#!/usr/bin/env bats
# Replay manifest write_pin (unit; no engine). `sluice lock --pin` writes a committable sluice.pin -
# the base pinned by @sha256 digest plus every apk/npm/pip/gem/go/cargo name+version - for a
# SLUICE_PIN=1 replay build (M2). It fails CLOSED two ways: a hollow inventory (the masked-read case,
# like write_lock) and a base that cannot be resolved to a digest (a pin that can't freeze its base is
# worse than none). It also refreshes sluice.lock in the same pass so the two never disagree. This
# suite extracts write_pin from the built launcher (the verify-lock-unit pattern), stubs _pin_inventory
# with a fixture + write_lock, and runs it under the launcher's real set -euo pipefail. The strict flag
# parse is checked through the dispatch, before any build.
load test_helper/common

setup() {
  local src; src="$(cd "$BATS_TEST_DIRNAME/.." && pwd)/src"
  SLUICE_BIN="${src%/src}/bin/sluice"
}

# Build a self-contained script: stubs + the extracted write_pin + an invocation. $1 = the fixture the
# _pin_inventory stub emits (the digest-checked base line + package lines).
_run_write_pin() {
  local t="$BATS_TEST_TMPDIR/write_pin.sh"
  {
    echo 'set -euo pipefail'
    printf 'PROJECT_DIR=%q\n' "$BATS_TEST_TMPDIR"
    echo 'tag="sluice-pintest:latest"'
    echo 'die() { echo "[sluice] $*" >&2; exit 1; }'
    echo 'maybe_build() { :; }'
    echo 'write_lock() { echo "[sluice] wrote lock (stub)"; : > "$PROJECT_DIR/sluice.lock"; }'
    printf '_pin_inventory() { cat <<%s\n' "EOF_INV"
    printf '%s\n' "$1"
    echo 'EOF_INV'
    echo '}'
    sed -n '/^_write_file()/,/^}/p; /^write_pin()/,/^}/p' "$SLUICE_BIN"
    echo 'write_pin'
  } > "$t"
  run bash "$t"
}

@test "write-pin: an apk-less inventory refuses to write a hollow sluice.pin" {
  _run_write_pin "base  cgr.dev/chainguard/wolfi-base@sha256:deadbeef"
  assert_failure
  assert_output --partial "hollow sluice.pin"
  refute [ -f "$BATS_TEST_TMPDIR/sluice.pin" ]
}

@test "write-pin: a base without an @sha256 digest refuses (a pin must freeze its base)" {
  _run_write_pin "$(printf 'base  cgr.dev/chainguard/wolfi-base\napk  busybox 1.36.1 Q1x')"
  assert_failure
  assert_output --partial "base image digest"
  refute [ -f "$BATS_TEST_TMPDIR/sluice.pin" ]
}

@test "write-pin: a digest-pinned inventory writes sluice.pin and refreshes sluice.lock" {
  _run_write_pin "$(printf 'base  cgr.dev/chainguard/wolfi-base@sha256:abc123\napk  busybox 1.36.1 Q1x\nnpm  left-pad 1.3.0\npip  requests 2.31.0')"
  assert_success
  assert [ -f "$BATS_TEST_TMPDIR/sluice.pin" ]
  assert [ -f "$BATS_TEST_TMPDIR/sluice.lock" ]   # --pin also refreshed the lock (single pass, one image)
  run cat "$BATS_TEST_TMPDIR/sluice.pin"
  assert_output --partial "base  cgr.dev/chainguard/wolfi-base@sha256:abc123"
  assert_output --partial "apk  busybox 1.36.1"
  assert_output --partial "npm  left-pad 1.3.0"
  assert_output --partial "pip  requests 2.31.0"
}

@test "write-pin: package lines are sorted for a stable diff" {
  _run_write_pin "$(printf 'base  x@sha256:abc\napk  zlib 1.3\napk  busybox 1.36.1 Q1x\nnpm  aaa 1.0')"
  assert_success
  # the three non-base lines come out LC_ALL=C sorted: apk busybox < apk zlib < npm aaa
  run cat "$BATS_TEST_TMPDIR/sluice.pin"
  local body; body="$(grep -vE '^#|^base ' "$BATS_TEST_TMPDIR/sluice.pin")"
  [ "$(printf '%s\n' "$body" | sed -n '1p')" = "apk  busybox 1.36.1 Q1x" ]
  [ "$(printf '%s\n' "$body" | sed -n '3p')" = "npm  aaa 1.0" ]
}

# --- strict flag parse via the dispatch (no build): an extra arg dies before write_pin ------------
@test "lock --pin: an extra arg is rejected (strict parse), before any build" {
  printf 'SLUICE_RUN_CMD="true"\n' > "$BATS_TEST_TMPDIR/sluice.config.sh"
  run bash -c "cd '$BATS_TEST_TMPDIR' && SLUICE_ENGINE=true '$SLUICE_BIN' lock --pin --bogus"
  assert_failure
  assert_output --partial "usage: sluice lock --pin"
}

# --- config_hash is pin-aware: SLUICE_PIN=1 must flip the hash (a pinned box is distinct) + a pin edit
#     rebuilds. Extract config_hash + run it against a temp CORE/config, so an env-only knob is testable.
_config_hash() {  # runs config_hash with the given SLUICE_PIN + optional pin content in PROJECT_DIR
  local t="$BATS_TEST_TMPDIR/ch.sh"
  {
    echo 'set -euo pipefail'
    printf 'PROJECT_CONFIG=%q\n' "$BATS_TEST_TMPDIR/sluice.config.sh"
    printf 'PROJECT_DIR=%q\n'    "$BATS_TEST_TMPDIR"
    printf 'CORE=%q\n'           "$BATS_TEST_TMPDIR/core"
    sed -n '/^_sha256()/,/^}/p' "$SLUICE_BIN"   # config_hash pipes through _sha256 (portable hasher)
    sed -n '/^config_hash()/,/^}/p' "$SLUICE_BIN"
    echo 'config_hash'
  } > "$t"
  SLUICE_PIN="${1:-}" run bash "$t"
}

@test "config_hash: SLUICE_PIN=1 flips the hash vs an unpinned build" {
  printf 'SLUICE_RUN_CMD="true"\n' > "$BATS_TEST_TMPDIR/sluice.config.sh"
  mkdir -p "$BATS_TEST_TMPDIR/core"; printf 'x\n' > "$BATS_TEST_TMPDIR/core/f"
  printf 'base  x@sha256:abc\napk  busybox  1.36.1  Q1x\n' > "$BATS_TEST_TMPDIR/sluice.pin"
  _config_hash ""; local h_off="$output"
  _config_hash 1; local h_on="$output"
  [ -n "$h_off" ] && [ -n "$h_on" ] && [ "$h_off" != "$h_on" ]
}

@test "config_hash: a sluice.pin edit rebuilds in pin mode" {
  printf 'SLUICE_RUN_CMD="true"\n' > "$BATS_TEST_TMPDIR/sluice.config.sh"
  mkdir -p "$BATS_TEST_TMPDIR/core"; printf 'x\n' > "$BATS_TEST_TMPDIR/core/f"
  printf 'base  x@sha256:abc\napk  busybox  1.36.1  Q1x\n' > "$BATS_TEST_TMPDIR/sluice.pin"
  _config_hash 1; local h1="$output"
  printf 'base  x@sha256:abc\napk  busybox  1.37.0  Q1y\n' > "$BATS_TEST_TMPDIR/sluice.pin"
  _config_hash 1; local h2="$output"
  [ "$h1" != "$h2" ]
}

# Host-side mirror of core/replay.sh's field check: a crafted pin is refused before any build starts.
# The ESC byte in one entry also proves the reported entry is sanitized for the terminal.
@test "pin: _pin_bad_entry names an option-, URL- or shell-shaped entry and passes real coordinates" {
  eval "$(sed -n '/^_pin_bad_entry()/,/^}/p' "$SLUICE_BIN")"
  local p="$BATS_TEST_TMPDIR/sluice.pin"
  printf 'base  x@sha256:a\napk  libcrypto3  3.4.1-r0  Q1x\nnpm  @anthropic-ai/claude-code  2.1.7\n' > "$p"
  run _pin_bad_entry "$p"
  assert_success
  assert_output ""
  printf 'apk  busybox  1.36.1\napk  --repository  http://evil.example/x\n' > "$p"
  run _pin_bad_entry "$p"
  assert_output "apk --repository http://evil.example/x"
  printf 'npm  ok  1.0\x1b]0;pwn\n' > "$p"
  run _pin_bad_entry "$p"
  assert_output "npm ok 1.0??0?pwn"
  [[ "$output" != *$'\033'* ]]
}

# The box can write the project dir, so it can plant sluice.pin as a symlink to a host file. The host-side
# write must replace the link, never write through it.
@test "pin: write_pin replaces a planted sluice.pin symlink instead of writing through it" {
  local victim="$BATS_TEST_TMPDIR/victim.rc"
  printf 'precious\n' > "$victim"
  ln -s "$victim" "$BATS_TEST_TMPDIR/sluice.pin"
  _run_write_pin "$(printf 'base  x@sha256:abc\napk  busybox  1.36.1')"
  assert_success
  [ "$(cat "$victim")" = "precious" ]
  [ ! -L "$BATS_TEST_TMPDIR/sluice.pin" ]
  grep -q '^apk  busybox  1.36.1' "$BATS_TEST_TMPDIR/sluice.pin" || grep -q '^apk busybox 1.36.1' "$BATS_TEST_TMPDIR/sluice.pin"
  [ -z "$(find "$BATS_TEST_TMPDIR" -maxdepth 1 -name '.sluice-tmp.*')" ]   # no temp left behind
}
