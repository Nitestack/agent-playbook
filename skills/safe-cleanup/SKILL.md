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
   - **Exact-tip binding:** the branch or worktree tip equals the expected merged `<sha>` recorded under the ticket's lease. Check this immediately before deleting. If the tip has moved, or the name now points at reused work, stop cleanup for that item and report it.
   - **Already absent** is idempotent success: record it and move on.

   Delete a branch with `git branch -d <branch>` only. Never use `-D`; if git refuses, skip the item and report it.

   Remove worktrees with `git worktree remove <path>`. Never add `--force`. Before removing a worktree that was a worker's, unregister it after the worker's thread has reached a terminal state: `playbook-registry.sh worker remove --branch <branch>` for a T3 Code worker, `worker remove --path <path>` for a CLI one. A T3 review worktree is removed with `playbook-registry.sh review remove --branch review/<pr>-<short-head>`, and a CLI review worktree with `review remove --path <worktree root>`. Both delete the snapshot and the worktree too. Do not remove a review snapshot's directory by hand.
3. **Protect live state.** Never touch production data directories, uncommitted user files, or staged index entries that belong to unrelated work. Never kill, renice or stop a process you did not start, even one that holds resources on a shared host; report it and wait or ask.
4. **No wildcards.** Never `rm -rf` a glob such as `/tmp/<prefix>*`, which could hit a concurrent run. Target exact paths you have verified.
5. **Report.** For each removed item, record the branch or worktree path, the tip SHA, the criterion met (ancestor or merged-PR) and the exact command used. List what was kept and why, and the space recovered.
