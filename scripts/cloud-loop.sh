#!/usr/bin/env bash
# GitHub Actions entry point: run the check loop (check_every_seconds in config.toml) for up to LOOP_MINUTES,
# saving state.json to the `state` branch when alerts/failures change (and every 15 minutes as a heartbeat).
# The workflow restarts every 30 minutes and cancels the previous run, so checks are near continuous.
set -u
LOOP_MINUTES=${LOOP_MINUTES:-350}
git config user.name "ticketwatch-bot"
git config user.email "ticketwatch-bot@users.noreply.github.com"

save_state() {
  local blob tree parent commit
  blob=$(git hash-object -w state.json) || return
  tree=$(printf '100644 blob %s\tstate.json\n' "$blob" | git mktree)
  parent=$(git rev-parse -q --verify refs/remotes/origin/state || true)
  commit=$(git commit-tree "$tree" ${parent:+-p "$parent"} -m "state $(date -u +%FT%TZ)")
  if git push -q origin "$commit:refs/heads/state"; then
    git update-ref refs/remotes/origin/state "$commit"
  else
    git fetch -q origin state || true   # someone else moved it; retry next time
  fi
}

# `save` mode: called by the Python loop when alerts/failures change (and every 15 minutes).
if [ "${1:-}" = "save" ]; then save_state; exit 0; fi

if python ticketwatch.py finished; then
  echo "All watched dates have passed; stopping without starting another run."
  exit 0
fi
# One long-running loop with one open connection (check_every_seconds in config.toml).
python ticketwatch.py run --minutes "$LOOP_MINUTES" --on-change "bash scripts/cloud-loop.sh save" \
  || echo "run loop exited (exit $?)"
if python ticketwatch.py finished; then exit 0; fi

# Hand over to a fresh run instead of waiting for GitHub's cron, which is often hours late.
# workflow_dispatch is one of the few events GITHUB_TOKEN is allowed to trigger.
if [ -n "${GH_TOKEN:-}" ] && [ -n "${GITHUB_REPOSITORY:-}" ]; then
  save_state
  gh workflow run watch.yml --repo "$GITHUB_REPOSITORY" --ref "${GITHUB_REF_NAME:-main}" \
    && echo "started the next run" || echo "::warning::could not start the next run; cron will restart it"
fi
