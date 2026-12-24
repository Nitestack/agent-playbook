---
name: publish-pr
description: Publish one green PR that has a review verdict on its exact head. Land it through the repository's merge queue if it has one, otherwise squash-merge it with the expected head SHA, confirm it is MERGED, then clean up. Use when a PR is approved and green and needs to land.
---

# Publish PR

Land exactly the head that was approved, or stop. Only the orchestrator or a dedicated publish run merges; workers never do.

## Preconditions

Check these against live state, on the PR's own host and repository from its URL, and stop at the first one that fails:

1. The PR is open and its head is the exact expected SHA (a full 40-character SHA, never a branch name or `HEAD`).
2. CI is green on that head. If the PR says that the full gate is still open, a comment on the PR shows the orchestrator's run of it green on that head too.
3. The newest verdict comment for that head is `Verdict: APPROVE` and names it, directly or as a carry-over (below).
4. The repository's own landing rules hold, read from its agent instructions and the documents they name on the default branch. Compare the PR's changed files with them: often a change to CI, the gate or the agent instructions needs the owner's approval. If the rules require it and it is missing in the form and for the head they name, ask the owner for exactly this change; a reviewer's `APPROVE` does not replace it.

A failing check or a `REQUEST_CHANGES` goes back to review or to `rebase-and-fix`. A PR that conflicts with its base goes to `rebase-and-fix`; do not rebase it here.

## Carry-over after a clean rebase

An `APPROVE` on the old head carries over to the rebased head when all of these hold:

- it is the newest verdict on the old head;
- the rebase had no conflicts, and `git range-diff <old_base>..<old_head> <new_base>..<new_head>` marks every commit as identical (`=`);
- no file changed on the default branch between the two bases is also changed by the PR (compare `git diff --name-only <old_base> <new_base>` with `git diff --name-only <new_base> <new_head>`);
- the default branch's changes touch nothing the PR's code reads, calls or is configured by, such as a shared module, a schema or a configuration file. Disjoint file lists alone do not show this. If in doubt, review again.

Then post one PR comment whose first line is `Verdict: APPROVE`, followed by `Head: <new head SHA>`, `Carried over from: <old head SHA>` and the results of the checks above. Otherwise the new head needs a new review. CI and the merge queue still run on the new head, and an approval that the forge itself ties to a head does not carry over.

## Merge

Never pass `--admin` or another bypass flag, never pass `--delete-branch`, since cleanup is a separate step, and never merge by hand in the forge UI.

- **No merge queue:** squash only, whatever else the repository allows. If it does not allow squash merges, stop and tell the owner.

  ```bash
  gh pr merge <pr> -R <owner>/<repo> --squash --match-head-commit <expected_head_sha>
  ```

- **Merge queue:** enqueue the approved head, and never merge past the queue. Then read `headRefOid` again; if it is not the approved SHA, withdraw the PR and stop.

  ```bash
  gh pr merge <pr> -R <owner>/<repo> --auto --match-head-commit <expected_head_sha>
  ```

### Withdraw from the queue

- **Queued** (`isInMergeQueue` is true): `gh pr merge --disable-auto` leaves a queued PR in place, prints only a warning and still exits 0. Dequeue it by its node ID (`gh pr view <pr> -R <owner>/<repo> --json id`):

  ```bash
  gh api graphql --hostname <host> -f query='mutation($id:ID!){dequeuePullRequest(input:{id:$id}){mergeQueueEntry{id}}}' -f id=<PR node id>
  ```

- **Auto-merge armed, not queued yet:** `gh pr merge <pr> -R <owner>/<repo> --disable-auto`.

Then verify: `isInMergeQueue` is `false`, `autoMergeRequest` is `null`, and `state` is not `MERGED`, since a withdrawal can race a merge and still look successful.

```bash
gh api graphql --hostname <host> -f query='query($id:ID!){node(id:$id){... on PullRequest{isInMergeQueue autoMergeRequest{enabledAt} state}}}' -f id=<PR node id>
```

If it is still queued or armed, stop and report it to the owner instead of trying again. If it is `MERGED`, report at once that an unapproved head landed, and have that head reviewed.

## Confirm and clean up

Check that the PR reads `MERGED` (`gh pr view <pr> -R <owner>/<repo> --json state,mergeCommit`). If it is still open or queued, wait and check again. If it did not land, or a merge command failed, read the live state and report it to the owner; never retry a merge blindly.

Once it is `MERGED`, close its linked issues and remove its worktree and branch with `safe-cleanup`.
