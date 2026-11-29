#!/usr/bin/env bash
# Tests for scripts/review-strikes.sh
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; pass=0; failn=0
ok() { echo "ok   $1"; pass=$((pass+1)); }; no() { echo "FAIL $1"; failn=$((failn+1)); }
c() { printf '{"user":{"login":"%s"},"created_at":"%s","body":"%s"}' "$1" "$2" "$3"; }
check() { got=$(printf '%s' "$2" | bash "$HERE/../scripts/review-strikes.sh" boss); [ "$got" = "$3" ] && ok "$1" || no "$1: got $got"; }
v() { c "crew[bot]" "$1" "merge-review abc1234: $2\\n<!-- agent -->"; }
check "no comments" '[]' 0
check "FAIL and ERROR count, PASS does not" "[$(v 2026-11-29T01:00:00Z FAIL),$(v 2026-11-29T02:00:00Z PASS),$(v 2026-11-29T03:00:00Z 'ERROR infra')]" 2
check "an owner comment starts a new count" "[$(v 2026-11-29T01:00:00Z FAIL),$(c Boss 2026-11-29T02:00:00Z 'retry please'),$(v 2026-11-29T03:00:00Z FAIL)]" 1
check "an owner-login comment with the agent marker does not reset" "[$(v 2026-11-29T01:00:00Z FAIL),$(c boss 2026-11-29T02:00:00Z 'x\\n<!-- agent -->'),$(v 2026-11-29T03:00:00Z FAIL)]" 2
check "a verdict line without the agent marker does not count" "[$(c x 2026-11-29T01:00:00Z 'merge-review abc1234: FAIL')]" 0
echo "review-strikes.test: $pass passed, $failn failed"; [ "$failn" = 0 ]
