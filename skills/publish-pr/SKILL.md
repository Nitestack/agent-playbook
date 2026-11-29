---
name: publish-pr
description: Publish one approved, green PR to the protected default branch. Read the effective rules first, then land it by an exact-SHA compare-and-swap fast-forward when no pull_request rule applies, or by the PR merge API with an exact-head guard when one does. Refuse any merge without a verdict record for the exact head, confirm the landed content, then clean up. Use when a PR is approved and green and needs to land, or when a publish stops because the default branch moved (the PR then goes to rebase-and-fix).
---

# Exact-SHA PR Publish Protocol

Publish a reviewed PR without changing its reviewed content. The publish lands exactly the approved head or stops. It never rebases an approved head, and it never merges a head that has no verdict record on the PR.

## 1. Exact Inputs Only
Require all of these as full 40-character lowercase OIDs and names:
- `pr`, `expected_base_oid`, `expected_head_oid`
- `host`, `branch`, `worktree_path`

Never accept a mutable ref (`HEAD`, a bare branch name) as a publish input.

## 2. Use the Project Publisher
Only the publisher runs this skill and pushes or merges. At Tier 2 that is the one publisher identity; workers hand it their branch and SHAs and never push themselves.

At Tier 1, landing defaults to **operator-owned**: the operator lands the PR, or a dedicated publish run does. Use a dedicated exact-head publisher only once it is configured **and** writes a durable intent record. A guarded worker never pushes or merges: the worker guard refuses pushes to protected branches.

If the project provides an audited publish script or broker, call it with the validated tuple and read its exit code and log. Never bypass it. Never click the forge's merge buttons by hand. The exact-head merge in section 6B is the only forge-side merge, and it runs only when section 2A selects it.

## 2A. Read the Effective Rules
Choose the publish path from the rules that apply to the default branch. **Never infer "unprotected" from the classic branch-protection endpoint.** A 404 from `branches/<default>/protection` means only that no classic rule exists. Repository rulesets are a separate system and can require a pull request, signed commits, linear history, status checks and a single merge method. Read the effective rules and the merge methods they allow, with the commands in `references/pr-merge-path.md`.

Record in the publish record: each rule type that applies, the allowed merge methods, the required check contexts, and whether a `merge_queue` rule exists.

Path choice, failing closed:
- **Path A, direct compare-and-swap push (section 6A).** Only when none of `pull_request`, `required_status_checks`, `merge_queue` or `update` applies. A bypass actor does not make a push acceptable.
- **Path B, PR merge with an exact-head guard (section 6B).** When a `pull_request` or `required_status_checks` rule applies.
- **Stop and escalate** when a `merge_queue` rule applies. A queue rebases the approved head, which this protocol forbids.
- **Merge method (Path B).** Use the method the project documents (`docs/orchestration.md`, "Merge method"). It must be in the `pull_request` rule's allowed methods. If it is not, stop and escalate. Do not pick another method.

## 3. Pre-Publish Invariants (Fail Closed)
Stop at the first failed check:
1. **Reconcile first.** Resolve any unfinished publish record for this PR with the rules in section 7 before starting a new one.
2. **Writer freeze.** No implementer or fixer may be writing to the PR branch.
3. **Shape.** The PR is `OPEN`, targets the default branch, has `headRefOid == expected_head_oid`, has `expected_base_oid` as an ancestor of `expected_head_oid`, and has no merge commits.
4. **Base moved?** If the live default branch has moved past `expected_base_oid`, **do not rebase here**. Release the publish lock and route the PR as `NEEDS_REBASE` (section 5). The publisher, the forge and any merge queue never rebase an approved head.
5. **Signatures.** Every commit in `expected_base_oid..expected_head_oid` passes `git verify-commit`.
6. **Gate provenance.** Run `git diff --no-renames --name-only -z <base> <head>`. If any CI, gate, policy, lint, ignore, lockfile or toolchain file changed, require the project's gate-owner approval on the exact `expected_head_oid`. Remember the result: section 3A uses it to pick the policy row.
7. **Independent review.** Approval evidence exists for the exact `(pr, expected_base_oid, expected_head_oid)`, in one of these forms:
   - a current `APPROVE` for that tuple, or
   - a `DELTA_RE_REVIEW` approval from a fresh reviewer that names the exact new tuple, or
   - for a `MECHANICAL_CARRY_FORWARD`, a carry-forward record (`rebase-and-fix` section 4).

   Re-verify a carry-forward yourself with the same FULL-first predicate as `rebase-and-fix` section 4, in order:
   - no `FULL_HEAD_RE_REVIEW` trigger applies: the rebase was clean, and no gate-defining path changed (CI, build, lint, ignore, lockfile, toolchain, agent-instruction, policy or migration paths);
   - the base delta `B` is disjoint from the PR's paths `P` (`B ∩ P = ∅`) and lies strictly within the project's declared docs-only paths; with none declared, carry-forward is not available;
   - the old tuple has an `APPROVE`, and the ordered per-commit `git patch-id --verbatim` values of the old and new series are equal.

   If any check fails, the PR needs a full review. Reviews and records for other tuples do not count. The approval must also be visible on the PR as a verdict record that passes section 3A.
