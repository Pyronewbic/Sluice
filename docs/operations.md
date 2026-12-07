# Inspecting and auditing your boxes

sluice is multi-box: every project (and every `git worktree`) gets its own sandbox. These commands
inspect the fleet, audit what each box reached, and clean up. The full verb list is in the
[README](../README.md#use) (`sluice help` prints it); this page is the operator's reference for the
fleet view, the egress audit trail, and lifecycle. For *what the egress receipt attests* (and what it
does not), see [THREAT_MODEL.md](../THREAT_MODEL.md#egress-receipts-what-they-attest-and-dont).

## The fleet: `sluice ls`

`sluice ls` lists every box on the machine with its posture - status, stack, live allowlist size (read
from the config, so a `sluice learn` edit is reflected without a rebuild; falls back to the baked label
only when the project dir is gone), published
ports, supply-chain lock state, and project path - and marks the box you are in with `*`.

Filters and forms (combinable):

- `--running` - only the boxes that are up (the rest are stopped/built but still listed without it).
- `--orphans` - boxes whose project config is gone (left behind by a deleted/moved repo); `sluice prune --orphans` removes them.
- `--stack <name>` - only boxes of one detected stack (`node`, `python`, ...).
- `--egress` - add a per-box count of hosts the firewall blocked (it reads each running box's proxy log).
- `--json` - machine-readable, for scripting a dashboard.

`sluice -b <name> <command>` runs any inspect/lifecycle command against a box **by name, from anywhere** -
no need to `cd` into its project. `sluice -b sluice-api egress`, `sluice -b sluice-api doctor`, etc.

## The egress audit trail

Every run ends with an **egress receipt** - the hosts it reached vs. the ones the firewall blocked, with
byte counts - and appends one record to a host-side, append-only, **hash-chained** log
(`egress-log.jsonl` in the state dir). The sandboxed workload (uid 1000) can write neither the proxy log
nor that store, so it cannot forge or erase an entry (the integrity boundary is detailed in the
[threat model](../THREAT_MODEL.md#egress-receipts-what-they-attest-and-dont)).

```bash
sluice egress             # this box: per-host reached vs. blocked + bytes (--json to script it)
sluice egress --verify    # walk the hash chain; non-zero on any edit, reorder, or deletion
sluice egress --export    # emit the append-only JSONL log (one record per run) for a SIEM or CI
sluice egress --head      # print that chain's head hash, to pin somewhere this host can't reach
```

`--verify` is the tamper check: each record's `self` hash must recompute and its `prev` must link to the
previous record's `self` (genesis is 64 zeros), so altering, reordering, or dropping a past record is
detectable. `--export` ships the raw chain into a store the producing box can't reach (your SIEM) - that
is what turns tamper-*evident* into non-repudiation.

### Pinning the head: `--head`

`--verify` alone has a known ceiling, stated in the [threat model](../THREAT_MODEL.md#egress-receipts-what-they-attest-and-dont):
it detects an edit *within* a chain, but a host with write access to the log can rebuild the **whole**
chain consistently, and the rebuilt chain verifies. The same holds for dropping the newest records or
deleting the log outright: a missing log verifies as an empty chain (`"reason":"no-log"` in the JSON).
What none of those can do is reproduce a head you already published somewhere else.

`--head` prints the current head - the last record's `self` - so you can pin it:

```bash
sluice egress --head > .sluice-head        # commit it, or ship it to CI artifacts / your SIEM
sluice egress --head --json                # {"schema":"sluice.egress-head/v1","head":"...","records":N,...}
```

The head goes to **stdout alone** (commentary to stderr), so the redirect above captures a bare hash.
Later, re-running `--head` and comparing against the pinned value detects a wholesale rebuild that
`--verify` would pass. An empty chain pins the genesis value (64 zeros), which is itself meaningful - it
later proves the chain started where you saw it start.

`--head` **fails closed**: if the chain does not verify it prints *no* head and exits non-zero, because
pinning the head of an already-broken chain would launder a tampered log into a trusted-looking pin.
Like `--all`, it is a pure host-side file read, so it needs **no container engine** and runs in CI with
no daemon.

### Sizing a byte cap from your own data: `--profile`

`SLUICE_EGRESS_MAX_BYTES` ships empty, and a number picked without evidence is either so loose it never
fires or so tight it fails honest runs. `--profile` reports what this box actually moved:

```bash
sluice egress --profile              # last 20 runs: per-run total/max/median, per-host cumulative
sluice egress --profile --runs 100   # widen the window
sluice egress --profile --json       # {"schema":"sluice.egress-profile/v1", per_run:{...}, hosts:[...]}
```

```
sluice-blog egress profile   13 run(s), 2026-07-10T09:12:04Z .. 2026-07-24T11:40:22Z
  per run   total 56.6 MB   max 45.8 MB   median 918.0 KB   mean 4.4 MB
  per host, CUMULATIVE across those runs (a per-run cap never sees this column)
    registry.npmjs.org     56.1 MB cumulative   13/13 runs, max run 45.8 MB
    drip.example.com      507.8 KB cumulative   13/13 runs, max run 39.1 KB
  suggested SLUICE_EGRESS_MAX_BYTES=96080000 (91.6 MB, 2x the largest observed run)
```

The **cumulative** column is the part no cap gives you. Every byte budget sluice has is per-run or
per-boot, so a host moving a little on every run stays under any cap you would tolerate while its total
grows without bound. Sorting by cumulative bytes puts that host at the top even when its per-run number
looks unremarkable - the `runs` fraction (`13/13`) is the tell: something present in *every* run.

Reading it is a review step, not a gate; sluice does not decide that a persistent host is malicious.
`--profile` is advisory and never changes exit status. It reads the audit log host-side (no engine), and
warns on stderr if that log does not verify - integrity is still `--verify`'s job.

### Fleet-wide audit: `--all`

`--verify` and `--export` both take `--all` to span **every** box on the machine in one pass:

```bash
sluice egress --verify --all          # walk every box's chain; non-zero if ANY is broken/unreadable
sluice egress --verify --all --json   # {"schema":"sluice.fleet-verify/v1", boxes:[{box,verified,reason,...}]}
sluice egress --export --all           # concatenate every box's JSONL, slug-sorted (each record carries .box)
```

The `--all` paths are **pure host-side file reads** - no container engine, no per-project config - so they
run with the daemon down and cover **orphaned** boxes (a chain outlives its box). Because no config is
sourced, `--all` is chain-integrity only: per-box egress knobs (host budgets, byte caps) do not apply to
it, and `-b <box>` is rejected for `--all` (it spans every box by definition). An unreadable log reports
`verified:false, reason:"unreadable"` - never a silent pass.

## Machine-readable contracts

Every JSON surface carries a `schema` id so a consumer (a dashboard, a CI gate, the future control plane)
can key on it. The compatibility rule: fields are only **added** within a `/v1`; a removal or rename bumps
the suffix. So a `/v1` consumer keeps working as sluice grows.

| Schema | Emitted by | Notes |
|---|---|---|
| `sluice.version/v1` | `version --json` | version, engine, os, install |
| `sluice.doctor/v1` | `doctor --json` | single-box posture |
| `sluice.box/v1` | each `ls --json` element | adds `confighash`, `state_dir`, and `last_receipt` (a verbatim embed of the box's latest egress receipt - a fleet↔audit join; its integrity is attested by `egress --verify`, not by `ls`) |
| `sluice.egress/v1` | `egress --json`, each receipt record | per-host reached/blocked + bytes; always-on `fw_dropped {packets,bytes}` + `denied_ip_requests` (raw-IP / non-HTTP drops the proxy log can't see); `budget`/`over_budget` per host when `SLUICE_EGRESS_HOST_BUDGETS` is set; `high_volume` per host, on its bytes vs [`SLUICE_EGRESS_FLAG_BYTES`](configuration.md); `allow_ips[]` when `SLUICE_ALLOW_IPS` is set; `dns` volume/tunnel fields when `SLUICE_DNS_AUDIT=1` |
| `sluice.egress-verify/v1` | `egress --verify --json` | one box's chain result |
| `sluice.egress-head/v1` | `egress --head --json` | the chain head to pin externally; `head` is null (and `verified` false) whenever the chain does not walk clean |
| `sluice.egress-profile/v1` | `egress --profile --json` | observed volume over the last N runs: `per_run` total/max/median/mean, plus `hosts[]` with cumulative `bytes`, the `runs` each appeared in, and `max_run_bytes` |
| `sluice.fleet-verify/v1` | `egress --verify --all --json` | every box's chain result |

Every field is additive within its `/v1`; this table is the single registry.

### Gating egress volume in CI

`sluice egress` (and its `SLUICE_EGRESS_MAX_BYTES` gate) is **boot-scoped** - it reports the whole life
of the box, not just the last run; the at-exit receipt is **run-scoped**, so the two can differ.

`SLUICE_EGRESS_MAX_BYTES` caps how much a run may send to the hosts it reached (the exfil-relevant
upload volume). Over the cap, `sluice egress` **exits non-zero**, so it gates a pipeline:

```bash
SLUICE_EGRESS_MAX_BYTES=5242880 sluice run ./build.sh   # run the workload under a 5 MiB budget
sluice egress                                           # CI step: non-zero if the run went over, or
                                                        # if the in-box audit could not be read (fails closed)
```

Exit `2` means the totals are **unknown**, never zero: the in-box log could not be read, or it outgrew
the 16 MiB read cap (request spam could otherwise push a large upload out of the window). `sluice
rebuild` resets the log.

## Health: `sluice doctor`

`sluice doctor` is the one-screen posture check for a single box - engine, the mounted project dir,
image/lock freshness, the allowlist, and the **in-box hazard warnings** (a secret-looking file the box
can still read, a symlink that resolves outside the mount), ending with the last run's blocked egress and
a `sluice learn` hint. It also runs the run path's own config checks, so a config `sluice` would refuse
never reads "ok". The annotated panel is in the [README](../README.md#what-it-looks-like); `--json`
emits it for monitoring, and `--strict` exits non-zero when anything needs attention (a CI gate).

## Lifecycle

```bash
sluice stop             # remove this project's container (image kept; next run is fast)
sluice rm               # remove the container AND image (and overlay volumes)
sluice prune --orphans  # remove only boxes whose config is gone; bare `prune` removes every sluice box (confirms)
sluice logs             # follow the box's firewall + readiness logs
```
