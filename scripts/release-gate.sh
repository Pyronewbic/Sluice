#!/usr/bin/env bash
# Refuse to publish a release unless the tag is on the default branch, the launcher's baked version
# (what a tarball / Homebrew install reports) equals the tag, and bin/sluice matches src/.
# Usage: release-gate.sh <tag> [<branch-ref>]   (default branch ref: origin/main)
set -euo pipefail
tag="${1:?usage: release-gate.sh <tag> [<branch-ref>]}"; branch="${2:-origin/main}"
git rev-parse -q --verify "refs/tags/$tag^{commit}" >/dev/null || { echo "release-gate: no tag $tag" >&2; exit 1; }
git merge-base --is-ancestor "$tag" "$branch" || { echo "release-gate: $tag is not on $branch - refusing to release unreviewed code" >&2; exit 1; }
have="$(git show "$tag:src/00-prelude.sh" | sed -n 's/^SLUICE_VERSION="\([^"]*\)".*/\1/p')"
[ "$have" = "${tag#v}" ] || { echo "release-gate: src/00-prelude.sh at $tag says SLUICE_VERSION=${have:-?}, tag is $tag" >&2; exit 1; }
tmp="$(mktemp)"; trap 'rm -f "$tmp"' EXIT
for f in $(git ls-tree --name-only "$tag" src/ | grep '\.sh$' | LC_ALL=C sort); do git show "$tag:$f"; done > "$tmp"
git show "$tag:bin/sluice" | cmp -s - "$tmp" || { echo "release-gate: bin/sluice at $tag is out of sync with src/" >&2; exit 1; }
echo "release-gate: $tag ok (on $branch, version ${tag#v}, bin/sluice in sync)"
