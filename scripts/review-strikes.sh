#!/usr/bin/env bash
# review-strikes.sh <owner-login>  < PR comments JSON (GET issues/<n>/comments)
# Prints how many merge reviews of this PR ended without a PASS (a "merge-review <sha>: FAIL" or ": ERROR" first line
# under the agent marker, as review.yml posts them) since the owner's last own comment. The review workflow turns the
# third into needs-owner; an owner comment starts a new count. A forged strike can only reach the owner sooner.
set -euo pipefail
owner=${1:?usage: review-strikes.sh <owner-login>}
jq -r --arg o "$owner" '
  (map(select((.user.login|ascii_downcase) == ($o|ascii_downcase) and ((.body // "")|contains("<!-- agent -->")|not)))
   | map(.created_at) | max // "") as $since
  | map(select(.created_at > $since and ((.body // "")|contains("<!-- agent -->"))
      and ((.body // "")|split("\n")[0]|rtrimstr("\r")|test("^merge-review [0-9a-f]{7,40}: (FAIL|ERROR)")))) | length'
