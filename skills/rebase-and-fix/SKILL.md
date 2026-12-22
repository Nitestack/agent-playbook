---
name: rebase-and-fix
description: Apply review findings to an existing PR, resolve conflicts and renumber migrations, rebase it onto a moved default branch, and push it for review again. Use when a PR has a REQUEST_CHANGES verdict, reports a conflict, or its base has moved.
---

# Rebase and Fix

Use this for an existing PR that needs review fixes, conflict resolution or a rebase. After a fix, the PR is reviewed again on its new head. After a rebase only, it is reviewed again unless the verdict carries over (`publish-pr`, Carry-over).

## 1. Check the state first

1. Work in the same worktree as the original ticket whenever it still exists.
2. Read `git status` and `git log --oneline -n 10`. Never run `git reset --hard` in a way that could discard unpushed work.
3. Record the old base SHA and the old head SHA before you change anything.
4. Run every git command with `-C "<worktree>"`, so it is clear which tree it touches.

## 2. Apply the findings

Fix only the blockers the orchestrator confirmed. Notes go to the PR's follow-up issue, not into this fix. For each confirmed blocker, either:

- fix the root cause, with a regression test that fails before the fix; or
- record a concrete technical objection if the blocker is factually wrong. One judge decides it from the evidence; it does not start another review round.

Keep the scope to the ticket's acceptance criteria and the blockers. Do no unrelated refactoring.

- **Never weaken a test.** Do not weaken, skip, `.only`-narrow or delete a test, assertion or fixture to get green. If a test is itself wrong, record an objection and leave the decision to the owner.
- **Test gaps change tests.** Fix a missing-test finding in test code, or through a seam that leaves production behaviour identical.
- **Sweep the defect class.** For each finding, search the whole tree for the same pattern. Fix the hits in files this PR already touches, with a test. List the hits elsewhere as `SWEPT (<path:line>)` for the owner to schedule. Do not fix them in this PR.
- **Never relax a severity to end a loop.** If a finding seems wrong, make the objection and let the judge decide.

## 3. Rebase and resolve

1. `git -C "<worktree>" fetch origin`, then `git -C "<worktree>" rebase origin/<default>`.
2. Resolve conflicts by hand where needed. Hotspot files such as manifests, lockfiles and shared registration files are expected conflict points. Stage the resolution, then run `git -C "<worktree>" diff --cached --check` as its own command before you continue the rebase: it reports leftover conflict markers (whitespace warnings do not matter here). Never chain the resolution and `rebase --continue`, or a failed resolution gets committed.
3. Renumber new migrations to the next free number after the final rebase, and update any version assertions that depend on them.
4. Every commit in the series must be signed. Never switch hooks or signing off, by flag or by config such as `core.hooksPath`; if signing fails, stop and report it. Squash broken intermediate commits. Keep history linear, with no merge or fixup commits.
5. Confirm the rebase finished (step 4.1), then run the repository's full gate in the foreground on the final head. A clean rebase can still break code that depends on a changed signature, so the gate is required even without conflicts. It counts only if your edits were in the tree when it started and its checks visibly ran (`ticket-implement`, step 3.1).

## 4. Push and hand back

1. Before you push, confirm the rebase finished: no rebase is in progress, and `git -C "<worktree>" log <new_base>..HEAD` shows the PR's commits. Never pipe a command whose exit status decides whether you push; a pipe reports the last command's status, not the rebase's.
2. Push with a lease on the old head, never a plain force:
   `git -C "<worktree>" push --force-with-lease="refs/heads/<branch>:<old_head_sha>" origin <branch>`.
3. Return a short handoff: the old and new base and head SHAs, each finding with `FIXED (<sha>)` or `NO-FIX (<reason>)`, the sweep hits with their dispositions, and the gate's exit status on the new head.
4. After a fix, the PR goes back to review, and its new head needs a new verdict before it can publish. After a rebase with no fix, report whether the rebase had conflicts and the `git range-diff` result, so the orchestrator can check the carry-over (`publish-pr`).

## Round cap

A PR gets at most 2 fix rounds. If a confirmed blocker is still open after the second, the orchestrator gives one last fix round to the implementer for hard tickets. If a confirmed blocker is still open after that, park the PR: start no further fix or review, leave it open and unmerged, and report it to the owner with its open blockers. The owner decides what happens next.
