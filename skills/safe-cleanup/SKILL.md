---
name: safe-cleanup
description: Inventory and remove stale worktrees, merged branches and build caches, sized and confirmed first, never touching unmerged, dirty or live work. Use when disk space is low, worktrees pile up, or PRs have merged and their branches need removing.
---

# Safe Cleanup

Clean up only what is provably done, on the host that owns the worktrees.

## Rules

1. **Inventory and confirm first.** Show each item's size, merge status and last-modified time, and get confirmation before you delete anything. Two cases need none: the owner has already approved this exact list, or you are removing the branch and worktree of a PR that you just published, which needs no measuring either. Otherwise measure with `du -sh`, sort largest first, and compare the total with the used space `df` reports for that filesystem. If most of it is unaccounted for, size the filesystem's top-level directories with `du -x` before you choose what to delete, and report anything large outside this skill's targets instead of deleting it.
2. **Delete only what is provably done.** Run `git fetch origin --prune` first. A branch may be deleted only when its work has landed, which one of these proves:
   - **Ancestor:** `git merge-base --is-ancestor <tip> origin/<default>` succeeds.
   - **Merged PR:** for a squash or rebase merge, whose commits are never ancestors of the default branch. The forge reports a PR into the default branch as `MERGED`, and the branch's tip is that PR's head or an ancestor of it. The PR can have another branch name, as with a review checkout, so compare each tip with the heads of all merged PRs, not only with the PR of the same name: `gh pr list -R <owner>/<repo> --state merged --limit 1000 --json number,baseRefName,headRefOid`, then `git fetch origin refs/pull/<pr>/head` and `git merge-base --is-ancestor <tip> <headRefOid>`. A matching title or a similar diff proves nothing, and neither does a closed PR.
3. **Check that nothing else depends on it.** All of these hold too:
   - if the branch exists on the remote, its remote tip equals the local tip. Never fast-forward, reset or force anything to make them match;
   - `git symbolic-ref -q refs/heads/<branch>` exits 1, so the name is an ordinary branch;
   - its worktree, if any, is clean (`git -C <path> status --porcelain` prints nothing), has no rebase, merge or bisect in progress (plain `git -C <path> status` names it, `--porcelain` does not), and is not used by a live process or a running agent.
4. **Delete only after the proof.** Repeat the checks of rule 3 right before you delete. Remove the worktree first with `git worktree remove <path>`, never with `--force`. Then read the tip again, and if it is still the one you proved, delete the branch with `git branch -D <branch>`. `-D` is allowed only here, because `-d` refuses every squash-merged branch. If git refuses either step, for example because the main worktree has the branch checked out or a rebase is using it, keep the item and report it; never delete the ref another way. A detached worktree needs the same proof and checks for its HEAD.
5. **Protect live state.** Never touch production data directories, uncommitted user files, or staged changes that belong to other work. Never kill, renice or stop a process you did not start. Report it and wait.
6. **No wildcards.** Never `rm -rf` a glob. Target exact paths you have checked.
7. **Report.** For each removed item, give the branch or path, the tip SHA, the proof and the command. List what you kept and why, and the space recovered.
