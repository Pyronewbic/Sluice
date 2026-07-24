#!/usr/bin/env bats
# The base stage strips every setuid/setgid bit, and the base structure test asserts none remain. But
# SLUICE_EXTRA_PKGS / SLUICE_SETUP_ROOT_CMDS / a pin replay install into the PROJECT stage, AFTER that
# base sweep - so a package carrying setuid-root binaries would ride into the SHIPPED image while every
# base-stage gate stayed green. The project stage mirrors the strip; this proves it with shadow (whose
# chfn/chsh/passwd/gpasswd/chage/expiry are setuid-root on install), the exact escape hatch the docs
# name for re-adding useradd. Needs Docker (engine lane; auto-globbed into SECURITY_BATS).
load test_helper/common

setup_file() {
  make_box setuidstrip ss 'SLUICE_EXTRA_PKGS="shadow"' 'SLUICE_RUN_CMD="true"'
}
teardown_file() { destroy_box setuidstrip ss; }

@test "setuid-strip: box image built with shadow re-added" {
  run "$ENG" image inspect sluice-sectest-setuidstrip
  assert_success
}

# Positive control: without this, a build where shadow silently failed to install would pass the
# no-setuid assertion vacuously (nothing to strip proves nothing about the strip).
@test "setuid-strip: shadow's tools ARE installed in the project image (assertion is not vacuous)" {
  run "$ENG" exec --user root sluice-sectest-setuidstrip sh -c 'command -v useradd'
  assert_success
}

@test "setuid-strip: NO setuid/setgid binary survives the project image (base sweep is mirrored)" {
  # stderr merged into the count so a partial/failed walk fails closed rather than under-counting.
  run "$ENG" exec --user root sluice-sectest-setuidstrip sh -c \
    'find / -xdev -type f \( -perm -4000 -o -perm -2000 \) -print 2>&1 | grep -c . | tr -d " "'
  assert_output "0"
}

# adduser/useradd are PRESENT, not absent - the guarantee is that they are inert for uid 1000.
# Markers not exit codes: `exec --user sluice` failing for any reason would satisfy a bare assert_failure.
@test "setuid-strip: adduser is present in the box but inert for uid 1000" {
  run "$ENG" exec --user sluice sluice-sectest-setuidstrip sh -c \
    'command -v adduser >/dev/null && echo ADDUSER_PRESENT; id -un; adduser -D -H attacker && echo ADDUSER_SUCCEEDED || echo ADDUSER_REFUSED; id attacker >/dev/null 2>&1 && echo USER_CREATED || echo NO_USER'
  assert_output --partial "ADDUSER_PRESENT"    # the binary really is there - absence is NOT the guarantee
  assert_output --partial "sluice"             # ...and we really are uid 1000, not root
  assert_output --partial "ADDUSER_REFUSED"
  assert_output --partial "NO_USER"
  refute_output --partial "ADDUSER_SUCCEEDED"
  refute_output --partial "USER_CREATED"
}

# Control: if this goes red the refusal above proves nothing (a broken adduser also "refuses").
@test "setuid-strip: the same adduser DOES work as root (refusal above is about privilege, not a broken binary)" {
  run "$ENG" exec --user root sluice-sectest-setuidstrip sh -c \
    'adduser -D -H controluser && echo ADDUSER_SUCCEEDED || echo ADDUSER_REFUSED; id controluser >/dev/null 2>&1 && echo USER_CREATED || echo NO_USER'
  assert_output --partial "ADDUSER_SUCCEEDED"
  assert_output --partial "USER_CREATED"
}

# shadow is re-added in this box, so useradd exists here too.
@test "setuid-strip: re-added useradd is inert for uid 1000 too" {
  run "$ENG" exec --user sluice sluice-sectest-setuidstrip sh -c \
    'command -v useradd >/dev/null && echo USERADD_PRESENT; id -un; useradd attacker2 && echo USERADD_SUCCEEDED || echo USERADD_REFUSED; id attacker2 >/dev/null 2>&1 && echo USER_CREATED || echo NO_USER'
  assert_output --partial "USERADD_PRESENT"
  assert_output --partial "sluice"
  assert_output --partial "USERADD_REFUSED"
  assert_output --partial "NO_USER"
  refute_output --partial "USER_CREATED"
}
