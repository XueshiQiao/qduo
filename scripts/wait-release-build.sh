#!/usr/bin/env bash
#
# Wait for a release build on GitHub, and start it again by itself whenever
# GitHub had no Mac to give it.
#
# Since December 2026 GitHub is short of Macs: a build waits 15 minutes, then
# fails with "The job was not acquired by Runner of type hosted" before a single
# step has run. Nothing is wrong with the code and nothing was published, so the
# answer is always the same: run it again, at once.
#
# A build that failed in one of its steps is NOT started again: that one needs
# someone to look at it. Its failed steps are printed.
#
# Usage: scripts/wait-release-build.sh <version>      e.g. 26.12.42
# Exit:  0  the build succeeded
#        1  it failed in a step, or was cancelled by someone
#        2  still no Mac after MAX_ATTEMPTS attempts, or GitHub cannot be reached
set -euo pipefail

VERSION="${1:?usage: scripts/wait-release-build.sh <version>}"
TAG="v${VERSION#v}"
REPO="${REPO:-XueshiQiao/qduo}"
MAX_ATTEMPTS="${MAX_ATTEMPTS:-40}"     # attempts of the run in total, about 10 hours of waiting
POLL_SECONDS="${POLL_SECONDS:-20}"
MAX_ERRORS=30                          # GitHub not answering, times in a row

say() { echo "$(date '+%H:%M:%S') $*"; }

RUN=""
for _ in $(seq 1 15); do               # the run shows up a few seconds after the tag is pushed
  RUN=$(gh run list --repo "$REPO" --workflow build.yml --limit 20 --json databaseId,headBranch \
    --jq "[.[] | select(.headBranch==\"$TAG\")][0].databaseId // empty" 2>/dev/null || true)
  [ -n "$RUN" ] && break
  sleep "$POLL_SECONDS"
done
[ -n "$RUN" ] || { say "no build found for $TAG"; exit 2; }
say "$TAG is run $RUN"

handled=0      # the attempt already dealt with: right after a rerun GitHub can still report it
errors=0
while :; do
  if ! line=$(gh run view "$RUN" --repo "$REPO" --json status,conclusion,attempt \
      --jq '"\(.attempt) \(.status) \(.conclusion // "")"' 2>/dev/null); then
    errors=$((errors + 1))
    [ "$errors" -lt "$MAX_ERRORS" ] || { say "GitHub has not answered $MAX_ERRORS times in a row"; exit 2; }
    sleep "$POLL_SECONDS"; continue
  fi
  read -r attempt status conclusion <<<"$line"
  if [ "$status" != completed ] || [ "$attempt" -le "$handled" ]; then
    errors=0; sleep "$POLL_SECONDS"; continue
  fi
  if [ "$conclusion" = success ]; then
    say "attempt $attempt succeeded"
    exit 0
  fi

  # Why it failed, in GitHub's own words, from the job that did not succeed.
  if ! jobs=$(gh api "repos/$REPO/actions/runs/$RUN/jobs" \
        --jq '.jobs[] | select(.conclusion != "success" and .conclusion != "skipped") | .id' 2>/dev/null) \
     || ! notes=$(for job in $jobs; do
          gh api "repos/$REPO/check-runs/$job/annotations" --jq '.[].message' || exit 1
        done 2>/dev/null); then
    errors=$((errors + 1))
    [ "$errors" -lt "$MAX_ERRORS" ] || { say "attempt $attempt failed, and GitHub does not say why"; exit 2; }
    sleep "$POLL_SECONDS"; continue
  fi

  if ! grep -q "not acquired by Runner" <<<"$notes"; then
    say "attempt $attempt: $conclusion — not for lack of a machine, so it is not started again:"
    gh run view "$RUN" --repo "$REPO" --json jobs \
      --jq '.jobs[].steps[]? | select(.conclusion=="failure") | "  step: " + .name' || true
    sed 's/^/  /' <<<"$notes"
    exit 1
  fi
  if [ "$attempt" -ge "$MAX_ATTEMPTS" ]; then
    say "attempt $attempt got no machine either — giving up after $MAX_ATTEMPTS"
    exit 2
  fi
  if gh run rerun "$RUN" --repo "$REPO" --failed >/dev/null 2>&1; then
    say "attempt $attempt got no machine — started again"
    handled=$attempt; errors=0
  else
    errors=$((errors + 1))
    [ "$errors" -lt "$MAX_ERRORS" ] || { say "could not start the build again"; exit 2; }
  fi
  sleep "$POLL_SECONDS"
done
