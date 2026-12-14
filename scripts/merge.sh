#!/usr/bin/env bash
# slots merge <pr> [--dry-run]: wait for the checks on the exact PR head, then squash-merge that head.
# Without branch protection `gh pr merge --auto` merges at once, before the checks end. This script is the wait.
#   MERGE_CHECK=<name>  wait for this one check run (the gate of the repository). Not set: wait for all checks.
#   MERGE_TIMEOUT=<s>   timeout when waiting for a named check (default 2400 seconds)
#   slots merge selftest
set -euo pipefail
CHECK=${MERGE_CHECK:-}
TIMEOUT=${MERGE_TIMEOUT:-2400}  # seconds

verdict() {  # status conclusion -> wait | merge | stop
  case "$1:$2" in
    completed:success) echo merge;;
    completed:*) echo stop;;
    *) echo wait;;
  esac
}

if [ "${1:-}" = selftest ]; then
  [ "$(verdict completed success)" = merge ] && [ "$(verdict completed failure)" = stop ] \
    && [ "$(verdict completed cancelled)" = stop ] && [ "$(verdict in_progress "")" = wait ] \
    && [ "$(verdict "" "")" = wait ] && echo "slots merge selftest: PASS" && exit 0
  echo "slots merge selftest: FAIL" >&2; exit 1
fi

pr=${1:-}; dry=${2:-}
[[ "$pr" =~ ^[1-9][0-9]*$ ]] && { [ "$#" -eq 1 ] || { [ "$#" -eq 2 ] && [ "$dry" = "--dry-run" ]; }; } || { echo "usage: slots merge <pr-number> [--dry-run]" >&2; exit 2; }
if [ -z "$CHECK" ]; then
  config="$(git rev-parse --show-toplevel)/.agent-slots.conf"
  if [ -f "$config" ]; then CHECK=$(sed -n 's/^MERGE_CHECK=//p' "$config"); fi
fi
head=$(gh pr view "$pr" --json headRefOid --jq .headRefOid)
start=$(date +%s)
while [ -n "$CHECK" ]; do
  # newest run of the check on this head; empty until GitHub creates it
  result=$(gh api "repos/{owner}/{repo}/commits/$head/check-runs?check_name=$CHECK" \
    --jq '[.check_runs[]] | sort_by(.started_at) | last | "\(.status // "") \(.conclusion // "")"' ) || { echo "slots merge: check lookup failed" >&2; exit 1; }
  read -r status conclusion <<< "$result"
  case $(verdict "${status:-}" "${conclusion:-}") in
    merge) break;;
    stop) echo "slots merge: $CHECK is ${conclusion} on ${head:0:8}. Not merged. Read: gh pr checks $pr" >&2; exit 1;;
  esac
  [ $(( $(date +%s) - start )) -lt "$TIMEOUT" ] || { echo "slots merge: $CHECK did not end in ${TIMEOUT}s on ${head:0:8}. Not merged." >&2; exit 1; }
  echo "  waiting: $CHECK is ${status:-not started} on ${head:0:8}"; sleep 20
done
if [ -z "$CHECK" ]; then
  # no gate named: all checks of the PR must pass. Exits non-zero on a failure and when no check exists yet.
  gh pr checks "$pr" --watch --fail-fast >/dev/null || { echo "slots merge: the checks did not all pass on ${head:0:8}. Not merged. Read: gh pr checks $pr" >&2; exit 1; }
fi
echo "✓ ${CHECK:-all checks} passed on ${head:0:8}"
if [ "$dry" = "--dry-run" ]; then echo "  dry run: no merge"; exit 0; fi
# --match-head-commit refuses if the PR got a new commit after the check
gh pr merge "$pr" --squash --match-head-commit "$head"
echo "✓ merged PR #$pr. Next: git pull --ff-only in the main checkout, then scripts/slots done <slug>"