8. **Authoritative CI.** The required checks from section 2A are `success` on the exact `expected_head_oid`.

## 3A. Verdict Record on the PR
Before any enqueue or merge, read the PR's comments yourself (`gh pr view <pr> --json comments`). The coordinator posts each verdict verbatim as a PR comment (`blind-review` section 5). Accept a comment only if all of these hold:
1. **Trusted author.** Its author is the operator's account or the coordinator's account: the same logins that may write a shift record.
2. **Exact tuple.** Its `Tuple:` line names this PR and `expected_base_oid..expected_head_oid`. `expected_head_oid` is the head being merged.
3. **Final approval.** Its `Verdict:` line is `APPROVE`, not provisional. For a carry-forward, the comment carries a `Carry-forward:` line instead. It names the old tuple's `APPROVE` comment and the patch IDs, and section 3.7 re-verifies them.
4. **Reviewer matches the policy.** Its `Reviewer:` line, without the route in parentheses, equals the matching row of `docs/review-policy.md`. Read that row from `origin/<default>`, never from the PR branch. Use the gate-defining row when section 3.6 found a gate-defining path, otherwise the standard row. Alternatively it equals the owner's recorded substitute: a comment by the operator's account whose `Reviewer substitute:` line names the same provider, model and effort and this tuple, created no later than the verdict. `blind-review` section 1 refuses a launch without that record, so the substitute was in place before the review launched.
5. **Read scope.** It has a `Read scope:` line.
6. **Newest verdict.** The newest verdict comment for this head is the one that passed checks 1 to 5. A later `REQUEST_CHANGES` or `BLOCKED` for the same head blocks the merge.

If no comment passes, refuse with `no verdict record for <expected_head_oid>`. A verdict for any other head is void. Route the PR to the coordinator for a review of its current head.

## 4. Equivalence After a Rebase
When a PR was rebased and you must confirm its content did not change, compare patch IDs in verbatim mode, one commit at a time, in series order:
```bash
git -C "<repo>" show <old-commit> | git patch-id --verbatim
git -C "<repo>" show <new-commit> | git patch-id --verbatim
```
Use `--verbatim`, not `--stable`. `--stable` treats whitespace-only differences as equal, which hides real changes. A mismatch means the content changed and the PR needs a full re-review. Section 6B.4 uses the same comparison after a forge rebase merge.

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

**6B. PR merge with an exact-head guard (Path B).**
1. Record `INTENT` with the method, the verdict comment ID and the rules read in section 2A.
2. Re-run the section 3 checks and section 3A against live state, immediately before merging.
3. Merge with the method from section 2A, guarded by the head:
   `gh pr merge <pr> -R <owner>/<repo> --<method> --match-head-commit <expected_head_oid>`.
   Never pass `--admin`, which bypasses the rules, or `--auto`, which merges later after the head may have changed. If gh refuses the head match, the head moved: stop, and the verdict is void.
4. Confirm the landed content. The forge rewrites commit SHAs for rebase and squash merges, so ancestry does not apply. Check the landed commits against the approved series with the method-specific checks in `references/pr-merge-path.md`. Re-poll for forge lag as in 6A. Record the landed SHAs in the publish record. On any mismatch, stop and escalate. Never revert or retry blind.

**6C. Close and clean up (both paths).**
Close the publish record with `PUBLISHED`, delete the merged branch, remove the clean merged worktree (`safe-cleanup`), and confirm the linked issues closed.

## 7. Reconciling an Unfinished Publish Record
A record stays open if it has an `INTENT` but no close. Reconcile it before any new publish of the same PR:
1. **Exact merge confirmed** (the PR is `MERGED`, and the confirmation in 6A.2 or 6B.4 holds): close the record `PUBLISHED`, then finish 6C.
2. **Base and head unchanged, no effect on the forge** (the default branch is still at `expected_base_oid`, the PR is still at `expected_head_oid`, and it is not merged): nothing landed. Recheck sections 2A and 3, then retry under a fresh intent record.
3. **Base moved, or the PR conflicts with it:** do not push or merge. Route the PR as `NEEDS_REBASE` (section 5).
4. **Anything else, or contradictory evidence:** stop and escalate to the owner. Never retry blind.
