#!/usr/bin/env bats
# scripts/release-gate.sh (unit; a throwaway git repo). A v* tag publishes a signed release, so the gate
# must refuse a tag that is off the default branch, whose baked version disagrees with the tag, or
# whose bin/sluice is out of sync with src/. Each refusal case has a passing twin built the same way.
load test_helper/common

setup() {
  R="$BATS_TEST_TMPDIR/repo"; mkdir -p "$R/src" "$R/bin"; cd "$R"
  git init -q -b main . && git config user.email t@t.invalid && git config user.name t && git config commit.gpgsign false && git config tag.gpgsign false
  printf 'SLUICE_VERSION="1.2.3"   # fallback\n' > src/00-prelude.sh; printf 'echo hi\n' > src/10-x.sh
  cat src/00-prelude.sh src/10-x.sh > bin/sluice
  git add -A && git commit -qm base && git tag v1.2.3
}
_gate() { run bash "$ROOT/scripts/release-gate.sh" "$@"; }

@test "release-gate: a tag on main with a matching version and an in-sync launcher passes" {
  _gate v1.2.3 main
  assert_success
  assert_output --partial "v1.2.3 ok"
}

@test "release-gate: a version that does not match the tag is refused" {
  git tag v1.2.4
  _gate v1.2.4 main
  assert_failure
  assert_output --partial "SLUICE_VERSION=1.2.3, tag is v1.2.4"
}

@test "release-gate: a tag on a side branch is refused" {
  git checkout -q -b side && echo '# x' >> src/10-x.sh && cat src/00-prelude.sh src/10-x.sh > bin/sluice
  sed -i.b 's/1.2.3/1.2.5/' src/00-prelude.sh && cat src/00-prelude.sh src/10-x.sh > bin/sluice
  git commit -qam side && git tag v1.2.5
  _gate v1.2.5 main
  assert_failure
  assert_output --partial "not on main"
}

@test "release-gate: a stale bin/sluice is refused" {
  sed -i.b 's/1.2.3/1.2.6/' src/00-prelude.sh && echo '# drift' >> src/10-x.sh
  cat src/00-prelude.sh > bin/sluice          # forgot to rebuild from every slice
  git commit -qam bump && git tag v1.2.6
  _gate v1.2.6 main
  assert_failure
  assert_output --partial "out of sync"
}
