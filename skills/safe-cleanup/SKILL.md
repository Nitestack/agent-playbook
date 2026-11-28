---
name: safe-cleanup
description: Inventory and remove stale worktrees, merged branches and build caches, sized and confirmed first, never touching unmerged, dirty or live work. Use when disk space is low, worktrees pile up, or PRs have merged and their branches need removing.
---

# Safe Cleanup Protocol

Run this on an **owning executor or the operator, with host access**. A guarded coordinator does not run cleanup: route the request to the named executor.

## Rules
1. **Confirm first for bulk or ambiguous cleanup.** Measure sizes (`du -sh`), sort largest first, show each item's merge status and last-modified time, and get confirmation before deleting anything.
2. **Delete only what is provably done.** A branch or worktree may go only when all three hold:
   - it is merged: `git merge-base --is-ancestor <sha> origin/<default>`,
   - its working tree is clean: `git -C <path> status --porcelain` prints nothing,
   - no live process runs inside it.
   - **Exact-tip binding:** the branch or worktree tip equals the expected merged `<sha>` recorded under the ticket's lease. Check this immediately before deleting. If the tip has moved, or the name now points at reused work, stop cleanup for that item and report it.
   - **Already absent** is idempotent success: record it and move on.

   Remove worktrees with `git worktree remove <path>`. Never add `--force`. Before removing a worktree that was a worker's, unregister it after the worker's thread has reached a terminal state: `playbook-registry.sh worker remove --branch <branch>` for a T3 Code worker, `worker remove --path <path>` for a CLI one. A T3 review worktree is removed with `playbook-registry.sh review remove --branch review/<pr>-<short-head>`, and a CLI review worktree with `review remove --path <worktree root>`. Both delete the snapshot and the worktree too. Do not remove a review snapshot's directory by hand.
3. **Protect live state.** Never touch production data directories, uncommitted user files, or staged index entries that belong to unrelated work.
4. **No wildcards.** Never `rm -rf` a glob such as `/tmp/<prefix>*`, which could hit a concurrent run. Target exact paths you have verified.
5. **Report.** List what was removed, what was kept and why, and the space recovered.
