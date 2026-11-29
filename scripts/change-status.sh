#!/usr/bin/env bash
# State of every open change (OpenSpec layout is the reference plan format; another format plugs in by
# replacing tasks_of, deps_of and the roadmap parsing below) in the plan repo, in roadmap order, so concurrent workers pick work that is not
# blocked. One line per change: <id> <state> <detail>
#   ready      deps merged, nothing open blocks it
#   stackable  a dep is unmerged but its PR is fully ticked; branch from that PR's branch
#   blocked    a dep is not finished, or the change's code branch shares no history with main (detail says which)
#   parked     an open needs-rescue issue names this change (detail: rescue #n, or owner #n once the lead
#              escalated it with needs-owner), or an open needs-owner-only issue names it and the next unticked
#              task is a `Gate:` task (detail: owner #n). Owner gates go last, so they block only their own tasks.
#              Also parked: `x-blocked-by: <issue>` (`#n`, `n` or `owner/repo#n`) in the change's .openspec.yaml while that
#              issue is open (detail: blocked-by #n). Whoever finds the change blocked sets it; closing the issue clears it.
#   claimed    another worker holds the change lock (detail: holder)
#   owned      another agent App opened the change's PR (detail: its login); only that author continues it
#              (an ownership rule). The caller is AGENT_PERSONA's App; without one, every App-owned PR counts.
#   review     every task ticked on the branch; waiting for the merge queue
#   finished   every task ticked on main, its code PR merged, not archived (while the code PR is open: review)
# Usage: scripts/change-status.sh [--ready|--plannable]
#   --ready      prints only ids a worker may take now
#   --plannable  prints unwritten roadmap rows that can start today, in roadmap order: every id in the row's
#                `Needs` column is archived or fully ticked on its branch (`-` = needs nothing;
#                `<id>:contract` = only that change's "Contract" task group must be ticked)
# Dependencies: `x-depends_on: [id, id:contract, ...]` in the change's .openspec.yaml (x- keeps openspec validate quiet).
# The change files and tasks live in the plan repo; PR authors come from the code repo.
# OFFLINE=1 skips GitHub lookups (parked, claimed); used by the self-test.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/crew-env.sh
. "$here/lib/crew-env.sh"
# Plan files are read from the plan repo working tree; git reads go through crew_plan_git.
cd "$CREW_PLAN_DIR" || exit 1; CREW_PLAN_DIR=$PWD
CH=${PATH_CHANGES%/}
only_ready=0; [ "${1:-}" = --ready ] && only_ready=1

tasks_of() {
  local b p
  # The newest of claude/change-<id> and its push-pr.sh rebranches (-r<n>) holds the unmerged ticks.
  b=$(crew_plan_git for-each-ref --sort=-committerdate --count=1 --format='%(refname:short)' \
    "refs/remotes/origin/claude/change-$1" "refs/remotes/origin/claude/change-$1-r*")
  b=${b:-origin/claude/change-$1}
  crew_plan_git show "$b:$CH/$1/tasks.md" 2>/dev/null && return
  # A branch that archived the change in its PR has no live tasks.md; main's unticked copy would make it look ready.
  p=$(crew_plan_git ls-tree -r --name-only "$b" -- "$CH/archive" 2>/dev/null | grep -m1 -E -- "-$1/tasks\.md$")
  if [ -n "$p" ]; then crew_plan_git show "$b:$p"; else cat "$CH/$1/tasks.md" 2>/dev/null; fi
}
all_ticked() { ! grep -qE '^\s*- \[ \]' <<<"$1"; }
archived() { compgen -G "$CH/archive/*-$1" >/dev/null; }
code_pr_open() { awk -F'\t' -v b="claude/change-$1" '$1==b || $1 ~ ("^" b "-r[0-9]+$"){f=1} END{exit !f}' <<<"${pr_authors:-}"; }
# dep_state <id|id:contract>: merged (archived), branch (every task ticked on its branch; for :contract only its
# "Contract" task group, so dependents can start against the schema and mocks), or unmet.
dep_state() {
  local d="${1%:contract}" t
  # Archived while its code PR is still open: not on main yet, so build on its branch (observed 2026-11: a dependent fired 11
  # times as ready on a dependency whose code PR stayed unmerged, and its runs opened rescues).
  archived "$d" && { if code_pr_open "$d"; then echo branch; else echo merged; fi; return; }
  [ -f "$CH/$d/tasks.md" ] || { echo unmet; return; }
  t=$(tasks_of "$d")
  if [ "$1" != "$d" ]; then t=$(awk '/^## /{c=($0 ~ /[Cc]ontract/)} c' <<<"$t"); [ -n "$t" ] || { echo unmet; return; }; fi
  if all_ticked "$t"; then echo branch; else echo unmet; fi
}
# A change branch in the code repo with no history in common with main cannot take main in (observed 2026-11: two
# workers claimed one, one released it, the other opened a rescue).
unrelated() { crew_code_git rev-parse -q --verify origin/main >/dev/null && crew_code_git rev-parse -q --verify "origin/claude/change-$1" >/dev/null &&
  ! crew_code_git merge-base origin/main "origin/claude/change-$1" >/dev/null; }
