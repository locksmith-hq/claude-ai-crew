#!/usr/bin/env bash
# review-record.sh <PASS|FAIL|ERROR> [summary-file]
# Records one merge-review outcome on PR $N of $R at $SHA (review.yml calls it): the verdict comment, the label, the
# merge-ready status, and for FAIL or ERROR the strike count, where the third non-PASS since the owner's last comment
# adds needs-owner and opens a needs-owner issue in $PLAN_REPO. Exits 0 on PASS, 1 otherwise.
# Env: R N SHA OWNER PLAN_REPO CENTRAL GITHUB_SERVER_URL GITHUB_REPOSITORY GITHUB_RUN_ID, gh authenticated for $R.
set -uo pipefail
res=$1; sum=${2:-}
url="$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID"
st() { gh api "repos/$R/statuses/$SHA" -f context=merge-ready -f state="$1" -f description="$2" -f target_url="$url" >/dev/null; }
tmp=$(mktemp)
{
  printf 'merge-review %s: %s\n<!-- agent -->\n\n' "$SHA" "$res"
  if [ "$res" = ERROR ]; then echo "The review ended without a verdict (run $GITHUB_RUN_ID); it is retried."
  elif [ -n "$sum" ]; then cat "$sum"; fi
} >"$tmp"
gh api "repos/$R/issues/$N/comments" -F body=@"$tmp" >/dev/null
case $res in PASS) label=review-passed ;; FAIL) label=review-failed ;; *) label=review-error ;; esac
gh api "repos/$R/issues/$N/labels" -f "labels[]=$label" >/dev/null
k=0
[ "$res" = PASS ] || k=$(gh api "repos/$R/issues/$N/comments?per_page=100" --paginate | jq -s 'add // []' | bash "$(dirname "$0")/review-strikes.sh" "$OWNER")
if [ "$k" -lt 3 ]; then
  # A new count (the owner commented) or a PASS: agents may wake on this PR again.
  gh api -X DELETE "repos/$R/issues/$N/labels/needs-owner" >/dev/null 2>&1 || true
fi
if [ "$res" = PASS ]; then st success "Claude review PASS"; exit 0; fi
if [ "$k" -ge 3 ]; then
  gh api "repos/$R/issues/$N/labels" -f "labels[]=needs-owner" >/dev/null
  if [ -z "$(gh api "repos/$PLAN_REPO/issues?labels=needs-owner&state=open&per_page=100" -q ".[]|select(.title|endswith(\": $R#$N\"))|.number" 2>/dev/null)" ]; then
    printf '@%s\n<!-- agent -->\n<!-- raised-by: review -->\n\n%s#%s ended its merge review without a PASS %s times since your last comment there (latest: %s, %s).\n\nAction: read the review comments on the PR, then fix it, close it, or comment on the PR to start a new count.\n' \
      "$OWNER" "$R" "$N" "$k" "$res" "$url" >"$tmp"
    gh api "repos/$PLAN_REPO/issues" -f title="Merge review failed $k times: $R#$N" -f "labels[]=needs-owner" -F body=@"$tmp" >/dev/null ||
      echo "::warning::could not open the needs-owner issue in $PLAN_REPO"
  fi
  st failure "review did not pass $k times: needs the owner"
elif [ "$res" = FAIL ]; then st failure "Claude review FAIL ($k of 3): fix the findings and push"
else st error "review ended without a verdict ($k of 3): retried"; fi
exit 1
