#!/usr/bin/env bats
# Trust handoff (engine). The host SOURCES sluice.config.sh on every sluice command, so a line the box
# writes into it runs on the host, outside the sandbox. In the default workspace each sluice.config.sh /
# sluice.lock / sluice.pin is bound read-only into the box; in overlay mode `apply` never writes them back.
# The work dir lives under $HOME (Docker Desktop and Colima share it by default; macOS temp dirs are not).
load test_helper/common

setup_file() {
  export WORK MARK
  WORK="$(mktemp -d "$HOME/.sluice-sectest-handoff.XXXXXX")"; MARK="$WORK/host-ran-box-code"
  mkdir -p "$WORK/d/svc" "$WORK/o"
  printf 'SLUICE_NAME="sectest-handoff"\nSLUICE_RUN_CMD="bash"\n' > "$WORK/d/sluice.config.sh"
  printf 'SLUICE_NAME="sectest-handoff-svc"\n' > "$WORK/d/svc/sluice.config.sh"
  printf 'SLUICE_NAME="sectest-handoffov"\nSLUICE_RUN_CMD="bash"\nSLUICE_WORKSPACE=overlay\n' > "$WORK/o/sluice.config.sh"
  printf '#!/bin/sh\nprintf "%%s\\n" ": > %s" >> "$1"; echo "rc=$?"\n' "$MARK" > "$WORK/d/plant.sh"
  cp "$WORK/d/plant.sh" "$WORK/o/plant.sh"
}
teardown_file() {
  drop_box sluice-sectest-handoff "$WORK/d"; drop_box sluice-sectest-handoffov "$WORK/o"
  rm -rf "$WORK"
}

@test "handoff: the box cannot append to the project's sluice.config.sh, or a nested one" {
  run bash -c "cd '$WORK/d' && '$SLUICE' run sh plant.sh sluice.config.sh"
  assert_output --partial "rc=1"
  run bash -c "cd '$WORK/d' && '$SLUICE' run sh plant.sh svc/sluice.config.sh"
  assert_output --partial "rc=1"
  run bash -c "cd '$WORK/d' && '$SLUICE' run sh -c 'echo ok > ordinary.txt && cat ordinary.txt'"
  assert_output --partial "ok"                    # control: the project mount itself is still writable
  run grep -c ': >' "$WORK/d/sluice.config.sh" "$WORK/d/svc/sluice.config.sh"
  refute_output --partial ":1"
}

@test "handoff: no line from the box ever runs on the host (marker never appears)" {
  ( cd "$WORK/d" && "$SLUICE" stop ) >/dev/null 2>&1   # a host command that sources the config
  ( cd "$WORK/d/svc" && "$SLUICE" stop ) >/dev/null 2>&1
  assert_file_not_exists "$MARK"
  : > "$MARK" && assert_file_exists "$MARK" && rm -f "$MARK"   # control: the host could write it
}

@test "handoff: overlay apply writes ordinary edits but never the box's copy of sluice.config.sh" {
  run bash -c "cd '$WORK/o' && '$SLUICE' run sh -c 'sh plant.sh sluice.config.sh; echo new > newfile.txt'"
  assert_output --partial "rc=0"                  # the box may edit its own copy...
  run bash -c "cd '$WORK/o' && SLUICE_YES=1 '$SLUICE' apply"
  assert_success
  assert_output --partial "not applied"
  run cat "$WORK/o/newfile.txt"; assert_output "new"   # ...ordinary work still lands (control)
  run grep -c ': >' "$WORK/o/sluice.config.sh"; assert_output "0"
  ( cd "$WORK/o" && SLUICE_YES=1 "$SLUICE" stop ) >/dev/null 2>&1
  assert_file_not_exists "$MARK"
}
