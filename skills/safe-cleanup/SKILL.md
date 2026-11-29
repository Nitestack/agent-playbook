---
name: safe-cleanup
description: Inventory and remove stale worktrees, merged branches and build caches, sized and confirmed first, never touching unmerged, dirty or live work. Use when disk space is low, worktrees pile up, or PRs have merged and their branches need removing.
---

# Safe Cleanup Protocol

Run this on an **owning executor or the operator, with host access**. A guarded coordinator does not run cleanup: route the request to the named executor.

## Rules
1. **Confirm first for bulk or ambiguous cleanup.** Measure sizes (`du -sh`), sort largest first, show each item's merge status and last-modified time, and get confirmation before deleting anything.
2. **Delete only what is provably done.** Run `git fetch origin --prune` first so `origin/<default>` is current. A branch may go only when one criterion below is met and every other condition also holds:
   - **Ancestor criterion:** the local tip, and the remote tip if the branch exists on the remote, are both ancestors of the default branch: `git merge-base --is-ancestor <sha> origin/<default>`.
   - **Merged-PR criterion:** the PR is merged and the local tip equals the PR's merged head SHA exactly.
   - **Not enough alone:** patch equivalence (`git cherry`, squash detection, matching titles) never proves a branch merged. List such branches for the owner and delete nothing.
   - **Not behind its remote:** if the remote branch exists and its tip differs from the local tip, skip and report it. Do not fast-forward, reset or force anything to make them match.
   - its working tree is clean: `git -C <path> status --porcelain` prints nothing,
   - no live process runs inside it.
   - **Tip binding:** the branch or worktree tip must equal its expected tip, checked immediately before deleting. The expected tip depends on ownership:
     - **Ticket-owned** items have a ticket lease that records the merged `<sha>`. The tip must equal that recorded SHA.
     - **Items without a lease** (ordinary stale branches or worktrees never tied to a ticket) record their verified tip at inventory, the tip that passed the criteria above. Right before deletion, re-read the tip and delete only if it is unchanged.
     - If the tip has moved, or the name now points at reused work, stop cleanup for that item and report it.
     - Neither merge criterion is relaxed by either case: the tip must still pass the ancestor or merged-PR check.
   - **Already absent** is idempotent success: record it and move on.
   - **Worktrees get the same checks.** This covers standalone worktrees (on a branch) and detached ones. Read the worktree's actual HEAD with `git -C <path> rev-parse HEAD`. For a worktree on a branch, that HEAD is the branch tip, and the branch rules above apply to it. For a detached worktree, the HEAD replaces the branch tip: it must be an ancestor of `origin/<default>` or equal the merged PR head exactly, and it must match the expected tip under Tip binding. In both cases the worktree must be clean and have no live process inside it. A worktree whose HEAD fails a check is skipped and reported. A detached worktree is never removed just because it has no branch to test.

   Delete a branch with `git branch -d <branch>` only. Never use `-D`, and never change an upstream or another ref to make `-d` pass. If git refuses, skip the item and report it. A squash-merged branch is the usual refusal: `-d` checks ancestry against the upstream, or against HEAD when the upstream is gone, and a squash commit is not an ancestor. Do not delete it. List it for the owner as a handoff with its branch, local tip SHA, PR number, merged head SHA and the evidence that the two are equal. The owner decides; the agent does not fall back to `-D`.

   Remove worktrees with `git worktree remove <path>`, and only after the worktree checks above pass. Never add `--force`. Before removing a worktree that was a worker's, unregister it after the worker's thread has reached a terminal state: `playbook-registry.sh worker remove --branch <branch>` for a T3 Code worker, `worker remove --path <path>` for a CLI one. A CLI review worktree is removed with `playbook-registry.sh review remove --path <worktree root> --no-force`; check its HEAD against the worktree checks first. That command deletes the snapshot, then runs `git worktree remove` without `--force`, and touches no branch. Git refuses a dirty or locked worktree: the command then exits 1 and the worktree and its registration both stay. Report the refusal and keep that item. Never run the form without `--no-force` from this skill, because it forces the removal. A T3 review branch is torn down in this order: check its branch against rule 2 first, because the registry removes the worktree before it returns; then run `playbook-registry.sh review remove --branch review/<pr>-<short-head> --keep-branch`, which deletes the snapshot and the worktree and keeps the branch; then delete the branch with `git branch -d` under the rule above. Never run the branch form of `review remove` without `--keep-branch` from this skill: the registry then deletes the branch with `-D` under its own rule. Do not remove a review snapshot's directory by hand.
3. **Protect live state.** Never touch production data directories, uncommitted user files, or staged index entries that belong to unrelated work. Never kill, renice or stop a process you did not start, even one that holds resources on a shared host; report it and wait or ask.
4. **No wildcards.** Never `rm -rf` a glob such as `/tmp/<prefix>*`, which could hit a concurrent run. Target exact paths you have verified.
5. **Report.** For each removed item, record the branch or worktree path, the tip SHA, the criterion met (ancestor or merged-PR) and the exact command used. List what was kept and why, and the space recovered.
