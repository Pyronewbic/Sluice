#!/usr/bin/env bats
# `sluice egress --head` (unit; no engine). The load-bearing property is not "prints a hash" but that it
# prints NO hash when the chain does not verify. Chain plumbing itself: verify-receipt-unit.bats.
load test_helper/common

setup() {
  local src; src="$(cd "$BATS_TEST_DIRNAME/.." && pwd)/src"
  # shellcheck disable=SC1090
  source "$src/00-prelude.sh"; source "$src/10-egress-helpers.sh"
  source "$src/20-lock-sbom-scan.sh"; source "$src/80-learn.sh"
  export XDG_STATE_HOME; XDG_STATE_HOME="$(mktemp -d)"
  slug="uhead"; container="sluice-uhead"; SLUICE_ALLOW_DOMAINS=""; unset SLUICE_EGRESS_FLAG_BYTES
  LOG="$XDG_STATE_HOME/sluice/$slug/egress-log.jsonl"
}
teardown() { rm -rf "$XDG_STATE_HOME"; }

GENESIS="0000000000000000000000000000000000000000000000000000000000000000"
_rec() { local TAB; TAB="$(printf '\t')"; _persist_receipt "$(printf 'reached%s%s%s1%s100' "$TAB" "$1" "$TAB" "$TAB")" ok; }
# the chain head as the ON-DISK log states it, derived independently of the code under test
_last_self() { sed -n 's/.*,"self":"\([0-9a-f]*\)"}$/\1/p' "$LOG" | tail -1; }
# bats' bare `run` folds stderr into $output, which would let commentary satisfy a head assertion.
_head_out() { cmd_egress_head "$@" 2>/dev/null; }
_head_err() { cmd_egress_head "$@" 2>&1 >/dev/null; }      # order matters: dup, then redirect
_verify_err() { cmd_egress_verify "$@" 2>&1 >/dev/null; }

@test "egress --head: an empty chain pins genesis, exit 0 (not an error)" {
  [ ! -f "$LOG" ]                        # precondition: the no-log case is what we are exercising
  run _head_out
  assert_success
  assert_output "$GENESIS"               # stdout is the head ALONE - `> head.txt` is the intended use
}

@test "egress --head: prints the last record's self hash" {
  _rec a.example.com; _rec b.example.com; _rec c.example.com
  [ "$(wc -l < "$LOG" | tr -d ' ')" = 3 ]
  run _head_out
  assert_success
  assert_output "$(_last_self)"
  [ "$output" != "$GENESIS" ]            # positive control: a populated chain moved off genesis
}

@test "egress --head: the head advances as records are appended" {
  _rec a.example.com; local first; first="$(cmd_egress_head)"
  _rec b.example.com; local second; second="$(cmd_egress_head)"
  [ -n "$first" ] && [ "$first" != "$second" ]
}

# Fail-closed contract. Assert on stdout emptiness, not the stderr message - a caller can discard stderr,
# so a message-only assertion would pass for the wrong reason.
@test "egress --head: a REORDERED chain emits no head and exits non-zero" {
  _rec a.example.com; _rec b.example.com; _rec c.example.com
  { sed -n '2p' "$LOG"; sed -n '1p' "$LOG"; sed -n '3p' "$LOG"; } > "$LOG.r"; mv "$LOG.r" "$LOG"
  run _head_out
  assert_failure
  [ -z "$output" ] || { echo "leaked a head from a broken chain: $output"; return 1; }
}

@test "egress --head: a TAMPERED record body emits no head and exits non-zero" {
  _rec a.example.com
  sed 's/a\.example\.com/z.example.com/' "$LOG" > "$LOG.r"; mv "$LOG.r" "$LOG"
  run _head_out
  assert_failure
  [ -z "$output" ] || { echo "leaked a head from a tampered chain: $output"; return 1; }
}

@test "egress --head: an unreadable log emits no head and exits non-zero" {
  _rec a.example.com
  chmod 000 "$LOG"
  run _head_out
  chmod 644 "$LOG"                       # restore before teardown so the rm -rf cannot be the thing that fails
  assert_failure
  [ -z "$output" ] || { echo "leaked a head from an unreadable chain: $output"; return 1; }
}

@test "egress --head --json: intact chain reports the head, record count, and verified true" {
  _rec a.example.com; _rec b.example.com
  run _head_out --json
  assert_success
  assert_output --partial '"schema":"sluice.egress-head/v1"'
  assert_output --partial "\"head\":\"$(_last_self)\""
  assert_output --partial '"records":2'
  assert_output --partial '"verified":true'
}

@test "egress --head --json: a broken chain reports head null + the reason, exit non-zero" {
  _rec a.example.com; _rec b.example.com
  { sed -n '2p' "$LOG"; sed -n '1p' "$LOG"; } > "$LOG.r"; mv "$LOG.r" "$LOG"
  run _head_out --json
  assert_failure
  assert_output --partial '"head":null'
  assert_output --partial '"verified":false'
  assert_output --partial '"reason":"prev-link"'
}

# The split IS the interface: `--head > head.txt` must capture a bare hash, or no later comparison matches.
@test "egress --head: context goes to stderr, never stdout" {
  _rec a.example.com
  run _head_out
  assert_success
  [ "$(printf '%s' "$output" | wc -l | tr -d ' ')" = 0 ]   # exactly one line, no trailing extras
  assert_output "$(_last_self)"
  run _head_err
  assert_output --partial "chain intact"                   # positive control: the commentary DID run
  refute_output --partial "$(_last_self)"                  # ...and did not duplicate the head onto stderr
}

# A typo'd flag must die, not downgrade to the human path at exit 0 (mirrors cmd_egress_verify).
@test "egress --head: an unknown flag is rejected, not ignored" {
  _rec a.example.com
  run _head_out --jsonn
  assert_failure
  refute_output --partial "$(_last_self)"
}

# --verify on a missing log keeps its documented empty-chain contract (exit 0), but must not read as an
# attested run: the JSON says no log was found and the human line points at head pinning.
@test "egress --verify: a missing log is reported as no-log, not as a verified chain of records" {
  [ ! -f "$LOG" ]
  run cmd_egress_verify --json
  assert_success
  assert_output '{"schema":"sluice.egress-verify/v1","verified":true,"records":0,"broken_line":null,"reason":"no-log"}'
  run _verify_err
  assert_output --partial "a deleted log looks the same"
  assert_output --partial "sluice egress --head"
  _rec a.example.com                     # positive control: with a real record, reason is null again
  run cmd_egress_verify --json
  assert_output --partial '"records":1,"broken_line":null,"reason":null'
}
