---
name: safe-cleanup
description: Inventory and remove stale worktrees, merged branches and build caches, sized and confirmed first, never touching unmerged, dirty or live work. Use when disk space is low, worktrees pile up, or PRs have merged and their branches need removing.
---

# Safe Cleanup

Clean up only what is provably done. Run it on the host that owns the worktrees, with the owner's confirmation for any bulk deletion.

## Rules

1. **Inventory and confirm first.** Measure sizes with `du -sh`, sort largest first, and compare their total with the used space `df` reports for that filesystem. If most of it is unaccounted for, size the filesystem's top-level directories with `du -x` before you choose what to delete, and report anything large outside this skill's targets to the owner instead of deleting it. Show each item's merge status and last-modified time. Get confirmation before deleting anything, unless the owner has already approved this exact list.
2. **Delete only what is provably done.** Run `git fetch origin --prune` first, so `origin/<default>` is current. A branch may be deleted only when all of these hold:
   - Its tip is an ancestor of the default branch: `git merge-base --is-ancestor <sha> origin/<default>`.
   - If the branch exists on the remote, its remote tip equals the local tip. Never fast-forward, reset or force anything to make them match.
   - `git symbolic-ref -q refs/heads/<branch>` exits 1, so the name is an ordinary branch.
   - Its worktree, if any, is clean: `git -C <path> status --porcelain` prints nothing.
   - No live process runs inside it.
   - Its tip is unchanged since the inventory. Re-read it immediately before deleting.
3. **Use `git branch -d` only.** Never use `-D`, and never change an upstream or another ref to make `-d` pass. A squash-merged branch is never an ancestor of the default branch, so `-d` refuses it. List such branches for the owner, with the PR number, the local tip and the merged head SHA. Do not delete them.
4. **Worktrees.** Remove with `git worktree remove <path>`, and only after the checks above pass. Never add `--force`. A detached worktree is removed only when its HEAD is an ancestor of `origin/<default>`, is clean, and has no live process.
5. **Protect live state.** Never touch production data directories, uncommitted user files, or staged changes that belong to other work. Never kill, renice or stop a process you did not start. Report it and wait.
6. **No wildcards.** Never `rm -rf` a glob. Target exact paths you have checked.
7. **Report.** For each removed item, record the branch or path, the tip SHA, the check that passed and the exact command. List what was kept and why, and the space recovered.
