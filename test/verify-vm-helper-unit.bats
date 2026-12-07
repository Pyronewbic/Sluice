#!/usr/bin/env bats
# sluice-vm.sh `test` (unit; no cloud). gcloud is stubbed: `compute ssh --command X` runs X locally with
# the tar stream on stdin, so the real sync + remote loop execute against a throwaway HOME. The gate
# must exit non-zero when any make target fails, or a red Linux run reads as green.
load test_helper/common

setup() {
  T="$BATS_TEST_TMPDIR"; mkdir -p "$T/bin" "$T/home" "$T/repo"
  cat > "$T/bin/gcloud" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  *"instances describe"*) echo RUNNING ;;
  *"compute ssh"*) while [ $# -gt 0 ]; do [ "$1" = --command ] && exec bash -c "$2"; shift; done; exit 99 ;;
  *) exit 98 ;;
esac
STUB
  chmod +x "$T/bin/gcloud"
  printf 'good:\n\t@echo good-ran\nbad:\n\t@echo bad-ran; false\n' > "$T/repo/Makefile"
}

_vm() { PATH="$T/bin:$PATH" HOME="$T/home" SLUICE_VM_PROJECT=p SLUICE_LOCAL="$T/repo" run "$ROOT/sluice-vm.sh" test "$@"; }

@test "vm: test exits 0 and says so when every target passes" {
  _vm good
  assert_success
  assert_output --partial "good-ran"
  assert_output --partial "all targets passed"
}

@test "vm: test exits non-zero and names the failure when one target fails, even if a later one passes" {
  _vm bad good
  assert_failure
  assert_output --partial "bad-ran"
  assert_output --partial "good-ran"
  assert_output --partial "FAILED: bad"
}
