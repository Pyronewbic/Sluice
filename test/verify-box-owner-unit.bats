#!/usr/bin/env bats
# Box-name collision guard (unit; engine stubbed). Two projects whose directories share a basename map to
# one box name, so project B must not build over, exec into, or remove project A's box while A still
# exists. The stub engine answers `image inspect` with the owner label; the real box_owner_guard runs.
load test_helper/common

setup() {
  local src; src="$(cd "$BATS_TEST_DIRNAME/.." && pwd)/src"
  # shellcheck disable=SC1090
  source "$src/00-prelude.sh"; source "$src/10-egress-helpers.sh"; source "$src/70-build-run.sh"
  T="$BATS_TEST_TMPDIR"; mkdir -p "$T/a/app" "$T/b/app"
  touch "$T/a/app/sluice.config.sh" "$T/b/app/sluice.config.sh"
  ENGINE=fake; tag=sluice-app; PROJECT_DIR="$T/b/app"; OWNER="$T/a/app"
}
fake() { [ "$1 $2" = "image inspect" ] || return 99; [ -n "$OWNER" ] || return 1; printf '%s\n' "$OWNER"; }

@test "box-owner: another live project's box is refused with a SLUICE_NAME hint" {
  run box_owner_guard
  assert_failure
  assert_output --partial "belongs to"
  assert_output --partial "SLUICE_NAME"
}

@test "box-owner: this project's own box passes (positive control)" {
  OWNER="$PROJECT_DIR"
  run box_owner_guard
  assert_success
}

@test "box-owner: the same project reached through a symlink is not a clash" {
  ln -s "$T/b" "$T/b-link"
  OWNER="$T/b-link/app"
  run box_owner_guard
  assert_success
}

@test "box-owner: an owner that moved or was deleted hands the name over" {
  rm "$T/a/app/sluice.config.sh"
  run box_owner_guard
  assert_success
}

@test "box-owner: no image yet means nothing to guard" {
  OWNER=""
  run box_owner_guard
  assert_success
}
