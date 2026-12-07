#!/usr/bin/env bats
# Mount-scope guard: the box bind-mounts PROJECT_DIR (the dir of the found sluice.config.sh) read-write,
# so launched from $HOME / / it would mount the whole home tree into the sandbox. The guard runs at
# session start, BEFORE any engine call, so these are fast + Docker-free: SLUICE_ENGINE=false makes the
# (irrelevant) build fail instantly while we assert on the guard's own stderr.
load test_helper/common

setup() { WORK="$(mktemp -d)"; }
teardown() { rm -rf "$WORK"; }

cfg() { printf 'SLUICE_NAME="sectest-home"\nSLUICE_RUN_CMD="true"\n' > "$1/sluice.config.sh"; }

@test "home-guard: refuses when the project dir IS \$HOME" {
  cfg "$WORK"
  run bash -c "cd '$WORK' && HOME='$WORK' SLUICE_ENGINE=false '$SLUICE' run true"
  assert_failure
  assert_output --partial "refusing"
  assert_output --partial "home directory"
}

@test "home-guard: refuses when the project dir is an ANCESTOR of \$HOME" {
  mkdir -p "$WORK/home/user"
  cfg "$WORK"
  run bash -c "cd '$WORK' && HOME='$WORK/home/user' SLUICE_ENGINE=false '$SLUICE' run true"
  assert_failure
  assert_output --partial "refusing"
  assert_output --partial "ancestor"
}

@test "home-guard: SLUICE_ALLOW_HOME=1 overrides the refusal" {
  cfg "$WORK"
  run bash -c "cd '$WORK' && HOME='$WORK' SLUICE_ALLOW_HOME=1 SLUICE_ENGINE=false '$SLUICE' run true"
  refute_output --partial "refusing"
}

@test "home-guard: a normal project subdir under \$HOME is allowed (no refusal)" {
  mkdir -p "$WORK/home/user/proj"
  cfg "$WORK/home/user/proj"
  run bash -c "cd '$WORK/home/user/proj' && HOME='$WORK/home/user' SLUICE_ENGINE=false '$SLUICE' run true"
  refute_output --partial "refusing"
}

# A config scaffolded INTO $HOME is found by find_config from every project below it, so the scaffold
# paths must refuse there - not write the file and leave the run-time guard to refuse afterwards.
@test "home-guard: bare sluice, sluice init and sluice agent never write a config into \$HOME" {
  local how
  for how in "'$SLUICE'" "'$SLUICE' init" "'$SLUICE' agent claude"; do
    run bash -c "cd '$WORK' && HOME='$WORK' SLUICE_ENGINE=false $how </dev/null"
    assert_failure
    assert_output --partial "refusing to write sluice.config.sh"
    assert_file_not_exists "$WORK/sluice.config.sh"
  done
}

@test "home-guard: scaffolding in a project below \$HOME still works (positive control)" {
  mkdir -p "$WORK/proj"
  run bash -c "cd '$WORK/proj' && HOME='$WORK' SLUICE_ENGINE=false '$SLUICE' init </dev/null"
  assert_success
  assert_file_exists "$WORK/proj/sluice.config.sh"
}
