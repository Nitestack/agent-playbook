---
name: publish-pr
description: Publish one approved, green PR to the protected default branch. Land it through the PR merge API with an exact-head guard by default. Use an exact-SHA compare-and-swap push only when the default-branch policy records `Publish path: direct-push` and the effective rules are on the allowlist. Refuse any merge without a verdict record for the exact head, audit the landed content, then clean up. Use when a PR is approved and green and needs to land, or when a publish stops because the default branch moved (the PR then goes to rebase-and-fix).
---

# Exact-SHA PR Publish Protocol

Publish a reviewed PR without changing its reviewed content. The publish lands exactly the approved head or stops. It never merges a head that has no verdict record on the PR. Path B is the default: the forge merges the PR under a head guard, and may rebase or squash the approved commits (section 3 sets the only exception). Path A pushes the approved commits by compare-and-swap and changes no SHA. It runs only when section 2A selects it.

## 1. Exact Inputs Only
Require all of these as full 40-character lowercase OIDs and names:
- `pr`, `expected_base_oid`, `expected_head_oid`
- `host`, `branch`, `worktree_path`

Never accept a mutable ref (`HEAD`, a bare branch name) as a publish input.

## 2. Use the Project Publisher
Only the publisher runs this skill and pushes or merges. At Tier 2 that is the one publisher identity; workers hand it their branch and SHAs and never push themselves.

At Tier 1, landing defaults to **operator-owned**: the operator lands the PR, or a dedicated publish run does. Use a dedicated exact-head publisher only once it is configured **and** writes a durable intent record. A guarded worker never pushes or merges: the worker guard refuses pushes to protected branches.

If the project provides an audited publish script or broker, call it with the validated tuple and read its exit code and log. Never bypass it. Never click the forge's merge buttons by hand. The REST merge in section 6B is the only forge-side merge.

## 2A. Choose the Path
**Path B (section 6B) is the default for every repo.** Use Path A (section 6A) only when both hold:
1. **Owner policy.** The default branch's `docs/review-policy.md`, read from `origin/<default>` and never from the PR branch, contains the line `Publish path: direct-push`. This is an owner decision. Any other value, a missing file or an unreadable file selects `pr-merge`.
2. **Effective rules.** `rules/branches/<default>` succeeds and returns an array of `{type, parameters}` objects, and every `type` is one of `deletion`, `non_fast_forward`, `required_linear_history` or `creation`. The command is in `references/pr-merge-path.md` section 1.

Any read failure, malformed response, other rule type or doubt selects Path B. Stop and escalate when a `merge_queue` rule applies: a queue rebases the approved head, and the merge endpoint does not support queues.

Record the chosen path, the rule types read and the verdict comment ID in the publish record.

**Merge method (Path B).** Use the method that `docs/orchestration.md` ("Merge method") documents, unchanged. The forge refuses a method the repository does not allow, which is a stop (section 6B.4). Never substitute another method.

## 3. Pre-Publish Invariants (Fail Closed)
Stop at the first failed check:
1. **Reconcile first.** Resolve any unfinished publish record for this PR with the rules in section 7 before starting a new one.
2. **Writer freeze.** No implementer or fixer may be writing to the PR branch.
3. **Shape.** The PR is `OPEN`, targets the default branch, has `headRefOid == expected_head_oid`, has `expected_base_oid` as an ancestor of `expected_head_oid`, and has no merge commits.
4. **Base moved?** If the live default branch has moved past `expected_base_oid`, **do not rebase here**. Release the publish lock and route the PR as `NEEDS_REBASE` (section 5).
5. **Signatures.** Every commit in `expected_base_oid..expected_head_oid` passes `git verify-commit`.
6. **Gate provenance.** Run `git diff --no-renames --name-only -z <base> <head>`. If any CI, gate, policy, lint, ignore, lockfile or toolchain file changed, require the project's gate-owner approval on the exact `expected_head_oid`. Remember the result: section 3A uses it to pick the policy row.
7. **Independent review.** Approval evidence exists for the exact `(pr, expected_base_oid, expected_head_oid)`, in one of these forms:
   - a current `APPROVE` for that tuple, or
   - a `DELTA_RE_REVIEW` approval from a fresh reviewer that names the exact new tuple, or
   - for a `MECHANICAL_CARRY_FORWARD`, a `Verdict: CARRY_FORWARD` record (`blind-review` section 5).

   Re-verify a carry-forward yourself with the same FULL-first predicate as `rebase-and-fix` section 4, in order:
   - no `FULL_HEAD_RE_REVIEW` trigger applies: the rebase was clean, and no gate-defining path changed (CI, build, lint, ignore, lockfile, toolchain, agent-instruction, policy or migration paths);
   - the base delta `B` is disjoint from the PR's paths `P` (`B ∩ P = ∅`) and lies strictly within the project's declared docs-only paths; with none declared, carry-forward is not available;
   - the old tuple's newest trusted verdict is a final `APPROVE` (section 3A checks 1 to 5, with no later `REQUEST_CHANGES` or `BLOCKED` for that tuple), and the ordered per-commit `git patch-id --verbatim` values of the old and new series are equal and non-empty.

   If any check fails, the PR needs a full review. Reviews and records for other tuples do not count. The approval must also be visible on the PR as a verdict record that passes section 3A.
