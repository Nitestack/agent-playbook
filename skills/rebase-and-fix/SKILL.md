---
name: rebase-and-fix
description: Apply review findings to an existing PR, resolve conflicts and renumber migrations, rebase it onto a moved default branch, and push it for review again. Use when a PR has a REQUEST_CHANGES verdict, reports a conflict, or its base has moved.
---

# Rebase and Fix

Use this for an existing PR that needs review fixes, conflict resolution or a rebase.

## 1. Start

Work in the ticket's own worktree if it still exists, and run every git command with `-C "<worktree>"`. Read `git status` and `git log` first, record the old base and head SHAs, and never discard unpushed work.

## 2. Apply the findings

Fix only the blockers the orchestrator confirmed, at the root cause, each with a regression test that fails before the fix. Notes go to the PR's follow-up issue. Do no unrelated refactoring.

- **Sweep the defect class.** Search the whole tree for the same pattern. Fix the hits in files this PR already touches, with a test. Report the hits elsewhere as `SWEPT (<path:line>)` for the owner to schedule, and leave them alone.
- **Never weaken a test,** and never skip, narrow or delete one to get green. Fix a missing-test finding in test code, or through a seam that leaves production behaviour identical.
- **Object with evidence.** If a finding or a test is itself wrong, record a concrete technical objection instead of a fix or a lower severity. One judge decides about a finding, without a new review round; the owner decides about a test.

## 3. Rebase and resolve

1. `git -C "<worktree>" fetch origin`, then `git -C "<worktree>" rebase origin/<default>`.
2. Stage each resolution, then run `git -C "<worktree>" diff --cached --check` as its own command before you continue: it reports leftover conflict markers (whitespace warnings do not matter here). Never chain the resolution and `rebase --continue`, or a failed resolution gets committed.
3. After the final rebase, renumber new migrations to the next free number and update the version assertions that depend on them.
4. Keep every commit signed and the history linear, with no merge, fixup or broken intermediate commits. Never switch hooks or signing off, by flag or by config such as `core.hooksPath`; if signing fails, stop and report it.
5. Confirm that the rebase has finished, then run the repository's full gate in the foreground on the final head, even after a rebase without conflicts, which can still break code that depends on a changed signature. What counts as a pass, and what to run instead when the orchestrator runs the full gate, is in `ticket-implement`, step 3.1.

## 4. Push and hand back

1. Before you push, confirm that no rebase is in progress and that `git -C "<worktree>" log <new_base>..HEAD` shows the PR's commits. Never pipe a command whose exit status decides whether you push; a pipe reports the last command's status.
2. Push with a lease on the old head, never a plain force:
   `git -C "<worktree>" push --force-with-lease="refs/heads/<branch>:<old_head_sha>" origin <branch>`.
3. Read the PR body again and correct what the new head made wrong, such as the SHAs, the evidence, a described behaviour or what is still open.
4. Return a short handoff: the old and new base and head SHAs, each finding with `FIXED (<sha>)` or `NO-FIX (<reason>)`, the sweep hits, and which gate ran on the new head with its exit status. If the full gate is still open there, say so in the handoff and in the PR. After a rebase without a fix, add whether it had conflicts and the `git range-diff` result, so the orchestrator can check whether the verdict carries over (`publish-pr`).

A fix always needs a new verdict on the new head. The orchestrator counts the rounds and parks the PR if a confirmed blocker is still open after the last one (`orchestrate`).
