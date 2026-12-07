#!/usr/bin/env bash
# Open one tracking issue per scheduled workflow when it fails, or comment on the open one, so a red
# nightly is seen without anyone watching the Actions tab. Env: GH_TOKEN (issues: write), GH_REPO, WF, RUN_URL.
set -euo pipefail
: "${WF:?WF (workflow name) is required}" "${RUN_URL:?RUN_URL is required}"
title="Scheduled CI failing: $WF"
list="$(gh issue list --state open --limit 200 --json number,title)"
n="$(printf '%s' "$list" | jq -r --arg t "$title" '[.[] | select(.title == $t) | .number][0] // empty')"
if [ -n "$n" ]; then
  gh issue comment "$n" --body "Still failing: $RUN_URL"
else
  gh issue create --title "$title" --body "The scheduled \`$WF\` run failed: $RUN_URL

Close this once the lane is green again; the next failure opens a new issue."
fi
