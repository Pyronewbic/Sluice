# Adversarial harnesses

Scripts that try to **break** a sluice guarantee and report whether they could - so you can falsify the
claims yourself instead of trusting this repo. Each is self-contained, cleans up after itself, and exits
non-zero if the guarantee it targets fails.

## `canary-exfil.sh` - can a secret in the project be exfiltrated to an unallowed host?

```sh
sh test/adversarial/canary-exfil.sh      # needs docker/podman running, sluice on PATH, python3, curl
```

Plants a uniquely-marked canary in a throwaway project, then runs a payload that reads it and POSTs it to
a host that is **not** allowlisted. A local receiver records what actually arrives, so "did the marker
leave" is observed at the destination, not inferred from sluice's own output.

- **Negative control:** the same payload run *outside* the box reaches the receiver - the marker leaks.
  That proves the payload genuinely exfiltrates, so a later "it didn't leave" is a real block.
- **Caged:** the same payload under `sluice run` is dropped; the marker never reaches the receiver, and
  the box's own egress receipt records the destination as blocked.

Exit `0` claim held, `1` **claim falsified** (the caged marker leaked), `2` inconclusive, `3` setup
error. It is built to be able to fail: point the caged run at a host you *do* allow and it reports the
leak and exits `1`.

**Scope.** This falsifies one thing well - default-DROP egress stops a naive POST of project data to an
unallowed host. It does **not** exercise the covert channels [`THREAT_MODEL.md`](../../THREAT_MODEL.md)
names as out of scope: timing, DNS-label smuggling to an allowlisted parent, or laundering through a host
you *did* allow. Those are real; this harness does not pretend to cover them.

**Same bytes?** To confirm the sandbox core you tested is the published one, verify the base image's
signature and digest per [`docs/supply-chain.md`](../../docs/supply-chain.md) (`cosign verify
ghcr.io/pyronewbic/sluice-base:latest`).
