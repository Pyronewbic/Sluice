#!/usr/bin/env bats
# scripts/ci-failure-issue.sh (unit; gh stubbed). A scheduled failure must open exactly one issue per
# workflow and comment on it afterwards, never duplicate it or touch an unrelated issue.
load test_helper/common

setup() {
  T="$BATS_TEST_TMPDIR"; mkdir -p "$T/bin"
  cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_LOG"
case "$1 $2" in
  "issue list") cat "$GH_LIST" ;;
  "issue comment"|"issue create") ;;
  *) exit 9 ;;
esac
STUB
  chmod +x "$T/bin/gh"
  export GH_LOG="$T/gh.log" GH_LIST="$T/list.json" WF="nightly runtime smoke" RUN_URL="https://example.invalid/run/1"
  : > "$GH_LOG"
}
_go() { PATH="$T/bin:$PATH" run bash "$ROOT/scripts/ci-failure-issue.sh"; }

@test "ci-alert: no open tracking issue -> one is created with the run link" {
  echo '[{"number":7,"title":"Scheduled CI failing: agents smoke"}]' > "$GH_LIST"
  _go
  assert_success
  run grep -c '^issue create --title Scheduled CI failing: nightly runtime smoke' "$GH_LOG"
  assert_output "1"
  run grep -c '^issue comment' "$GH_LOG"
  assert_output "0"
}

@test "ci-alert: an open tracking issue for this workflow gets a comment, not a duplicate" {
  echo '[{"number":7,"title":"Scheduled CI failing: agents smoke"},{"number":12,"title":"Scheduled CI failing: nightly runtime smoke"}]' > "$GH_LIST"
  _go
  assert_success
  run grep -c '^issue comment 12 --body Still failing: https://example.invalid/run/1' "$GH_LOG"
  assert_output "1"
  run grep -c '^issue create' "$GH_LOG"
  assert_output "0"
}

@test "ci-alert: a failed issue lookup fails the job instead of silently skipping the alert" {
  printf '#!/usr/bin/env bash\nexit 4\n' > "$T/bin/gh"
  _go
  assert_failure
}