# The explicit block: read from the change's newest branch, so a worker's plan push takes effect before it merges.
blocked_by() {
  local b
  b=$(crew_plan_git for-each-ref --sort=-committerdate --count=1 --format='%(refname:short)' \
    "refs/remotes/origin/claude/change-$1" "refs/remotes/origin/claude/change-$1-r*")
  { [ -n "$b" ] && crew_plan_git show "$b:$CH/$1/.openspec.yaml" 2>/dev/null || cat "$CH/$1/.openspec.yaml" 2>/dev/null; } |
    sed -nE 's/^x-blocked-by:[[:space:]]*"?([A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+)?#?([0-9]+)"?[[:space:]]*$/\1|\2/p' | head -1
}
# open_issue <repo|""> <n>: the issue is open (BLOCKED_OPEN lists "<repo>#<n>" lines in tests; fails open to "open")
open_issue() {
  local r=${1:-$PLAN_REPO}
  if [ -n "${BLOCKED_OPEN+x}" ]; then grep -qxF "$r#$2" <<<"$BLOCKED_OPEN"; return; fi
  [ "$(gh api "repos/$r/issues/$2" -q .state 2>/dev/null || echo open)" = open ]
}
deps_of() { sed -nE 's/^x-depends_on:[[:space:]]*\[(.*)\][[:space:]]*$/\1/p' "$CH/$1/.openspec.yaml" 2>/dev/null | tr ',' '\n' | tr -d ' "'"'" | grep -v '^$'; }

if [ "${1:-}" = --plannable ]; then
  awk -F'|' '
    /^\| *# *\|/ { n=0; for (i=2; i<=NF; i++) if ($i ~ /^ *Needs *$/) n=i; next }
    n && /^\| *[A-Z][0-9]+ *\|/ { id=$3; sub(/^[^`]*`/,"",id); sub(/`.*$/,"",id); d=$n; gsub(/[,`]/," ",d); print id, d }' "$PATH_ROADMAP" |
  while read -r id needs; do
    { [ -e "$CH/$id" ] || archived "$id"; } && continue  # already written
    ok=1
    for d in $needs; do
      [ "$d" = - ] || [ "$(dep_state "$d")" != unmet ] || ok=0
    done
    [ "$ok" = 1 ] && echo "$id"
  done
  exit 0
fi

# Roadmap order first, then any change the roadmap does not name.
# shellcheck disable=SC2016 # literal backticks
ids=$( { grep -oE '`[a-z][0-9]+-[a-z0-9-]+`' "$PATH_ROADMAP" | tr -d '`'; ls "$CH"; } |
  awk '!seen[$0]++' | while read -r id; do [ "$id" != archive ] && [ -f "$CH/$id/tasks.md" ] && echo "$id"; done)

