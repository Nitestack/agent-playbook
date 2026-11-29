---
name: publish-pr
description: Publish one approved, green PR to the protected default branch with `gh pr merge` under an exact-head guard. Refuse any merge without a verdict record for the exact head whose Reviewer and Severity bar lines match the trusted policy. Confirm MERGED, audit the landed content, then clean up. Use when a PR is approved and green and needs to land, or when a publish stops because the default branch moved (the PR then goes to rebase-and-fix).
---

# Publish PR Protocol

Publish a reviewed PR and never change what was reviewed. The only publish path is `gh pr merge`, which is the forge merge API with a head guard. Forges rewrite SHAs when they rebase or squash, so the landed commits can differ from the approved ones. The post-merge audit (`references/pr-merge-path.md` section 3) checks what landed. A publish lands exactly the approved head or stops.

## 1. Exact Inputs Only
Require these as full 40-character lowercase OIDs and names: `pr`, `expected_base_oid`, `expected_head_oid`, `host`, `branch`, `worktree_path`. Never accept a mutable ref (`HEAD`, a bare branch name) as an input.

## 2. Who Publishes
Only the publisher runs this skill. At Tier 1 that is the operator, or a dedicated publish run. Workers never merge. If the project provides an audited publish script, call it with the validated tuple and never bypass it. Never merge by hand in the forge UI.

## 3. Pre-Publish Invariants (Fail Closed)
Stop at the first failed check:
1. **Reconcile first.** Resolve any unfinished publish record for this PR (section 7).
2. **Writer freeze.** No implementer or fixer may be writing to the PR branch.
3. **Shape.** The PR is `OPEN`, targets the default branch, has `headRefOid == expected_head_oid`, has `expected_base_oid` as an ancestor of the head, and has no merge commits.
4. **Base moved?** If the live default branch has moved past `expected_base_oid`, do not rebase here. Route the PR as `NEEDS_REBASE` (section 5).
5. **Signatures.** Every commit in `expected_base_oid..expected_head_oid` passes `git verify-commit`.
6. **Gate provenance.** Run `git diff --no-renames --name-only -z <base> <head>`. If any CI, gate, policy, lint, ignore, lockfile or toolchain file changed, require the project's gate-owner approval on the exact head, and remember it for section 3A's row choice.
7. **Independent review.** Approval evidence exists for the exact `(pr, expected_base_oid, expected_head_oid)`: a current `APPROVE` (section 3A), a `DELTA_RE_REVIEW` approval from a fresh reviewer on that tuple, or a `Verdict: CARRY_FORWARD` record that re-verifies and passes the content rule of section 3A, check 5. Every approval used for publishing, whether full, delta, or the source of a carry-forward, must pass section 3A (trusted author, exact tuple, Reviewer and Severity bar validation, newest-verdict precedence). A carry-forward uses its separate section 3A CARRY_FORWARD schema. No approval may come from a handoff file alone. For a carry-forward, re-check with the FULL-first predicate of `rebase-and-fix` section 4: the rebase was clean and no gate-defining path changed; the base delta `B` is disjoint from the PR's paths `P` and lies inside the declared docs-only paths (none declared means no carry-forward); and the ordered `git patch-id --verbatim` values of the old and new series are equal and non-empty. Any failure needs a full re-review.
8. **Project checks.** The `Required checks:` line of `docs/review-policy.md` on the default branch (the default-branch read below) lists the checks. Each must be `success` on `expected_head_oid`. An empty list while the project declares CI: stop.
9. **Merge method and rules.** Section 4.

**Default-branch read.** Every read of `docs/review-policy.md` from the default branch in this skill (the Required checks line, the reviewer row, the bar and the content rule) runs `git -C "<worktree>" fetch origin +refs/heads/<default>:refs/remotes/origin/<default>` (`<worktree>` is the `worktree_path` input), then runs `git -C "<worktree>" rev-parse --verify origin/<default>` and `git -C "<worktree>" rev-parse --verify FETCH_HEAD` as two separate commands, requires the two printed OIDs to be equal, and reads only `git -C "<worktree>" show <oid>:docs/review-policy.md`, with the printed OID typed in literally. It never re-resolves FETCH_HEAD or `origin/<default>` after that comparison. A failed fetch, a mismatch or a failed read refuses the publish. A failed read is never read as an absent line or row.

