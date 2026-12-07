#!/usr/bin/env bats
# Central-policy CEILING enforcement (unit; no engine). Drives the real policy_evaluate with a stubbed
# _policy_raw: the deny-ip supernet-overlap fix, the fail-CLOSED refusal on a malformed ceiling arg, and
# the max-allow-ips-bytes mandate on the direct-IP lane.
load test_helper/common

setup() {
  # Pull policy_evaluate + the pure helpers it calls out of the built launcher (don't source the CLI).
  eval "$(sed -n '
    /^_ip2int()/,/^}/p
    /^_ptok_[a-z]*()/,/^}/p
    /^_num15()/,/^}/p
    /^_pmin()/,/^}/p
    /^_ip_in_cidr()/,/^}/p
    /^_lc()/,/^}/p
    /^_policy_denied_host()/,/^}/p
    /^_allow_covers_denied()/,/^}/p
    /^laundering_host()/,/^}/p
    /^base_domains()/p
    /^policy_evaluate()/,/^}/p
  ' "$ROOT/bin/sluice")"
}

# Run the real policy_evaluate against a policy body ($1); echo the refusals it collected.
_refusals() {
  local _pol="$1"
  _policy_raw() { printf '%s\n' "$_pol"; }
  policy_evaluate
  printf '%s' "$_PEVAL_REFUSALS"
}

@test "deny-ip: an entry INSIDE the deny CIDR is refused" {
  SLUICE_ALLOW_IPS="169.254.169.254:80" run _refusals "deny-ip 169.254.169.254/32"
  assert_output --partial "overlaps deny-ip"
}

@test "deny-ip: a SUPERNET entry containing the denied host is refused (the bypass this closes)" {
  SLUICE_ALLOW_IPS="169.254.169.0/24:80" run _refusals "deny-ip 169.254.169.254/32"
  assert_output --partial "overlaps deny-ip"
  SLUICE_ALLOW_IPS="10.0.0.0/8:5432" run _refusals "deny-ip 10.5.0.0/16"
  assert_output --partial "overlaps deny-ip"
}

@test "deny-ip: a disjoint entry is not refused" {
  SLUICE_ALLOW_IPS="192.168.1.5:5432" run _refusals "deny-ip 10.0.0.0/8"
  refute_output --partial "deny-ip"
}

@test "ceiling: a malformed max-hard-cap-bytes arg is a hard refusal, not a silent no-op" {
  run _refusals "max-hard-cap-bytes 10MiB"
  assert_output --partial "max-hard-cap-bytes needs a byte count"
}

@test "ceiling: a malformed max-allow-ips arg refuses" {
  run _refusals "max-allow-ips two"
  assert_output --partial "max-allow-ips needs a number"
}

@test "max-allow-ips-bytes: mandates a direct-IP volume bound when ALLOW_IPS is set" {
  SLUICE_ALLOW_IPS="10.0.0.5:5432" run _refusals "max-allow-ips-bytes 1048576"
  assert_output --partial "SLUICE_ALLOW_IPS_MAX_BYTES <= 1048576"
}

@test "max-allow-ips-bytes: satisfied when the box sets a bound within it" {
  SLUICE_ALLOW_IPS="10.0.0.5:5432" SLUICE_ALLOW_IPS_MAX_BYTES="524288" run _refusals "max-allow-ips-bytes 1048576"
  refute_output --partial "ALLOW_IPS_MAX_BYTES"
}

@test "max-allow-ips-bytes: a no-op when ALLOW_IPS is unset (no direct lane to bound)" {
  run _refusals "max-allow-ips-bytes 1048576"
  refute_output --partial "ALLOW_IPS_MAX_BYTES"
}

# M1: `sluice diff` brings a box up (ensure_up), so it must be gated by apply_policy + the validators.
@test "gate: 'diff' is in the apply_policy + validator gate cases (brings a box up)" {
  [ "$(grep -cE 'run-default\|run\|shell\|build\|rebuild\|update\|diff(\|__gates)?\)' "$ROOT/bin/sluice")" -ge 5 ]
  run grep -E 'run-default\|run\|shell\|diff(\|__gates)?\) warn_laundering' "$ROOT/bin/sluice"
  assert_success
}


