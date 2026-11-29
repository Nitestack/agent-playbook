---
name: safe-cleanup
description: Inventory and remove stale worktrees, merged branches and build caches, sized and confirmed first, never touching unmerged, dirty or live work. Use when disk space is low, worktrees pile up, or PRs have merged and their branches need removing.
---

# Safe Cleanup Protocol

Run this on an **owning executor or the operator, with host access**. A guarded coordinator does not run cleanup: route the request to the named executor.

## Rules
1. **Confirm first for bulk or ambiguous cleanup.** Measure sizes (`du -sh`), sort largest first, show each item's merge status and last-modified time, and get confirmation before deleting anything. An audited-merge deletion also needs the maintenance-window confirmation of "Audited-merge record" in this same step.
2. **Delete only what is provably done.** Run `git fetch origin --prune` first so `origin/<default>` is current. A branch may go only when one criterion below is met and every other condition also holds:
   - **Ancestor criterion:** the local tip, and the remote tip if the branch exists on the remote, are both ancestors of the default branch: `git merge-base --is-ancestor <sha> origin/<default>`.
   - **Merged-PR criterion:** the PR is merged and the local tip equals the PR's merged head SHA exactly. It deletes nothing by itself when the tip is not an ancestor of the default branch.
   - **Audited-merge criterion (squash and rebase merges):** the PR has a merge audit record that passes every check in "Audited-merge record" below. It is the only criterion that deletes a branch whose tip is not an ancestor of the default branch.
   - **Not enough alone:** patch equivalence (`git cherry`, squash detection, matching titles) never proves a branch merged. List such branches for the owner and delete nothing.
   - **Not behind its remote:** if the remote branch exists and its tip differs from the local tip, skip and report it. Do not fast-forward, reset or force anything to make them match.
   - **Not a symbolic ref:** `git symbolic-ref -q refs/heads/<branch>` must exit 1, which means the name is an ordinary branch. Exit 0 means the name is a symbolic ref to another branch: keep the item and report it, whatever its target. Any other status also keeps the item. A deletion through a symbolic name would reach its target, which is not the item being checked.
   - its working tree is clean: `git -C <path> status --porcelain` prints nothing. One exception: a registered CLI review worktree always holds its registry-owned snapshot, the untracked `.playbook-review/` directory. For that worktree only, exclude that path, but only after confirming it is the snapshot the registry records: `playbook-registry.sh show review` must map the worktree root to a `snapshot_root` equal to `<path>/.playbook-review`, and `<path>/.playbook-review/.playbook-snapshot` must hold the same `package_id` as that entry. Then `git -C <path> status --porcelain -- . ':(exclude).playbook-review'` must print nothing. Any other output, including an extra untracked file, keeps the item.
   - no live process runs inside it.
   - **Tip binding:** the branch or worktree tip must equal its expected tip, checked immediately before deleting. The expected tip depends on ownership:
     - **Ticket-owned** items have a ticket lease that records the merged `<sha>`. The tip must equal that recorded SHA.
     - **Items without a lease** (ordinary stale branches or worktrees never tied to a ticket) record their verified tip at inventory, the tip that passed the criteria above. Right before deletion, re-read the tip and delete only if it is unchanged.
     - If the tip has moved, or the name now points at reused work, stop cleanup for that item and report it.
     - Neither merge criterion is relaxed by either case: the tip must still pass the ancestor or merged-PR check.
   - **Already absent** is idempotent success: record it and move on.
   - **Worktrees get the same checks.** This covers standalone worktrees (on a branch) and detached ones. Read the worktree's actual HEAD with `git -C <path> rev-parse HEAD`. For a worktree on a branch, that HEAD is the branch tip, and the branch rules above apply to it. For a detached worktree, the HEAD replaces the branch tip: it must be an ancestor of `origin/<default>` or equal the merged PR head exactly, and it must match the expected tip under Tip binding. In both cases the worktree must be clean and have no live process inside it. A worktree whose HEAD fails a check is skipped and reported. A detached worktree is never removed just because it has no branch to test.

   Delete an ancestor-verified branch with `git branch -d <branch>`. A branch that passes the audited-merge criterion is deleted only by the compare-and-delete in its section below. Never use `-D`, and never change an upstream or another ref to make `-d` pass. If git refuses an ancestor-verified branch, skip the item and report it. A squash-merged branch is the usual refusal: `-d` checks ancestry against the upstream, or against HEAD when the upstream is gone, and a squash commit is not an ancestor. Without a passing audit record, do not delete it. List it for the owner as a handoff with its branch, local tip SHA, PR number, merged head SHA and the evidence that the two are equal. The owner decides; the agent does not fall back to `-D`.

   Remove worktrees with `git worktree remove <path>`, and only after the worktree checks above pass. Never add `--force`. Before removing a worktree that was a worker's, unregister it after the worker's thread has reached a terminal state: `playbook-registry.sh worker remove --branch <branch>` for a T3 Code worker, `worker remove --path <path>` for a CLI one. The T3 form removes the worktree itself, and only when it is still on the branch, has nothing uncommitted or untracked, and every commit of the branch is pushed. Otherwise it exits 1 and keeps the entry and the worktree: report the refusal and keep that item. For a T3 worker, do not run `git worktree remove` on that path afterwards, because the registry has already removed it. The branch is kept. A CLI worker's worktree is removed with `git worktree remove <path>` after `worker remove --path`, under the checks above. A CLI review worktree is removed with `playbook-registry.sh review remove --path <worktree root> --no-force`; check its HEAD against the worktree checks first, and its cleanliness with the snapshot excluded as above. That command first refuses a locked worktree or one holding anything beyond the snapshot, then deletes the snapshot and runs `git worktree remove` without `--force`, which is Git's normal cleanliness check, and touches no branch. Any other untracked or modified file, or a lock, stops the removal: the command then exits 1 and the worktree, its snapshot and its registration all stay. Report the refusal and keep that item. Never run the form without `--no-force` from this skill, because it forces the removal. A T3 review branch is torn down in this order: check its branch against rule 2 first, because the registry removes the worktree before it returns; then run `playbook-registry.sh review remove --branch review/<pr>-<short-head> --keep-branch`, which deletes the snapshot and the worktree and keeps the branch; then delete the branch with `git branch -d` under the rule above. Never run the branch form of `review remove` without `--keep-branch` from this skill: the registry then deletes the branch with `-D` under its own rule. Do not remove a review snapshot's directory by hand.