## 3A. Verdict Record on the PR
Read the PR's comments yourself (`gh pr view <pr> --json comments`), keeping each comment's `id`, `url`, author login, `createdAt` and `body`. A verdict comment is identified by its `id` or its canonical `url`, whichever the host returns, and never by its body. The coordinator posts each verdict verbatim (`blind-review` section 5) with `playbook-registry.sh record verdict-comment`, on every host, and the coordinator's own readback (`orchestrate`, section 4, step 4) is no substitute for this one: this section reads it again before publishing, whatever posted it. Accept a `Verdict: APPROVE` comment only if all of these hold:
1. **Trusted author.** Its author is the operator's account or the coordinator's account.
2. **Exact tuple.** Its `Tuple:` line names this PR and `expected_base_oid..expected_head_oid`.
3. **Final approval.** Its `Verdict:` line is `APPROVE`, not provisional. An owner's accept of a finding never turns a `REQUEST_CHANGES` into an approval (`rebase-and-fix` section 2b).
4. **Reviewer matches the trusted policy.** Its `Reviewer:` line, without the parenthesised route, equals the matching row of `docs/review-policy.md` on the default branch (the default-branch read above; the gate-defining row when section 3 item 6 found a gate-defining path, otherwise the standard row). Alternatively it equals the owner's recorded substitute: a comment by the operator's account that names the same provider, model and effort and this tuple, created no later than the verdict.
5. **Severity bar matches.** Its `Severity bar:` line has the value and source that publish-pr resolves now (below). For a direct `APPROVE`, after a bar change, an approval issued before the change does not count: it counts only if its comment was posted after the owner's bar-change comment on this PR (`Resolving the bar` below, compared by each comment's `createdAt` from the read above), and it is a final `APPROVE` on the current exact tuple, issued under the changed bar (`rebase-and-fix` section 2b). A `CARRY_FORWARD` also has to pass the **content rule**, which is date-free and is stated verbatim here, in the carry-forward validation below, in `rebase-and-fix` section 4, in `blind-review` section 5 and in the blueprint: **Carry-forward is allowed only if the `Severity bar` line of the review policy is identical in the source tuple's base, the target tuple's base and the current default branch, and the source verdict's `Severity bar` line names that same bar. Otherwise the target tuple needs a fresh review. If any of these reads fails, refuse carry-forward.** The three lines are read with `git show <oid>:docs/review-policy.md` for each tuple base, and with the default-branch read for the current default branch. The `Severity bar` line is the one line that begins `- **Severity bar.**`: no such line means the line is absent, and two or more such lines is a failed read. Two absent lines are identical, since both mean `MED`. No commit date or PR `createdAt` takes part in the content rule.
6. **Read scope.** It has a `Read scope:` line.
7. **Newest verdict.** It is the newest verdict for this head. A later `REQUEST_CHANGES` or `BLOCKED` for that head blocks the merge, and so does a later `BLOCKED` that the coordinator posted after a snapshot check failed.

**Resolving the bar (fail closed).** Take the `Severity bar` line from `docs/review-policy.md` on the default branch (the default-branch read above): its value, or `MED` when the line is absent. A recorded owner decision that changes the bar overrides it: a comment by the operator's account on this PR that names the decision id and the value. The source is then that decision id, or `default` when neither sets a value, or `docs/review-policy.md@<sha>` for the policy. For a policy source, `<sha>` must be an ancestor of `origin/<default>` whose policy file carries the same value. If the policy cannot be read, the line is ambiguous, or the decision cannot be found, refuse. Accepting an individual finding (`rebase-and-fix` section 2b) is not a bar change: it never alters the resolved bar, so a verdict whose blocking finding is still at that bar blocks the publish.

A `Verdict: CARRY_FORWARD` comment is accepted only if it passes check 1, its `Tuple:` is the exact current tuple, its `From:` link names a comment that passes checks 1 to 7 for the old tuple as the newest verdict there, and section 3's check 7 re-verifies its `Evidence:`. The source approval must pass the reviewer and bar checks (4 and 5) like any other approval. The content rule of check 5 decides the carry-forward, and it is stated verbatim again here: **Carry-forward is allowed only if the `Severity bar` line of the review policy is identical in the source tuple's base, the target tuple's base and the current default branch, and the source verdict's `Severity bar` line names that same bar. Otherwise the target tuple needs a fresh review. If any of these reads fails, refuse carry-forward.** A refused carry-forward is not a publish: the PR goes to a fresh full review (`rebase-and-fix` section 4). A later `REQUEST_CHANGES` or `BLOCKED` on either tuple voids the carry-forward.

If no comment passes, refuse with `no verdict record for <expected_head_oid>`. Route the PR to the coordinator for a review of its current head.