# --- coverage gaps surfaced by the test-case review (changed-behavior edge/bad paths) ---
@test "ceiling: a malformed max-allow-ips-bytes arg is a hard refusal (not a silent no-op)" {
  SLUICE_ALLOW_IPS="10.0.0.5:5432" run _refusals "max-allow-ips-bytes 10MiB"
  assert_output --partial "max-allow-ips-bytes needs a byte count"
}

@test "max-allow-ips-bytes: a box exceeding the byte cap is refused" {
  SLUICE_ALLOW_IPS="10.0.0.5:5432" SLUICE_ALLOW_IPS_MAX_BYTES="2097152" run _refusals "max-allow-ips-bytes 1048576"
  assert_output --partial "caps SLUICE_ALLOW_IPS_MAX_BYTES at 1048576"
}

@test "max-allow-ips-bytes: a non-numeric SLUICE_ALLOW_IPS_MAX_BYTES on the box is refused" {
  SLUICE_ALLOW_IPS="10.0.0.5:5432" SLUICE_ALLOW_IPS_MAX_BYTES="1MiB" run _refusals "max-allow-ips-bytes 1048576"
  assert_output --partial "requires a numeric SLUICE_ALLOW_IPS_MAX_BYTES"
}

@test "ceiling: a bare max-allow-ips directive with no arg is a no-op, not a refusal (empty != malformed)" {
  run _refusals "max-allow-ips"
  refute_output --partial "max-allow-ips needs a number"
  assert_output ""
}

@test "deny-ip: the top in-range address is refused, the adjacent block is not (exact CIDR boundary)" {
  SLUICE_ALLOW_IPS="10.0.0.255:5432" run _refusals "deny-ip 10.0.0.0/24"
  assert_output --partial "overlaps deny-ip"
  SLUICE_ALLOW_IPS="10.0.1.5:5432" run _refusals "deny-ip 10.0.0.0/24"
  refute_output --partial "deny-ip"
}

# A URL-fetched policy is untrusted text. bash evaluates a[$(cmd)] both in ${!k} and in $(( )), so a
# token that reached either would run on the host. Each test plants the payload and asserts the marker
# file never appears AND the refusal fired (proving the parse ran rather than passing vacuously).
@test "policy: a forbid token carrying a command substitution is refused and never runs" {
  cd "$BATS_TEST_TMPDIR"
  run _refusals 'forbid a[$(:>pwned-forbid)]'
  assert_output --partial "malformed value(s): forbid:"
  refute_output --partial '$('
  assert_file_not_exists "$BATS_TEST_TMPDIR/pwned-forbid"
}

@test "policy: a deny-ip token carrying a command substitution is refused and never runs" {
  cd "$BATS_TEST_TMPDIR"
  SLUICE_ALLOW_IPS="10.0.0.1:80" run _refusals 'deny-ip x[$(:>pwned-ip)].1.1.1'
  assert_output --partial "malformed value(s): deny-ip:"
  assert_file_not_exists "$BATS_TEST_TMPDIR/pwned-ip"
}

@test "policy: an allow token with shell syntax never reaches the effective allowlist" {
  _policy_raw() { printf '%s\n' 'allow ok.example.com $(:>pwned-allow)'; }
  policy_evaluate
  [ "$_PEVAL_EFFECTIVE" = "ok.example.com" ]
  case "$_PEVAL_REFUSALS" in *"malformed value(s): allow:"*) ;; *) false ;; esac
}

@test "policy: well-formed forbid, deny-ip and allow tokens still work (positive control)" {
  SLUICE_DNS_OPEN=1 run _refusals "forbid SLUICE_DNS_OPEN"
  assert_output --partial "policy forbids SLUICE_DNS_OPEN=1"
  SLUICE_ALLOW_IPS="10.0.0.1:80" run _refusals "deny-ip 10.0.0.0/8"
  assert_output --partial "overlaps deny-ip"
  refute_output --partial "malformed"
}

@test "policy: an out-of-range or misshapen CIDR is refused, not parsed" {
  for bad in 256.0.0.1 10.0.0 10.0.0.0/33 1.2.3.4.5 08.0.0.1x; do
    SLUICE_ALLOW_IPS="10.0.0.1:80" run _refusals "deny-ip $bad"
    assert_output --partial "malformed value(s): deny-ip:"
  done
}