3. **Protect live state.** Never touch production data directories, uncommitted user files, or staged index entries that belong to unrelated work. Never kill, renice or stop a process you did not start, even one that holds resources on a shared host; report it and wait or ask.
4. **No wildcards.** Never `rm -rf` a glob such as `/tmp/<prefix>*`, which could hit a concurrent run. Target exact paths you have verified.
5. **Report.** For each removed item, record the branch or worktree path, the tip SHA, the criterion met (ancestor, merged-PR or audited-merge) and the exact command used. List what was kept and why, and the space recovered.

## Audited-merge record

`publish-pr` posts this record after its post-merge audit passes (its section 6, step 5). For a squash or rebase merge it is the only merge evidence this skill accepts, because the original head is never an ancestor of the default branch. A merge commit keeps the ancestor criterion and needs no record.

**Where it lives.** As a comment on the PR. Never as a file. The first line is exactly `Merge audit: PASS`, followed by these lines:

```
Merge audit: PASS
PR: #<pr>
Method: <squash|rebase>
Head: <H>
Base: <P>
Landed: <M>
Tree: <T>
```

`H` is the reviewed head, `P` the default-branch tip the PR was approved against, `M` the landed commit (`mergeCommit.oid`), and `T` the tree that `M` and `H` must share. Every OID is 40 lowercase hex characters.

**Who wrote it.** Only a comment whose author passes the trusted-author rule of `publish-pr` section 3A, check 1: the operator's account or the coordinator's account. A comment from anyone else is ignored, even when its text is identical.

**Maintenance window (required for checks 8 and 9).** Checks 8 and 9 move a ref and remove a worktree, so they run only inside a maintenance window that the operator confirms in the cleanup confirmation step (rule 1). The operator's confirmation must state, for this repository, that no agent session, worktree checkout or ref writer is active from the start of check 8 until the listing after check 9's deletion has been read. An agent cannot supply that confirmation, and a confirmation from an earlier run does not carry over. The report quotes the operator's confirmation in the operator's own words. Without that explicit confirmation the item is KEEP. It goes to the owner as a handoff.

**Checks.** Read the PR in one call with `gh pr view <pr> -R <owner>/<repo> --json state,headRefOid,mergeCommit,baseRefName,comments`, and keep that output in a file in a new empty directory. Run that call with `GH_HOST=<host>` set, where `<host>` is the host of the item's PR URL (`https://<host>/<owner>/<repo>/pull/<pr>`, derived as `publish-pr` section 1 says), so it reads the PR on the forge the merge landed on. An item with no PR makes no `gh` call; any host it needs is the target repository URL `https://<host>/<owner>/<repo>`, as `publish-pr` section 1 defines. Take the trusted comments whose first line is `Merge audit: PASS`. Every check must pass. A failure keeps the item and reports the check that failed:
1. **One record, consistent.** At least one trusted record exists, and all of them agree on `Method`, `Base`, `Landed`, `Tree` and `Head`. Zero records, or any disagreement, keeps the item.
2. **Shape.** `PR:` names this item's PR. `Method` is `squash` or `rebase`. `Head`, `Base`, `Landed` and `Tree` are each 40 lowercase hex characters.
3. **Merged at the recorded head and landing.** This predicate, judged by the exit status of `jq -e` on the file from the one read above, must succeed:
   ```
   jq -e --arg head '<Head>' --arg landed '<Landed>' --arg base '<default>' '.state == "MERGED" and .headRefOid == $head and .mergeCommit.oid == $landed and .baseRefName == $base' <file>
   ```
   It refuses a record whose `Landed` is not the forge's `mergeCommit.oid`, a PR merged into any branch other than `<default>`, an open PR, and a head that moved.
