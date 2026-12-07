#!/usr/bin/env bats
# _squid_log ceiling (unit; no engine). The workload controls how much it writes to squid's access log
# (every denied request is a line), and the host parses what _squid_log returns several times per
# receipt. Both read paths - box-level and the run-scoped offset read - must stay under the cap. The
# in-box exec is stubbed to run the same shell command against a local file.
load test_helper/common

setup() {
  local src; src="$(cd "$BATS_TEST_DIRNAME/.." && pwd)/src"
  # shellcheck disable=SC1090
  source "$src/00-prelude.sh"; source "$src/10-egress-helpers.sh"
  LOGF="$BATS_TEST_TMPDIR/access.log"
  awk 'BEGIN{for(i=0;i<5000;i++) printf "1.0 10.0.0.2 NONE_NONE/503 CONNECT - ssl_sni=spam%d.example.com tx=1 rx=0\n", i}' > "$LOGF"
  _root_exec() { shift; local c="$3"; sh -c "${c//\/var\/log\/squid\/access.log/$LOGF}"; }
  container=sluice-t; _SQUID_LOG_CAP=4096
}

@test "squid-log: the run-scoped (offset) read is capped like the box-level read" {
  [ "$(wc -c < "$LOGF")" -gt 100000 ]     # precondition: the log really is far over the cap
  _RCPT_OFFSET=10 run _squid_log
  assert_success
  [ "${#output}" -le 4096 ]
  assert_output --partial "spam4999.example.com"   # the newest records survive the cap
}

@test "squid-log: the box-level read is capped (control: the pre-existing path)" {
  unset _RCPT_OFFSET
  run _squid_log
  [ "${#output}" -le 4096 ]
  assert_output --partial "spam4999.example.com"
}

# The CI byte gate (sluice egress with SLUICE_EGRESS_MAX_BYTES / _HOST_BUDGETS) must not total a capped
# slice: spam would push a big upload out of view and the gate would pass. Over the cap it fails closed.
_gate_setup() {
  local src; src="$(cd "$BATS_TEST_DIRNAME/.." && pwd)/src"
  # shellcheck disable=SC1090
  source "$src/20-lock-sbom-scan.sh"
  running() { return 0; }
  _audit_readable() { return 0; }
}

@test "squid-log: the egress byte gate fails closed when the log exceeds the read cap" {
  _gate_setup
  SLUICE_EGRESS_MAX_BYTES=1000000 run cmd_egress --json
  [ "$status" -eq 2 ]
  assert_output --partial '"reason":"log-over-cap"'
  SLUICE_EGRESS_HOST_BUDGETS="a.example.com=1000" run cmd_egress --json
  [ "$status" -eq 2 ]
}

@test "squid-log: without a byte gate, or under the cap, egress reports normally (controls)" {
  _gate_setup
  run cmd_egress --json
  refute_output --partial "log-over-cap"
  _SQUID_LOG_CAP=100000000
  SLUICE_EGRESS_MAX_BYTES=1000000 run cmd_egress --json
  refute_output --partial "log-over-cap"
  assert_output --partial '"schema":"sluice.egress/v1"'
}

@test "squid-log: an unreadable log size counts as over the cap (unknown never passes)" {
  _root_exec() { return 1; }
  run _squid_log_over_cap
  assert_success
}
