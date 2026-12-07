#!/usr/bin/env bats
# `sluice egress --profile` (unit; no engine). Two jobs: size a byte cap from observed volume, and
# surface per-host CUMULATIVE volume across runs - the low-and-slow channel no per-run cap can see.
load test_helper/common

setup() {
  local src; src="$(cd "$BATS_TEST_DIRNAME/.." && pwd)/src"
  # shellcheck disable=SC1090
  source "$src/00-prelude.sh"; source "$src/10-egress-helpers.sh"
  source "$src/20-lock-sbom-scan.sh"; source "$src/80-learn.sh"
  export XDG_STATE_HOME; XDG_STATE_HOME="$(mktemp -d)"
  slug="uprof"; container="sluice-uprof"; SLUICE_ALLOW_DOMAINS=""; unset SLUICE_EGRESS_FLAG_BYTES
  LOG="$XDG_STATE_HOME/sluice/$slug/egress-log.jsonl"
}
teardown() { rm -rf "$XDG_STATE_HOME"; }

TAB="$(printf '\t')"
# one run reaching $1 with $2 bytes (repeatable; each call is a distinct run)
_run1() { _persist_receipt "$(printf 'reached\t%s\t1\t%s' "$1" "$2")" ok; }
# one run reaching two hosts: $1/$2 bytes and $3/$4 bytes
_run2() { _persist_receipt "$(printf 'reached\t%s\t1\t%s\nreached\t%s\t1\t%s' "$1" "$2" "$3" "$4")" ok; }
_prof_out() { cmd_egress_profile "$@" 2>/dev/null; }
_prof_err() { cmd_egress_profile "$@" 2>&1 >/dev/null; }
# write a raw (un-chained) record as the whole log - the state dir is created lazily by _persist_receipt,
# so the crafted-log tests that bypass it must mkdir first
_raw() { mkdir -p "$(dirname "$LOG")"; printf '%s\n' "$1" > "$LOG"; }

@test "profile: no log yet reports zero runs rather than failing" {
  run _prof_out --json
  assert_success
  assert_output --partial '"runs":0'
}

@test "profile: per-run stats are computed over the observed runs" {
  _run1 a.example.com 100; _run1 a.example.com 300; _run1 a.example.com 200
  run _prof_out --json
  assert_success
  assert_output --partial '"runs":3'
  assert_output --partial '"total_bytes":600'
  assert_output --partial '"max_bytes":300'
  assert_output --partial '"median_bytes":200'
  assert_output --partial '"mean_bytes":200'
}

# The defect this suite was written against: --runs windowed the per-run stats but NOT the per-host
# tallies, so the table read "58 MB cumulative, 13/3 runs" - a host column contradicting its own header.
@test "profile: --runs N windows the per-host tallies, not just the per-run stats" {
  _run1 a.example.com 1000; _run1 a.example.com 1000
  _run1 a.example.com 7; _run1 a.example.com 7
  run _prof_out --runs 2 --json
  assert_success
  assert_output --partial '"runs":2'
  assert_output --partial '"bytes":14'          # only the last two runs, not all four
  refute_output --partial '"bytes":2014'
}

# The A1 case: a host under any tolerable per-run cap that never stops sending.
@test "profile: a low-and-slow host accumulates visibly in the cumulative column" {
  local i=0
  while [ "$i" -lt 10 ]; do _run2 drip.example.com 5000 bulk.example.com 100; i=$((i+1)); done
  run _prof_out --json
  assert_success
  assert_output --partial '"host":"drip.example.com","bytes":50000,"runs":10'
  assert_output --partial '"host":"bulk.example.com","bytes":1000,"runs":10'
  # ...and it sorts ABOVE the larger-looking host, which is the whole point of the view
  [[ "$output" == *'drip.example.com'*'bulk.example.com'* ]]
}

# _json_esc escapes a data quote as \", so `","class":"` with REAL quotes is always the true delimiter.
# A hostname carrying a whole forged element must therefore stay one value, not become two hosts.
@test "profile: a crafted hostname cannot forge an extra host entry" {
  _run1 'x},{"host":"phantom.example","class":"reached","requests":9,"bytes":999999,"high_volume":false' 1000
  run _prof_out --json
  assert_success
  [ "$(printf '%s' "$output" | grep -o '"max_run_bytes"' | grep -c .)" = 1 ]   # exactly ONE host object
  refute_output --partial '"bytes":999999'
}

@test "profile: a hostname's quote is unescaped once for humans and re-escaped once for JSON" {
  _run1 'quo"te.example' 2000
  run _prof_out
  assert_success
  assert_output --partial 'quo"te.example'          # human: the real name, not quo\"te.example
  run _prof_out --json
  assert_output --partial '"host":"quo\"te.example"'  # JSON: escaped exactly once
  refute_output --partial '\\\"te.example'
}

@test "profile: a blank line is not counted as a run" {
  _run1 a.example.com 100
  printf '\n' >> "$LOG"
  printf 'not-a-sluice-record\n' >> "$LOG"
  run _prof_out --json
  assert_success
  assert_output --partial '"runs":1'
  refute_output --partial '"last_ts":""'
}

# mawk's %d truncates past int32; the byte emitters must use %.0f. CI's awk hides this, mawk does not.
@test "profile: a volume over 2 GiB is not truncated" {
  _run1 big.example.com 5000000000
  run _prof_out --json
  assert_success
  assert_output --partial '"max_bytes":5000000000'
  assert_output --partial '"bytes":5000000000'
}

