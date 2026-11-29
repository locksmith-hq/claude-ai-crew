---
name: archive-change
description: Archive a change once its code PR merged (`change-status.sh` says finished), so its delta specs fold into the main specs and the roadmap shows it done. Reference plan format is OpenSpec; another format plugs in by replacing step 2.
---

# Archive a change

Archive only after the change's code PR merged: done means merged, and `push-pr.sh` refuses an archive while it is open. All plan edits are made in `<plan-repo>` (`$CREW_PLAN_DIR`) with `crew_plan_git`.

1. Run `crew_plan_git checkout -b claude/archive-<id> origin/main`.
2. Archive the change: `openspec archive <id> --yes` run inside `$CREW_PLAN_DIR` (OpenSpec is the reference plan format; the result is `${PATH_CHANGES}/archive/<date>-<id>/`). If the CLI is missing, install it first with `npm i -g @fission-ai/openspec`. For a different plan format, move the change directory to `archive/<date>-<id>/` and fold its spec deltas by hand.
3. In `$PATH_ROADMAP`, set the change's status to done.
4. Run the plan repo's validation (`openspec validate --all` for the reference format) and `<quick-check>`.
5. Commit and push once from `$CREW_PLAN_DIR` with `bash "$CREW_HARNESS_DIR/scripts/push-pr.sh"` (it opens the PR). Run `gh pr merge <n> --auto --merge`; it merges once the required checks pass. If the plan repo has no native auto-merge (`allow_auto_merge` is `false`), skip that: its plan-merge workflow merges the PR (`finish-pr`, "Plan-repo PRs").
