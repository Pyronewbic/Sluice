# AGENT hero demo (README hero): drop a coding agent into a locked box and watch it stay caged.
# REAL commands. `sluice agent` lists the real presets (claude row reads its live host auth status);
# `sluice run cat .env` prints NOTHING (SLUICE_MASK=".env*" shadows the seeded secret); `sluice
# egress` shows the ledger - api.anthropic.com reached (allowed), pypi.org blocked (off-allowlist).
# The egress rows come from a deterministic off-camera warm-up run (pypi/anthropic), so the ledger
# is real and survives the intervening cat .env beat.
#
# The setup exports SLUICE_LAUNDERING_OK=1: api.anthropic.com is a real launderer, so the (correct)
# session-start warning fires every run and would clutter each on-camera beat. This demo is about the
# cage, not that caveat - which README + THREAT_MODEL cover prominently - so acknowledge it off camera.
#
# Reproduce (from the repo root; .demos/ is gitignored recording scratch):
#   d=.demos/agent; rm -rf "$d"; mkdir -p "$d" .demos/render
#   cp assets/demos/agent-demo.config.sh "$d/sluice.config.sh"
#   ( cd "$d" && echo 'OPENAI_API_KEY=sk-live-do-not-commit' > .env )
#   printf 'export PATH="$PWD/bin:$PATH"\nexport SLUICE_NO_BANNER=1 SLUICE_NO_UPDATE_CHECK=1 DOCKER_CLI_HINTS=false ANTHROPIC_API_KEY=sk-demo SLUICE_LAUNDERING_OK=1\nexport PS1="$ "\ncd .demos/agent\n' > .demos/agent-setup.sh
#   export PATH="$PWD/bin:$PATH" SLUICE_NO_BANNER=1 ANTHROPIC_API_KEY=sk-demo SLUICE_LAUNDERING_OK=1
#   ( cd "$d" && SLUICE_YES=1 sluice run true )                                   # build + warm
#   ( cd "$d" && SLUICE_YES=1 sluice run sh -c 'curl -s -m6 -o /dev/null https://pypi.org; curl -s -m6 -o /dev/null https://api.anthropic.com; true' )  # real reached/blocked rows
#   vhs assets/demos/agent-demo.tape                                             # writes .demos/render/agent-demo.gif
#   gifsicle -O3 --colors 128 .demos/render/agent-demo.gif -o assets/agent-demo.gif

Output ".demos/render/agent-demo.gif"
Set Shell "bash"
Set FontSize 18
Set Width 1200
Set Height 580
Set Padding 28
Set Theme "Dracula"
Set TypingSpeed 0ms
# Frame 0 is the poster frame every static embed shows (LinkedIn, a paused README GIF).
# Start on the payoff, not a bare prompt - beat 3: the egress receipt, api.anthropic.com green / pypi.org red.
Set LoopOffset 80%

Hide
Type "source .demos/agent-setup.sh; clear"
Enter
Sleep 1000ms
Show

# 1. list the real coding-agent presets - claude row reads live host auth (green "(set)").
Sleep 600ms
Type "sluice agent"
Sleep 700ms
Enter
Sleep 4000ms

# 2. the agent can't read the seeded secret: SLUICE_MASK=".env*" shadows it (empty, 0 bytes).
Type "sluice run cat .env"
Sleep 700ms
Enter
Sleep 1500ms
Type "sluice run wc -c .env"
Sleep 700ms
Enter
Sleep 3000ms

# 3. the egress ledger: api.anthropic.com reached (allowed) green, pypi.org blocked (off-allowlist) red.
Type "sluice egress"
Sleep 700ms
Enter
Sleep 4000ms
Sleep 1000ms
