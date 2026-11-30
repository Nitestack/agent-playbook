---
name: publish-pr
description: Publish one green PR that has a review verdict on its exact head. Land it through the repository's merge queue if it has one, otherwise merge it with the repository's recorded method and the expected head SHA, confirm it is MERGED, then clean up. Use when a PR is approved and green and needs to land.
---

# Publish PR

Publish a reviewed PR without changing what was reviewed. Land exactly the head that was approved, or stop.

## Preconditions

Check these against live state, and stop at the first one that fails:

1. The PR is open and its head is the exact expected SHA (a full 40-character SHA). Never accept a branch name or `HEAD` as the input.
2. CI is green on that head.
3. A verdict comment with `Verdict: APPROVE` names that head SHA, and it is the newest verdict for that head. A later `REQUEST_CHANGES` for the same head blocks the publish.
4. The publisher is the orchestrator or a dedicated publish run. Workers never merge.

Use the PR's own host and repository, from its URL. Never use a different default forge.

## Route the PR

- If the PR is not mergeable because the base has moved and it conflicts, send it to `rebase-and-fix`. Do not rebase it here.
- A PR with a failing check or a `REQUEST_CHANGES` verdict on its head does not publish. Route it back to review or to `rebase-and-fix`.

## Merge

With no merge queue, use the merge method that `AGENTS.md` records for the repository: `squash`, `rebase` or `merge`, as `bootstrap-repo` chose it.

- **Merge queue exists:** enqueue with the expected head SHA, so the forge refuses to queue a head that moved:

  ```bash
  gh pr merge <pr> -R <owner>/<repo> --auto --match-head-commit <expected_head_sha>
  ```

  Then read the PR's head SHA again. If it is not the approved SHA, dequeue the PR (`gh pr merge <pr> -R <owner>/<repo> --disable-auto`) and stop. The queue rebases and checks the approved head, so never merge it directly.
- **No merge queue:** merge with the recorded method and the expected head SHA, so the forge refuses the merge if the head moved:

  ```bash
  gh pr merge <pr> -R <owner>/<repo> --<method> --match-head-commit <expected_head_sha>
  ```

  Replace `<method>` with `squash`, `rebase` or `merge`.

- Never pass `--admin` or any other bypass flag. Never merge by hand in the forge UI.
- Do not delete branches here. Cleanup is a separate step.

## Confirm

Check that the PR reads `MERGED` (`gh pr view <pr> -R <owner>/<repo> --json state,mergeCommit`). If it is still open or queued, wait for the queue or the forge, then check again. If it did not land, stop and report to the owner. Never retry a merge blindly.

## Clean up

Once the PR is `MERGED`, close its linked issues and remove its worktree and branch with `safe-cleanup`, which applies its own checks.