# Sources are merged URL, then user file, then /etc. A later, looser ceiling must not raise an earlier one.
@test "ceiling: the tightest max-allow-ips wins regardless of source order" {
  SLUICE_ALLOW_IPS="1.1.1.1:80 2.2.2.2:80 3.3.3.3:80" run _refusals $'max-allow-ips 2\nmax-allow-ips 999'
  assert_output --partial "policy caps SLUICE_ALLOW_IPS at 2"
  SLUICE_ALLOW_IPS="1.1.1.1:80 2.2.2.2:80 3.3.3.3:80" run _refusals $'max-allow-ips 999\nmax-allow-ips 2'
  assert_output --partial "policy caps SLUICE_ALLOW_IPS at 2"
}

@test "ceiling: the tightest max-hard-cap-bytes wins regardless of source order" {
  SLUICE_EGRESS_HARD_CAP_BYTES=5000000 run _refusals $'max-hard-cap-bytes 1000000\nmax-hard-cap-bytes 900000000'
  assert_output --partial "caps SLUICE_EGRESS_HARD_CAP_BYTES at 1000000"
}

# A 20-digit value makes `[ -gt ]` error out (rc 2), which an `&&` silently read as "under the cap".
@test "ceiling: an over-long local byte value is refused, not silently passed" {
  SLUICE_ALLOW_IPS="1.1.1.1:80" SLUICE_ALLOW_IPS_MAX_BYTES=99999999999999999999 run _refusals "max-allow-ips-bytes 1000000"
  assert_output --partial "requires a numeric SLUICE_ALLOW_IPS_MAX_BYTES"
  SLUICE_EGRESS_HARD_CAP_BYTES=99999999999999999999 run _refusals "max-hard-cap-bytes 1000000"
  assert_output --partial "requires a numeric SLUICE_EGRESS_HARD_CAP_BYTES"
}

@test "ceiling: a leading-zero value compares as decimal, not octal" {
  SLUICE_EGRESS_HARD_CAP_BYTES=0100 run _refusals "max-hard-cap-bytes 99"
  assert_output --partial "caps SLUICE_EGRESS_HARD_CAP_BYTES at 99"
  SLUICE_EGRESS_HARD_CAP_BYTES=090 run _refusals "max-hard-cap-bytes 99"
  assert_output ""
}

# A bare token is a v1 allow host. A typo'd directive (no dot) must become an unknown directive, which
# strict-unknown refuses, rather than a silently allowlisted "host".
@test "policy: a typo'd bare directive is an unknown directive, not an allowed host" {
  _policy_raw() { printf '%s\n' 'forbid-launderin' 'strict-unknown'; }
  policy_evaluate
  [ -z "$_PEVAL_EFFECTIVE" ]
  case "$_PEVAL_REFUSALS" in *"unknown directive(s): forbid-launderin"*) ;; *) false ;; esac
}

@test "policy: a dotted bare host is still allowed (v1 back-compat positive control)" {
  _policy_raw() { printf '%s\n' 'pypi.org' '.pythonhosted.org'; }
  policy_evaluate
  [ "$_PEVAL_EFFECTIVE" = ".pythonhosted.org pypi.org" ]
  [ -z "$_PEVAL_REFUSALS" ]
}

# A deny is final for the always-on base hosts too (the opt-out for, e.g., github.com is a local policy).
@test "policy: a deny removes a base host from the list passed to the box, and only that one" {
  _policy_raw() { printf '%s\n' 'deny codeload.github.com'; }
  policy_evaluate
  case " $_PEVAL_BASE " in *" codeload.github.com "*) false ;; esac
  case " $_PEVAL_BASE " in *" registry.npmjs.org "*) ;; *) false ;; esac
  [ "$(printf '%s' "$_PEVAL_BASE" | wc -w | tr -d ' ')" -eq "$(( $(base_domains | wc -w) - 1 ))" ]
}

# core/entrypoint.sh keeps a fallback copy of the base list for an older launcher; it must not drift.
@test "policy: the entrypoint's fallback base list equals base_domains()" {
  local fb
  fb="$(sed -n 's/.*for d in \${SLUICE_BASE_HOSTS-\([^}]*\)}.*/\1/p' "$ROOT/core/entrypoint.sh")"
  [ -n "$fb" ]
  [ "$fb" = "$(base_domains)" ]
}
