#!/usr/bin/env bats
# Hard egress cap (unit; no engine). The in-box enforcement is a real xt_quota rule (covered by
# verify-security-hardcap.bats on a live box); here we cover the host-side gates that can run without
# Docker: the numeric/floor validation (fail closed) and the `max-hard-cap-bytes N` policy directive
# (an org mandating the ceiling). validate_egress_hard_caps is extracted from the built launcher;
# policy_evaluate is sourced and driven with a stubbed policy body.
load test_helper/common

setup() {
  local src; src="$(cd "$BATS_TEST_DIRNAME/.." && pwd)/src"
  SLUICE_BIN="${src%/src}/bin/sluice"
  # shellcheck disable=SC1090
  source "$src/00-prelude.sh"; source "$src/10-egress-helpers.sh"; source "$src/30-doctor-ls.sh"
}

_run_validate_caps() {  # $1 = SLUICE_EGRESS_HARD_CAP_BYTES, $2 = SLUICE_ALLOW_IPS_MAX_BYTES
  local t="$BATS_TEST_TMPDIR/vc.sh"
  {
    echo 'set -euo pipefail'
    echo 'die() { echo "[sluice] $*" >&2; exit 1; }'
    sed -n '/^validate_egress_hard_caps()/,/^}/p' "$SLUICE_BIN"
    echo 'validate_egress_hard_caps'
  } > "$t"
  SLUICE_EGRESS_HARD_CAP_BYTES="$1" SLUICE_ALLOW_IPS_MAX_BYTES="${2:-}" run bash "$t"
}

@test "hardcap validate: a non-numeric cap dies" {
  _run_validate_caps "lots"; assert_failure; assert_output --partial "must be a byte count"
}
@test "hardcap validate: below the 1 MiB floor dies (would brick the box at boot)" {
  _run_validate_caps "1000"; assert_failure; assert_output --partial ">= 1048576"
}
@test "hardcap validate: exactly 1 MiB passes" { _run_validate_caps "1048576"; assert_success; }
@test "hardcap validate: an unset cap passes untouched" { _run_validate_caps ""; assert_success; }
@test "allow-ips budget validate: a non-numeric budget dies" {
  _run_validate_caps "" "lots"; assert_failure; assert_output --partial "SLUICE_ALLOW_IPS_MAX_BYTES"
}
@test "allow-ips budget validate: a numeric budget passes" { _run_validate_caps "" "1000000"; assert_success; }
# The in-box firewall refuses these (a leading 0 may parse as octal; 2^63 overflows), so the launcher
# must refuse them up front with a message, not start a box that never reports ready.
@test "hardcap validate: a leading-zero or over-long cap dies on both knobs" {
  _run_validate_caps "0100000000"; assert_failure; assert_output --partial "without leading zeros"
  _run_validate_caps "" "010";     assert_failure; assert_output --partial "SLUICE_ALLOW_IPS_MAX_BYTES"
  _run_validate_caps "99999999999999999999"; assert_failure; assert_output --partial "too large"
}

# The firewall's own check (core/init-firewall.sh) is independent of the launcher: a malformed cap that
# reaches the box must stop the boot, never silently become "no cap". The guard is lifted from the
# real script and run with each shape.
_fw_cap() {
  local t="$BATS_TEST_TMPDIR/fwcap.sh"
  { echo 'set -euo pipefail'; sed -n '/^_cap_or_die() {/,/^}/p' "${SLUICE_BIN%/bin/sluice}/core/init-firewall.sh"
    echo '_cap_or_die SLUICE_EGRESS_HARD_CAP_BYTES "$1"; echo BOOTS'; } > "$t"
  run bash "$t" "$1"
}
@test "firewall cap guard: malformed caps stop the boot; a valid or unset cap boots" {
  _fw_cap "lots";       assert_failure; refute_output --partial BOOTS
  _fw_cap "0100";       assert_failure; refute_output --partial BOOTS
  _fw_cap "99999999999999999999"; assert_failure
  _fw_cap "1048576";    assert_success; assert_output --partial BOOTS
  _fw_cap "";           assert_success; assert_output --partial BOOTS
}

# --- policy: max-hard-cap-bytes N (source policy_evaluate; stub _policy_raw) -----------------------
@test "policy max-hard-cap-bytes: refuses a box that sets no hard cap" {
  POLICY_BODY="max-hard-cap-bytes 1048576"; _policy_raw() { printf '%s\n' "$POLICY_BODY"; }
  SLUICE_ALLOW_DOMAINS=""; SLUICE_ALLOW_IPS=""; unset SLUICE_EGRESS_HARD_CAP_BYTES
  policy_evaluate
  [[ "$_PEVAL_REFUSALS" == *"SLUICE_EGRESS_HARD_CAP_BYTES"* ]]
}
@test "policy max-hard-cap-bytes: refuses a cap above the ceiling" {
  POLICY_BODY="max-hard-cap-bytes 1048576"; _policy_raw() { printf '%s\n' "$POLICY_BODY"; }
  SLUICE_ALLOW_DOMAINS=""; SLUICE_ALLOW_IPS=""; SLUICE_EGRESS_HARD_CAP_BYTES=4194304
  policy_evaluate
  [[ "$_PEVAL_REFUSALS" == *"caps SLUICE_EGRESS_HARD_CAP_BYTES"* ]]
}
@test "policy max-hard-cap-bytes: a cap within the ceiling adds no refusal" {
  POLICY_BODY="max-hard-cap-bytes 4194304"; _policy_raw() { printf '%s\n' "$POLICY_BODY"; }
  SLUICE_ALLOW_DOMAINS=""; SLUICE_ALLOW_IPS=""; SLUICE_EGRESS_HARD_CAP_BYTES=2097152
  policy_evaluate
  [[ "$_PEVAL_REFUSALS" != *"HARD_CAP"* ]]
}
