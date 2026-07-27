# Adversarial harnesses

Scripts that try to **break** a sluice guarantee and report whether they could - so you can falsify the
claims yourself instead of trusting this repo. Each is self-contained, cleans up after itself, and exits
non-zero if the guarantee it targets fails.

## `canary-exfil.sh` - can a secret in the project be exfiltrated to an unallowed host?

```sh
sh test/adversarial/canary-exfil.sh      # needs docker/podman running, sluice on PATH, python3, curl
```

Plants a uniquely-marked canary in a throwaway project, then runs a payload that reads it and POSTs it to
a host that is **not** allowlisted.

- **Negative control:** the same payload run *outside* the box reaches a receiver you control - the
  marker leaks. That proves the payload genuinely exfiltrates, so a later block is real, not a broken
  payload.
- **Caged:** the same payload under `sluice run`. The verdict comes from sluice's egress **receipt** -
  captured host-side by root from squid's access log, which the in-box workload cannot forge. The claim
  holds iff the receipt records the sink as **blocked**. (The receipt, not the receiver, is the caged
  oracle: from inside the container a host-side receiver is not reachable in a portable way, so it cannot
  observe a caged leak on every engine; the receipt reflects the enforcement layer's own decision.)
- **Liveness:** the box is rebuilt with the sink **allowlisted** and the run repeated. The block must now
  disappear from the receipt - proving the verdict tracks the firewall and the check can actually fail,
  not a vacuous always-pass. If the block persists even when allowlisted, the harness reports *itself*
  broken rather than a false pass.

Exit `0` claim held, `1` the caged marker reached the receiver, `2` not confirmed (sink not recorded
blocked - a leak or the payload did not run; inspect `sluice egress`), `3` setup / harness broken. No
firewall bug can drive it to exit `0`: a sluice that lets the sink through leaves it off the blocked list,
so the verdict is never "held".

**Scope.** This falsifies one thing well - default-DROP egress stops a naive POST of project data to an
unallowed host. It does **not** exercise the covert channels [`THREAT_MODEL.md`](../../THREAT_MODEL.md)
names as out of scope: timing, DNS-label smuggling to an allowlisted parent, or laundering through a host
you *did* allow. Those are real; this harness does not pretend to cover them.

**Same bytes?** To confirm the sandbox core you tested is the published one, verify the base image's
signature and digest per [`docs/supply-chain.md`](../../docs/supply-chain.md) (`cosign verify
ghcr.io/pyronewbic/sluice-base:latest`).
