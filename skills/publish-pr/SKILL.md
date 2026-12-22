---
name: publish-pr
description: Publish one green PR that has a review verdict on its exact head. Land it through the repository's merge queue if it has one, otherwise squash-merge it with the expected head SHA, confirm it is MERGED, then clean up. Use when a PR is approved and green and needs to land.
---

# Publish PR

Publish a reviewed PR without changing what was reviewed. Land exactly the head that was approved, or stop.

## Preconditions

Check these against live state, and stop at the first one that fails:

1. The PR is open and its head is the exact expected SHA (a full 40-character SHA). Never accept a branch name or `HEAD` as the input.
2. CI is green on that head.
3. A verdict comment with `Verdict: APPROVE` names that head SHA, directly or as a carry-over (below), and it is the newest verdict for that head. A later `REQUEST_CHANGES` for the same head blocks the publish.
4. The publisher is the orchestrator or a dedicated publish run. Workers never merge.

Use the PR's own host and repository, from its URL. Never use a different default forge.

## Route the PR

- If the PR is not mergeable because the base has moved and it conflicts, send it to `rebase-and-fix`. Do not rebase it here.
- A PR with a failing check or a `REQUEST_CHANGES` verdict on its head does not publish. Route it back to review or to `rebase-and-fix`.

## Carry-over after a clean rebase

An `APPROVE` on the old head carries over to the rebased head when all of these hold:

- the newest verdict on the old head is `APPROVE`; a later `REQUEST_CHANGES` on it blocks the carry-over;
- the rebase had no conflicts, and no commit was added, removed or edited;
- `git range-diff <old_base>..<old_head> <new_base>..<new_head>` marks every commit as identical (`=`);
- no file changed on the default branch between the two bases is also changed by the PR (compare `git diff --name-only <old_base> <new_base>` with `git diff --name-only <new_base> <new_head>`);
- the default branch's changes touch nothing the PR's code reads, calls or is configured by, such as a shared module, a schema or a configuration file. Disjoint file lists alone do not show this. If in doubt, review again.

If they hold, post one PR comment whose first line is `Verdict: APPROVE`, followed by `Head: <new head SHA>`, `Carried over from: <old head SHA>`, and the range-diff, file-overlap and dependency check results. If any condition fails, the new head needs a new review. CI and the merge queue still run on the new head. An approval the forge ties to a head, such as a required approving review, does not carry over.

## Merge

- **Merge queue exists:** enqueue with the expected head SHA, so the forge refuses to queue a head that moved:

  ```bash
  gh pr merge <pr> -R <owner>/<repo> --auto --match-head-commit <expected_head_sha>
  ```

  Then read the PR's head SHA again (`gh pr view <pr> -R <owner>/<repo> --json headRefOid`). If it is not the approved SHA, withdraw the PR from the queue, verify it, and stop. The queue rebases and checks the approved head, so never merge it directly. Withdraw by the case that applies:
  - **Queued** (`isInMergeQueue` is true): dequeue it with the GraphQL mutation, using the PR's node ID (`gh pr view <pr> -R <owner>/<repo> --json id`). `gh pr merge --disable-auto` does not work here: it refuses a queued PR and leaves the entry in place.

    ```bash
    gh api graphql --hostname <host> -f query='mutation($id:ID!){dequeuePullRequest(input:{id:$id}){mergeQueueEntry{id}}}' -f id=<PR node id>
    ```

  - **Auto-merge armed, not queued** (required checks have not passed yet): `gh pr merge <pr> -R <owner>/<repo> --disable-auto`.

  Verify the withdrawal. `isInMergeQueue` must be `false`, `autoMergeRequest` must be `null`, and `state` must not be `MERGED`: a withdrawal can race a merge already in progress and still look successful. Pass the PR's forge host as `<host>` to every `gh api` call, since it takes no `-R`:

  ```bash
  gh api graphql --hostname <host> -f query='query($id:ID!){node(id:$id){... on PullRequest{isInMergeQueue}}}' -f id=<PR node id>
  gh pr view <pr> -R <owner>/<repo> --json autoMergeRequest,state
  ```

  If the PR is still queued or auto-merge is still armed, stop and report it to the owner. Never retry blindly. If it is `MERGED`, report at once that an unapproved head landed and have that head reviewed.

- **No merge queue:** squash-merge with the expected head SHA, so the forge refuses the merge if the head moved:

  ```bash
  gh pr merge <pr> -R <owner>/<repo> --squash --match-head-commit <expected_head_sha>
  ```

  Use `--squash` only. Never use `--rebase` or `--merge`, even when the repository allows them. A repository with no merge queue that does not allow squash merges cannot use this skill. Stop and tell the owner; `bootstrap-repo` reports the same case.

- Never pass `--admin` or any other bypass flag. Never merge by hand in the forge UI.
- Do not delete branches here. Cleanup is a separate step.

## Confirm

Check that the PR reads `MERGED` (`gh pr view <pr> -R <owner>/<repo> --json state,mergeCommit`). If it is still open or queued, wait for the queue or the forge, then check again. If it did not land, stop and report to the owner. Never retry a merge blindly.

## Clean up

Once the PR is `MERGED`, close its linked issues and remove its worktree and branch with `safe-cleanup`, which applies its own checks.