blockers=""
# One line per open blocker issue: "<number> <kind> <title and body on one line>"; kind is owner (escalated
# rescue: both labels), rescue, or gate (needs-owner only).
# shellcheck disable=SC2016 # jq variables
AGENT_PERSONA=${AGENT_PERSONA:-$(cat "${AGENT_ID_DIR:-$HOME/.config/crew-agent}/persona" 2>/dev/null)}  # agent-identity.sh records it; later shells lose the export
me=${AGENT_PERSONA:+$(crew_role_logins "$AGENT_PERSONA")}  # a persona is a role key from crew.json; one login per line
pr_authors=""; [ "${OFFLINE:-0}" = 1 ] || pr_authors=$(gh api "repos/$CODE_REPO/pulls?state=open&per_page=100" -q '.[]|[.head.ref, .user.login]|@tsv' 2>/dev/null)
[ "${OFFLINE:-0}" = 1 ] || blockers=$(gh api "repos/$PLAN_REPO/issues?state=open&per_page=100" \
  -q '.[]|select(any(.labels[]; .name=="needs-owner" or .name=="needs-rescue"))
    |(any(.labels[]; .name=="needs-owner")) as $o | (any(.labels[]; .name=="needs-rescue")) as $r
    |"\(.number) \(if $o and $r then "owner" elif $r then "rescue" else "gate" end) \((.title+" "+(.body // ""))|gsub("\n";" "))"' 2>/dev/null)
blockers=${BLOCKERS:-$blockers}
pr_authors=${PR_AUTHORS:-$pr_authors}  # tests pass "<head ref>\t<login>" lines

for id in $ids; do
  t=$(tasks_of "$id")
  if all_ticked "$t"; then
    if all_ticked "$(cat "$CH/$id/tasks.md")"; then state=finished; else state=review; fi
    detail=""
    # Done means merged: archiving before the code PR merges hid 9 open code PRs from every role (observed 2026-11).
    [ "$state" = finished ] && code_pr_open "$id" && { state=review; detail="code PR open"; }
  else
    state=ready; detail=""
    for d in $(deps_of "$id"); do
      case "$(dep_state "$d")" in
        merged) ;;
        branch) [ "$state" = ready ] && { state=stackable; detail="on ${d%:contract}"; } ;;
        *) state=blocked; detail="needs $d"; break ;;
      esac
    done
    gate_next=$(grep -m1 -E '^\s*- \[ \]' <<<"$t" | grep -c 'Gate:')
    if [ "$state" != blocked ] && [ -n "$blockers" ]; then
      mine=$(grep -F -- "$id" <<<"$blockers")
      for k in owner rescue gate; do
        b=$(awk -v k="$k" '$2==k' <<<"$mine" | head -1)
        [ -z "$b" ] && continue
        [ "$k" = gate ] && [ "$gate_next" = 0 ] && continue
        state=parked; detail="$([ "$k" = rescue ] && echo rescue || echo owner) #$(cut -d' ' -f1 <<<"$b")"; break
      done
    fi
    # No process substitution here: the dispatcher's Lambda has no /dev/fd (observed 2026-11-29, "/dev/fd/63: No such file").
    bb=""; [ "$state" = blocked ] || [ "$state" = parked ] || bb=$(blocked_by "$id")
    if [ -n "$bb" ] && IFS="|" read -r br bn <<<"$bb" && [ -n "${bn:-}" ] && open_issue "$br" "$bn"; then
      state=parked; detail="blocked-by ${br}#$bn"; fi
    # A Gate: task is the owner's or the lead's, so a change whose next task is one is never worker work, issue or not
    # (observed 2026-11: one change fired 16 times in a day on its workflow gate).
    if { [ "$state" = ready ] || [ "$state" = stackable ]; } && [ "$gate_next" = 1 ]; then
      state=parked; detail="gate $(grep -m1 -E '^\s*- \[ \]' <<<"$t" | awk '{print $4}')"; fi
    if { [ "$state" = ready ] || [ "$state" = stackable ]; } && unrelated "$id"; then state=blocked; detail="unrelated history on claude/change-$id"; fi
    if [ "$state" = ready ] || [ "$state" = stackable ] && [ "${OFFLINE:-0}" != 1 ]; then
      h=$(bash "$here/run-lock.sh" holder "status-check" "$id" 2>/dev/null) || h="lock state unknown"  # fail closed
      [ -n "$h" ] && { state=claimed; detail="$h"; }
    fi
    if { [ "$state" = ready ] || [ "$state" = stackable ]; } && [ -n "$pr_authors" ]; then
      # push-pr.sh rebranches a merged PR's branch to -r<n>; that PR is the change's PR too (observed 2026-11).
      a=$(awk -F'\t' -v b="claude/change-$id" '$1==b || $1 ~ ("^" b "-r[0-9]+$"){print $2; exit}' <<<"$pr_authors")
      [[ "$a" == *"[bot]" ]] && ! grep -qxF "$a" <<<"$me" && { state=owned; detail="$a"; }
    fi
  fi
  if [ "$only_ready" = 1 ]; then
    { [ "$state" = ready ] || [ "$state" = stackable ]; } && echo "$id"
  else
    printf '%s\t%s\t%s\n' "$id" "$state" "$detail"
  fi
done
