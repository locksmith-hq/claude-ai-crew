#!/usr/bin/env bash
# Tests for scripts/review-record.sh against a stubbed gh that logs every call and serves PR comments from a fixture.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; pass=0; failn=0
ok() { echo "ok   $1"; pass=$((pass+1)); }; no() { echo "FAIL $1"; failn=$((failn+1)); }
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT; mkdir -p "$t/bin"
cat >"$t/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >>"$LOG"
case "$*" in *"comments?per_page"*) cat "$FX" ;; *"issues?labels=needs-owner"*) echo "" ;; esac
STUB
chmod +x "$t/bin/gh"
v() { printf '{"user":{"login":"crew[bot]"},"created_at":"2026-11-29T0%s:00:00Z","body":"merge-review abc1234: %s\\n<!-- agent -->"}' "$1" "$2"; }
run() { # <name> <res> <comments json> <grep that must match the log>... ; prefix ! for must-not-match
  local name=$1 res=$2; echo "$3" >"$t/fx.json"; : >"$t/log"; shift 3
  env PATH="$t/bin:$PATH" LOG="$t/log" FX="$t/fx.json" R=o/code N=7 SHA=abc OWNER=boss PLAN_REPO=o/plan CENTRAL=o/code \
    GITHUB_SERVER_URL=https://x GITHUB_REPOSITORY=o/plan GITHUB_RUN_ID=9 bash "$HERE/../scripts/review-record.sh" "$res" >/dev/null 2>&1
  local p
  for p in "$@"; do
    if [[ $p == !* ]]; then grep -qF -- "${p#!}" "$t/log" && { no "$name: unexpected ${p#!}"; return; }
    else grep -qF -- "$p" "$t/log" || { no "$name: missing $p"; return; }; fi
  done; ok "$name"
}
run "PASS: success status, label, clears needs-owner" PASS '[]' 'state=success' 'labels[]=review-passed' '-X DELETE repos/o/code/issues/7/labels/needs-owner'
run "first FAIL: failure, 1 of 3, no owner issue" FAIL "[$(v 1 FAIL)]" 'Claude review FAIL (1 of 3)' '!labels[]=needs-owner' '!repos/o/plan/issues -f'
run "ERROR: error status, retried" ERROR "[$(v 1 'ERROR')]" 'state=error' 'labels[]=review-error'
run "third non-PASS: needs-owner label and issue" FAIL "[$(v 1 FAIL),$(v 2 ERROR),$(v 3 FAIL)]" 'labels[]=needs-owner' 'repos/o/plan/issues -f title=Merge review failed 3 times: o/code#7' 'needs the owner'
echo "review-record.test: $pass passed, $failn failed"; [ "$failn" = 0 ]