@test "profile: --runs rejects zero, non-numeric, and absurd values" {
  _run1 a.example.com 100
  run _prof_out --runs 0;    assert_failure
  run _prof_out --runs abc;  assert_failure
  run _prof_out --runs 9999999999999; assert_failure
  run _prof_out --nope;      assert_failure
}

# A leading zero is invalid octal to $(( )) and would abort the command outright.
@test "profile: --runs accepts a leading-zero count" {
  _run1 a.example.com 100
  run _prof_out --runs 08 --json
  assert_success
  assert_output --partial '"runs":1'
}

# Advisory, not a gate - but reporting a rebuilt log's numbers silently would be fail-open.
@test "profile: a log that does not verify still reports, with a warning on stderr" {
  _run1 a.example.com 100; _run1 b.example.com 200
  { sed -n '2p' "$LOG"; sed -n '1p' "$LOG"; } > "$LOG.r"; mv "$LOG.r" "$LOG"
  run _prof_err --json
  assert_output --partial "does not verify"
  run _prof_out --json
  assert_success                                   # still reports; the warning does not gate it
  assert_output --partial '"runs":2'
}

@test "profile: the suggested cap is derived from the largest observed run" {
  _run1 a.example.com 100; _run1 a.example.com 4096
  run _prof_out
  assert_success
  assert_output --partial "SLUICE_EGRESS_MAX_BYTES=8192"
}

# --- adversarial regressions (attack-changes, on the untrusted-log path) ---

# A record writer always emits "bytes", but a crafted log element may omit it. The bytes scan must stop
# at the host object's own `}`, or a bytes-less host silently borrows the NEXT host's count.
@test "profile: a host element with no bytes key does not steal a neighbor's byte count" {
  _raw '{"schema":"sluice.egress/v1","run":"r1","ts":"2026-01-01T00:00:00Z","box":"uprof","status":"ok","confighash":"x","allowlist":[],"totals":{"reached":2,"blocked":0,"bytes":999},"hosts":[{"host":"nokey.example","class":"reached","requests":1},{"host":"has.example","class":"reached","requests":1,"bytes":999,"high_volume":false}],"prev":"0000000000000000000000000000000000000000000000000000000000000000","self":"x"}'
  run _prof_out --json
  assert_success
  assert_output --partial '"host":"nokey.example","bytes":0'
  assert_output --partial '"host":"has.example","bytes":999'
}

# A crafted `ts` renders raw on the human path; it must not carry terminal control bytes (the sibling
# host field is already sanitized). Assert on raw bytes, since the escape would be invisible in $output.
@test "profile: a control byte in a crafted ts is not emitted to the human terminal" {
  local esc; esc="$(printf '\033')"
  mkdir -p "$(dirname "$LOG")"
  printf '{"schema":"sluice.egress/v1","run":"r1","ts":"%s[31mX%s[0m","box":"uprof","status":"ok","confighash":"x","allowlist":[],"totals":{"reached":1,"blocked":0,"bytes":100},"hosts":[{"host":"a.example","class":"reached","requests":1,"bytes":100,"high_volume":false}],"prev":"0000000000000000000000000000000000000000000000000000000000000000","self":"x"}\n' "$esc" "$esc" > "$LOG"
  cmd_egress_profile > "$BATS_TEST_TMPDIR/out.txt" 2>/dev/null || true
  # flatten ALL bytes to one continuous hex string: od/xxd wrap lines, which can split "1b5b" across a
  # boundary and mask a real ESC. 1b5b = ESC '[' (a CSI); it must not survive to stdout.
  run bash -c "od -An -tx1 '$BATS_TEST_TMPDIR/out.txt' | tr -d ' \n'"
  refute_output --partial "1b5b"
  # positive control: the render DID run (the header line is present)
  run cat "$BATS_TEST_TMPDIR/out.txt"
  assert_output --partial "egress profile"
}

# A crafted byte total near INT64_MAX makes the 2x suggestion overflow to a NEGATIVE value, which the
# byte-cap parser treats as non-numeric and IGNORES - a self-defeating "disable the gate" suggestion.
@test "profile: an overflowing max run yields no negative suggested cap" {
  _raw '{"schema":"sluice.egress/v1","run":"r1","ts":"2026-01-01T00:00:00Z","box":"uprof","status":"ok","confighash":"x","allowlist":[],"totals":{"reached":1,"blocked":0,"bytes":5000000000000000000},"hosts":[{"host":"a.example","class":"reached","requests":1,"bytes":5000000000000000000,"high_volume":false}],"prev":"0000000000000000000000000000000000000000000000000000000000000000","self":"x"}'
  run _prof_out
  assert_success
  refute_output --partial "MAX_BYTES=-"            # never suggest a negative (gate-disabling) value
  assert_output --partial "implausibly large"      # the clamped, honest message instead
}

# The writer side of the same bug: the receipt's totals.bytes and egress_tx_total summed with awk
# `print`, which formats through OFMT (%.6g), so an older mawk (Debian/Ubuntu 1.3.4-20200120, what CI
# runs) wrote 5e+09. The byte gate's digit check then read that as 0 and passed a 5 GB run.
@test "receipt + byte total: a run over 2 GiB is recorded and summed as an exact integer" {
  _run1 big.example.com 5000000000
  run grep -o '"totals":{[^}]*}' "$LOG"
  assert_output '"totals":{"reached":1,"blocked":0,"bytes":5000000000}'
  _squid_log() { printf '1.0 10.0.0.2 TCP_TUNNEL/200 CONNECT x ssl_sni=big.example.com tx=5000000000 rx=1\n'; }
  run egress_tx_total
  assert_output "5000000000"
}