4. **Tip binding.** `Head` equals the item's expected tip from rule 2, the lease's merged SHA for a ticket-owned item or the verified inventory tip otherwise. The local branch tip, read immediately before deletion, also equals `Head`. If the remote branch exists, its tip equals `Head` too.
5. **Landed on the default branch.** `git merge-base --is-ancestor <Landed> origin/<default>` exits 0.
6. **Base shape.** `git merge-base --is-ancestor <Base> <Landed>` exits 0. For a squash, `git rev-list --parents -n 1 <Landed>` prints exactly two OIDs, `<Landed>` and then `<Base>`. For a rebase, `git rev-list --parents <Base>..<Landed>` prints only lines with exactly two OIDs, and `git rev-list --count <Base>..<Landed>` equals `git rev-list --count <Base>..<Head>`, which must be greater than zero.
7. **Tree equality, recomputed.** `git rev-parse <Landed>^{tree}` and `git rev-parse <Head>^{tree}` print the same OID, and that OID equals `Tree`. This is the decisive check for both methods, and safe-cleanup runs it itself rather than trusting the record's text.
8. **Holders, inventory and inactive worktrees.** Select the holders by branch only: the worktrees whose `git worktree list --porcelain` entry has `branch refs/heads/<branch>`. Never select by SHA. A worktree at `Head` on another branch, or detached at `Head`, is not this item's and is left alone. Each holder's path must appear in this item's inventory (rule 1), and each must pass the worktree checks of rule 2: clean, no live process, HEAD equal to `Head`. A holder that passes is removed. Remove it with `git worktree remove <path>` before the next step. A holder outside the inventory, or one that fails a check, keeps the item.
9. **Compare-and-delete, then re-check.** Inside the maintenance window, immediately before deleting, `git symbolic-ref -q refs/heads/<branch>` must exit 1 (the name is not symbolic, as the rule 2 refusal requires), and `git rev-parse --verify refs/heads/<branch>` must print `<Head>`. Then:
   - Run `git update-ref --no-deref -d refs/heads/<branch> <Head>`. Git deletes the ref only while it still holds `<Head>`, so a tip that moved in between is refused. `--no-deref` deletes the name itself and never a symbolic target. Git does not refuse this deletion when a worktree has the branch checked out, so the next step checks for that.
   - Run `git worktree list --porcelain`. If it exits non-zero, or any line reads `branch refs/heads/<branch>`, a checkout came in after check 8, or the listing is unknown. Put the ref back with `git update-ref --no-deref refs/heads/<branch> <Head> ""`, which creates it only while it is absent, and keep the item. If that restore is refused, the name now points at other work: stop and report to the owner the `Head`, the tip now on the name and the holder path.
   - Limit of this sequence: plain git has no lock that a checkout honours, so no listing can prove exclusive access. The listing undoes every checkout that completed before it, so the delete and the relist are a second line of defence. They do not exclude a checkout that resolved the branch at `Head` and has not yet written its HEAD. The maintenance window excludes that writer, because the operator's confirmation says no checkout is active. If a worktree is nonetheless left on an unborn branch, its files and `Head` are intact, the report names `Head`, and the owner restores it with `git branch <branch> <Head>`.
   - Why not `git branch -d`: it refuses a branch checked out in any worktree, but it also needs ancestry, which a squash never has. The force form is forbidden. `git update-ref --no-deref -d` is the one deletion here that checks an expected old value without forcing, and git accepts it for a checked-out branch, so this path replaces that refusal with the listing above.
   Any refusal keeps the item and is reported.

**Judging output.** A command whose output is the evidence (a printed OID, a tree, a count, a parent list, the `gh` JSON, the worktree listing) passes only when it succeeds and prints that evidence. A quiet predicate or a mutation (`git merge-base --is-ancestor`, `jq -e`, `git update-ref`, `git worktree remove`) passes on exit status 0 alone and prints nothing when it passes. Any other exit status keeps the item. `git -C <path> status --porcelain` passes only when it prints nothing.

The audited path deletes only the local branch, as the ancestor path does. It deletes no branch with a forced branch command, and it never passes `--force` to `git worktree remove`.

**Report.** For each deletion, record the PR, the URL of the record's comment, the criterion (audited-merge), `Head`, `Landed`, the exact `update-ref` command with the value it verified, the worktree listing that followed it, and the operator's maintenance-window confirmation quoted. A restore is reported as a kept item with its `Head`.