## 4. Merge Method and Rule Check
- **Method.** Use the one concrete method that `docs/orchestration.md` ("Merge method") records: `--rebase`, `--squash` or `--merge`. Never substitute one. The forge refuses a method the repository does not allow, which is a stop.
- **Rules.** `gh api repos/<owner>/<repo>/rules/branches/<default>` must succeed and return an array. A `merge_queue` rule stops the publish: a queue rebases the approved head. A failed or malformed read also stops.
- **Never** pass `--auto`, `--admin`, or any other bypass.

## 5. Non-Blocking NEEDS_REBASE Routing
`NEEDS_REBASE` is a routing outcome, not a queue failure:
1. Release this PR's publish lock and record `NEEDS_REBASE` with the old and current base OIDs.
2. Launch a new `rebase-and-fix` child for the PR on its host, with its full brief as the launch message. Never message a running child to change its task.
3. Keep publishing the other approved PRs. One blocked PR never stalls the queue.

## 6. Publish, Confirm and Clean Up
1. **Intent.** Reconcile any unfinished record (section 7). Then record `INTENT` with the method, the verdict comment's `id` or canonical `url`, the rule types read and the pre-merge base tip, which must equal `expected_base_oid`.
2. **Re-check.** Re-run section 3 items 2 to 8 and section 3A against live state. Do not re-run item 1, because it would now see this record's own `INTENT`.
3. **Re-read the base immediately before the merge.** `baseRefName` is `<default>`; the live tip of `<default>` and the PR's `baseRefOid` both equal `expected_base_oid`; `headRefOid` equals `expected_head_oid`; the state is `OPEN`. Any other value stops. If only the base moved, route `NEEDS_REBASE`.
4. **Merge.** Immediately before this command, repeat the section 4 rules read as part of the final live recheck: `gh api repos/<owner>/<repo>/rules/branches/<default>` must succeed and return an array with no `merge_queue` rule. Any `merge_queue` rule, or a failed or malformed read, stops the publish (section 4).
   ```bash
   gh pr merge <pr> -R <owner>/<repo> --<rebase|squash|merge> --match-head-commit <expected_head_oid>
   ```
   `gh` calls the forge merge API. `--match-head-commit` makes the forge refuse the merge if the head moved; that verdict is then void, and the PR goes to the coordinator. Do not pass `--auto` or `--admin`. Do not pass `--delete-branch`: cleanup is separate. A non-zero exit, a queue or auto-merge outcome, or a `405` from a missing required check or approval stops the publish and goes to the owner.
   If the call nevertheless reports the PR as queued, dequeue it. `gh pr merge --disable-auto` only cancels auto-merge and does not dequeue. Look up the PR node ID with `gh pr view <pr> -R <owner>/<repo> --json id`, then run the GraphQL `dequeuePullRequest` mutation: `gh api graphql -f query='mutation($id: ID!) { dequeuePullRequest(input: {id: $id}) { clientMutationId } }' -F id=<node-id>`. Confirm the PR is no longer queued, then stop and file an incident report to the owner. Never retry blind.
5. **Confirm.** `gh pr view <pr> -R <owner>/<repo> --json state,mergeCommit` must show `state` `MERGED`. If it is still `OPEN` or queued, stop and report. Re-poll up to three times, three seconds apart, for forge lag before you conclude that. Then run the post-merge audit (`references/pr-merge-path.md` section 3). Record the landed SHA and each check's result in the publish record.
6. **Clean up.** Close the record `PUBLISHED`, delete the merged branch, remove the clean merged worktree (`safe-cleanup`), and confirm the linked issues closed.

**What the guard covers.** The head guard is exact. The target branch tip is not guarded atomically: GitHub checks the head, not the base, so a push to the base between step 3 and step 4 is not refused. Step 3 narrows that window; the audit in step 5 detects a landing on a moved base or on another branch. Any mismatch is an incident report to the owner, never a silent pass. Never revert or retry blind.

## 7. Reconciling an Unfinished Record
A record with an `INTENT` and no close is open. Reconcile it before any new publish of the same PR:
1. **Landing confirmed** (the PR is `MERGED` and the audit in 6.5 passes): close `PUBLISHED`, then finish 6.6.
2. **Nothing landed** (the default branch is still at `expected_base_oid`, the PR is at `expected_head_oid`, and it is not merged): recheck sections 3 and 4, then retry under a fresh intent record.
3. **Base moved or conflicts, nothing landed:** do not merge. Route `NEEDS_REBASE`.
4. **Anything else, or contradictory evidence,** including a `MERGED` PR whose audit fails: stop and report to the owner. Never retry blind.