8. **Project checks.** The `Required checks:` line in the default branch's `docs/review-policy.md` lists the project's checks. Every one must be `success` on the exact `expected_head_oid`. An empty list while the project declares CI: stop. On Path B the forge enforces its own required checks: the merge endpoint refuses with `405` when one is not met, which is a stop. Do not try to enumerate them. On Path A no forge check runs, so the listed checks are the only gate and must all be green.

**Forge rewrite exception (the only one).** Path A never changes a SHA: it pushes every commit unchanged, and ancestry proves the landing. Path B's forge merge may rebase or squash the approved commits, so the landed SHAs differ. That rewrite is allowed only through Path B, and only when the post-merge audit in `references/pr-merge-path.md` section 3 passes. No other step rebases an approved head.

## 3A. Verdict Record on the PR
Before any merge, read the PR's comments yourself (`gh pr view <pr> --json comments`). The coordinator posts each verdict verbatim as a PR comment (`blind-review` section 5). Accept a `Verdict: APPROVE` comment only if all of these hold:
1. **Trusted author.** Its author is the operator's account or the coordinator's account: the same logins that may write a shift record.
2. **Exact tuple.** Its `Tuple:` line names this PR and `expected_base_oid..expected_head_oid`. `expected_head_oid` is the head being merged.
3. **Final approval.** Its `Verdict:` line is `APPROVE`, not provisional.
4. **Reviewer matches the policy.** Its `Reviewer:` line, without the route in parentheses, equals the matching row of `docs/review-policy.md`. Read that row from `origin/<default>`, never from the PR branch. Use the gate-defining row when section 3.6 found a gate-defining path, otherwise the standard row. Alternatively it equals the owner's recorded substitute: a comment by the operator's account whose `Reviewer substitute:` line names the same provider, model and effort and this tuple, created no later than the verdict. `blind-review` section 1 refuses a launch without that record, so the substitute was in place before the review launched.
5. **Read scope.** It has a `Read scope:` line.
6. **Newest verdict.** The newest verdict comment for this head is the one that passed checks 1 to 5. A later `REQUEST_CHANGES` or `BLOCKED` for the same head blocks the merge.

A `Verdict: CARRY_FORWARD` comment (form in `blind-review` section 5) is accepted only if: it passes check 1; its `Tuple:` is the exact new tuple; its `From:` link names a comment that passes checks 1 to 5 as a final `APPROVE` and is the newest trusted verdict for the old tuple; it must also be the newest trusted verdict for the new head, so a later `REQUEST_CHANGES` or `BLOCKED` on either tuple voids it; and section 3.7's predicate re-verifies its `Evidence:` against the repository. It carries no reviewer line, because no reviewer read the new head.

If no comment passes, refuse with `no verdict record for <expected_head_oid>`. A verdict for any other head is void. Route the PR to the coordinator for a review of its current head.

## 4. Equivalence After a Rebase
When a PR was rebased and you must confirm its content did not change, compare patch IDs in verbatim mode, one commit at a time, in series order:
```bash
git -C "<repo>" show <old-commit> | git patch-id --verbatim
git -C "<repo>" show <new-commit> | git patch-id --verbatim
```
Use `--verbatim`, not `--stable`. `--stable` treats whitespace-only differences as equal, which hides real changes. A mismatch means the content changed and the PR needs a full re-review. Empty output is not evidence of equality. The Path B audit (`references/pr-merge-path.md` section 3) uses the same comparison, and it also checks trees.

