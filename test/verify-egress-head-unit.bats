#!/usr/bin/env bats
# `sluice egress --head` (unit; no engine). The head is what a user pins OUTSIDE the box to upgrade
# tamper-evidence to non-repudiation, so the load-bearing property is not "prints a hash" - it is that
# it prints NO hash when the chain does not verify. A head emitted from a rebuilt chain would launder a
# tampered log into a trusted-looking pin, which is precisely the attack `--verify` alone cannot catch.
# Chain plumbing itself is covered by verify-receipt-unit.bats; this suite owns the head contract.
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
# Stream splitters. bats' bare `run` FOLDS stderr into $output, which would make "stdout carries the
# head alone" untestable - and would let the stderr commentary satisfy an assertion meant for the head.
_head_out() { cmd_egress_head "$@" 2>/dev/null; }          # stdout only (what a `> head.txt` captures)
_head_err() { cmd_egress_head "$@" 2>&1 >/dev/null; }      # stderr only (order matters: dup, then redirect)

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

# The fail-closed contract. Reorder trips prev-link; a body byte-flip trips self-hash. Neither may
# yield a pinnable head on stdout - assert on stdout emptiness, not on the stderr message (production
# callers can discard stderr, so a message-only assertion would pass for the wrong reason).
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

# The stream split IS the interface: `sluice egress --head > head.txt` must write a pinnable hash and
# nothing else, with the human context on stderr. If commentary ever leaked to stdout, every pinned head
# on every user's machine would silently become a multi-line file that no later comparison can match.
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

# A typo'd flag must die, not silently downgrade to the human path at exit 0 - the same strictness
# cmd_egress_verify enforces (a CI `--headd`/`--jsonn` would otherwise pin nothing and look fine).
@test "egress --head: an unknown flag is rejected, not ignored" {
  _rec a.example.com
  run _head_out --jsonn
  assert_failure
  refute_output --partial "$(_last_self)"
}
