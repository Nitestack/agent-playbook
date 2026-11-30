---
name: rebase-and-fix
description: Apply review findings to an existing PR, resolve conflicts and renumber migrations, rebase it onto a moved default branch, and push it for review again. Use when a PR has a REQUEST_CHANGES verdict, reports a conflict, or its base has moved.
---

# Rebase and Fix

Use this for an existing PR that needs review fixes, conflict resolution or a rebase. After any fix or rebase, the PR is reviewed again on its new head, and that counts as one round.

## 1. Check the state first

1. Work in the same worktree as the original ticket whenever it still exists.
2. Read `git status` and `git log --oneline -n 10`. Never run `git reset --hard` in a way that could discard unpushed work.
3. Record the old base SHA and the old head SHA before you change anything.
4. Run every git command with `-C "<worktree>"`, so it is clear which tree it touches.

## 2. Apply the findings

For each numbered finding, either:

- fix the root cause, with a regression test that fails before the fix; or
- record a concrete technical objection if the finding is factually wrong.

Keep the scope to the ticket's acceptance criteria and the findings. Do no unrelated refactoring.

- **Never weaken a test.** Do not weaken, skip, `.only`-narrow or delete a test, assertion or fixture to get green. If a test is itself wrong, record an objection and leave the decision to the owner.
- **Test gaps change tests.** Fix a missing-test finding in test code, or through a seam that leaves production behaviour identical.
- **Sweep the defect class.** For each finding, search the whole tree for the same pattern. Fix the hits in files this PR already touches, with a test. List the hits elsewhere as `SWEPT (<path:line>)` for the owner to schedule. Do not fix them in this PR.
- **Never relax a severity to end a loop.** If a finding seems wrong, make the objection and let the reviewer decide.

## 3. Rebase and resolve

1. `git -C "<worktree>" fetch origin`, then `git -C "<worktree>" rebase origin/<default>`.
2. Resolve conflicts by hand where needed. Hotspot files such as manifests, lockfiles and shared registration files are expected conflict points.
3. Renumber new migrations to the next free number after the final rebase, and update any version assertions that depend on them.
4. Every commit in the series must be signed and pass on its own. Squash broken intermediate commits. Keep history linear, with no merge or fixup commits.
5. Run the repository's full gate in the foreground on the final head.

## 4. Push and hand back

1. Push with a lease on the old head, never a plain force:
   `git -C "<worktree>" push --force-with-lease="refs/heads/<branch>:<old_head_sha>" origin <branch>`.
2. Return a short handoff: the old and new base and head SHAs, each finding with `FIXED (<sha>)` or `NO-FIX (<reason>)`, the sweep hits with their dispositions, and the gate's exit status on the new head.
3. The PR goes back to review. Its new head needs a new verdict before it can publish.

## Round cap

A round is one review of the PR's current head. Count rounds per PR, starting with its first review. A PR gets at most 5 rounds. If review 5 is not `Verdict: APPROVE`, park the PR: start no fix and no further review, leave it open and unmerged, and report it to the owner with its open findings per round. The owner decides what happens next.