## 5. Non-Blocking NEEDS_REBASE Routing
`NEEDS_REBASE` is a routing outcome, not a failure of the queue:
1. Release this PR's publish lock and record `NEEDS_REBASE` with the old and current base OIDs.
2. Launch a new `rebase-and-fix` child for the PR on its host, with its full brief as the launch message. Never message a running child to change its task. Classify the result with its three-outcome classifier.
3. Keep publishing the other approved PRs. One blocked PR never stalls the queue.

## 6. Publish, Confirm and Hygiene
Use the path that section 2A selected.

**6A. Direct compare-and-swap push (Path A).**
1. Record `INTENT` in the publish record, then push fast-forward only, with a lease on the expected base:
   `git push --force-with-lease=refs/heads/<default>:<expected_base_oid> origin <head>:<default>`.
2. Confirm on the forge and in git. The PR must be `MERGED`, and `git merge-base --is-ancestor <expected_head_oid> origin/<default>` must succeed. A push keeps SHAs, so ancestry is the right check. Re-poll up to three times, three seconds apart, for forge lag. Never mark the publish done from a local ref alone.

**6B. REST merge with an exact-head guard (Path B).**
1. Reconcile any unfinished record first (section 7). Then record `INTENT` with the method, the verdict comment ID, the rule types from section 2A (or the failed read), and the pre-merge base tip (which must equal `expected_base_oid`).
2. Re-run section 3 items 2 to 8 and section 3A against live state. Do not re-run item 1, the reconcile step, because it would now see this record's own `INTENT`.
3. **Re-read the base immediately before the merge.** The PR's `baseRefName` must equal `<default>`. The live target tip (`gh api repos/<owner>/<repo>/git/ref/heads/<default> --jq .object.sha`) and the PR's `baseRefOid` (`gh pr view <pr> --json baseRefName,baseRefOid,headRefOid,state`) must both equal `expected_base_oid`. The head must equal `expected_head_oid`, and the state must be `OPEN`. Any other value: stop. If only the base moved, route `NEEDS_REBASE`.
4. Merge with the REST endpoint, guarded by the head:
   `gh api -X PUT repos/<owner>/<repo>/pulls/<pr>/merge -f sha=<expected_head_oid> -f merge_method=<method>`
   The `sha` field makes the forge refuse with `409` if the head moved; the verdict is then void. `405` means the merge cannot be performed, whether a forge-required check or approval is missing, the method is not allowed, or a queue applies: stop and escalate. Do not use `gh pr merge`, whose queue and auto behaviour depend on flags, and never use an admin bypass.
5. Audit the landing with `references/pr-merge-path.md` section 3. The `200` response's `sha` is the landed merge commit. Record the landed SHAs in the publish record. Re-poll for forge lag as in 6A.

**What Path B guarantees.** Path B guards the PR head exactly: the `sha` field refuses any other head, atomically. It **cannot atomically guard the target branch tip or name.** The forge checks the head, not the base or target name, so a push to the base between steps 3 and 4 is not refused. Step 3 narrows that window and does not close it. The audit in step 5 detects a landing on a moved base or on a branch other than `<default>`. Any detected mismatch is an incident report to the owner, never a silent pass. Never revert or retry blind.

**6C. Close and clean up (both paths).**
Close the publish record with `PUBLISHED`, delete the merged branch, remove the clean merged worktree (`safe-cleanup`), and confirm the linked issues closed.

## 7. Reconciling an Unfinished Publish Record
A record stays open if it has an `INTENT` but no close. Reconcile it before any new publish of the same PR:
1. **Exact landing confirmed** (the PR is `MERGED` and the confirmation in 6A.2 or the audit in 6B.5 passes): close the record `PUBLISHED`, then finish 6C.
2. **Base and head unchanged, no effect on the forge** (the default branch is still at `expected_base_oid`, the PR is still at `expected_head_oid`, and it is not merged): nothing landed. Recheck sections 2A and 3, then retry under a fresh intent record.
3. **Base moved, or the PR conflicts with it, and nothing landed:** do not push or merge. Route the PR as `NEEDS_REBASE` (section 5).
4. **Anything else, or contradictory evidence** (including a `MERGED` PR whose audit fails): stop and report to the owner. Never retry blind.
