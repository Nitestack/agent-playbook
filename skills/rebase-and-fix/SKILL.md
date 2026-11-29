---
name: rebase-and-fix
description: Apply review fixes, resolve conflicts, renumber migrations and rebase a PR onto a moved default branch, then classify the change as FULL_HEAD_RE_REVIEW, MECHANICAL_CARRY_FORWARD or DELTA_RE_REVIEW. Use when a PR is REQUEST_CHANGES, reports NEEDS_REBASE, or conflicts with a moved base.
---

# Rebase and Fix Worker Protocol

Use this when an existing PR needs review fixes, conflict resolution, migration renumbering or a rebase onto a moved base. It keeps all hands-on work out of the orchestrator.

An approved head is never rebased before its approval is recorded. Only this worker rebases before approval, and its result is the current exact tuple `(pr, base_oid, head_oid)`. That tuple needs its own approval evidence before it can land, even when the outcome is `MECHANICAL_CARRY_FORWARD`. At publish time, only the forge merge (`gh pr merge` in `publish-pr` section 6) may rebase or squash an approved head, and only with the post-merge audit that `publish-pr` runs (section 6, step 5).

## 1. Safe Pre-Check (Ticket-Host Affinity)
1. Run on the **same host and worktree** as the original ticket whenever it exists.
2. Read `git status` and `git log --oneline -n 10` first. Never run a blind `git reset --hard` that could discard unpushed work.
3. Record `old_base_oid` and `old_head_oid` before changing anything. The classifier needs them.
4. Every mutating git command names the worktree with `-C "<worktree>"`. Guarded workers are denied otherwise.
5. **Role check, on entry and on every resume.** Run `git -C "<worktree>" fetch origin +refs/heads/<default>:refs/remotes/origin/<default>`. Then run `git -C "<worktree>" rev-parse --verify origin/<default>` and `git -C "<worktree>" rev-parse --verify FETCH_HEAD` as two separate commands, and require the two printed OIDs to be equal. Read the `Role lanes` table with `git -C "<worktree>" show <oid>:docs/review-policy.md`, with the printed OID typed in literally, not as a shell variable. It never re-resolves FETCH_HEAD or `origin/<default>` after that comparison. A failed fetch or read is not an absent table: it is `BLOCKED`. Check this fixer's model and effort against its authorized lane (`orchestrate` section 2): the `Implementer` row, or an owner E-id that names this fixer's role, model, effort and scope, quoted by the brief and recorded on the PR before the launch, or, on a read that succeeded and found no table (the legacy case), the lanes in effect that the brief names. The brief carries that lane with its trusted record locator, in one of three forms: `policy row <row name> at <oid>`, the `Implementer` row the coordinator read at that verified `<oid>`; an owner E-id override, with its comment locator; or `confirmed legacy lane`. Only an owner E-id override needs a comment locator. The fixer verifies that record before it changes anything: for `policy row <row name> at <oid>`, its own verified read returns that row with the model and effort the brief names; for an E-id, the owner's comment at that locator, by a trusted author, that names this fixer's role, model, effort and scope; for `confirmed legacy lane`, its own successful read. On a mismatch, change nothing and report `BLOCKED fixer: lane mismatch` with the reason. When the table cannot be read, change nothing and report `BLOCKED fixer: lane table unreadable`. When the record does not verify, change nothing and report `BLOCKED fixer: lane record unverified`. The coordinator's launch check does not replace this check.

## 2. Apply Review Findings
For each numbered finding, either:
- fix the root cause with a regression test that fails before the fix, or
- record a concrete technical objection if the finding is factually wrong.

Keep the scope to the ticket's ACs and the findings. No unrelated refactoring.
- **Never weaken a test.** Do not weaken, skip, narrow with `.only`, or delete a test, assertion or fixture to get green. If a test is itself wrong, record a `NO-FIX` objection with the reason and leave it to the owner.
- **Test gaps change tests only.** A missing-test finding is fixed in test code, or through a seam (an injected dependency or a test hook) that leaves production behaviour identical. Never change production behaviour to make something assertable.
- **Sweep the defect class.** For each finding, sweep the whole tree, not only the cited instance, for the same class: the same pattern, helper, call or file family. Sort each hit:
  - in a file the PR touches or in the cited file: fix it in the same round, with a test that fails before the fix;
  - anywhere else: do not fix it in this PR, since that is unrelated refactoring. List it as `SWEPT (<path:line>)` for the owner to schedule.
  The fix summary names the sweep: the search, that it covered the whole tree, and each hit with its disposition (`fixed`, `SWEPT` or `ruled out (<reason>)`).
- **Class recurrence.** When a class recurs across 3 PRs, counted from the handoffs and verdict records the owner holds, the next handoff proposes a lint or test check for that class. The owner decides. No check is added without that decision.

## 2b. Convergence (Round Caps)
A round is one `REQUEST_CHANGES` verdict and the fix pass that answers it. Count rounds per PR from the first `REQUEST_CHANGES`. A standalone rebase (`NEEDS_REBASE` with no `REQUEST_CHANGES`) is not a round and does not count toward the cap.

**Lane (pick first, per PR).** The PR is **doc** lane only when every changed file is descriptive prose: READMEs, research or spike notes, ADR context sections, and guides. One file outside that list makes the whole PR **code** lane. The code lane covers code, tests, build, lint, CI, ignore, lockfile, toolchain and migration files, and every normative instruction whatever its extension: `SKILL.md` and references read as instructions, `AGENTS.md`, `CLAUDE.md`, policy templates, and hook docs that define behaviour. An ADR's decision text is normative, so only its context sections are prose.

- **Doc lane.** After round 3, if the open findings are still wording, a fix round may only delete or downgrade a claim. It may not add a claim or new wording. Its re-review stays `FULL_HEAD_RE_REVIEW`, as in section 4.
- **Code lane.** From round 3, the fix brief names the whole defect class, and the sweep in section 2 covers the whole tree, not only the cited instance.
- **Trend stop.** Before the fix pass for a `REQUEST_CHANGES` verdict, compare the two most recent consecutive final verdicts on the PR: that verdict and the verdict posted immediately before it (`blind-review` section 5). Any verdict between two `REQUEST_CHANGES` verdicts, of any kind (`APPROVE`, `BLOCKED` or `CARRY_FORWARD`), resets the pair, so a `REQUEST_CHANGES` never pairs with one that an `APPROVE` separates. The pair counts only when both are `REQUEST_CHANGES`. The defect classes of a verdict are the classes of its blocking findings (`blind-review` sections 4b and 5); its questions and non-blocking findings do not count. When the two sets intersect in at least one class, launch no fix pass and set **HOLD**, whatever the round count. A single shared class is enough. Escalate as in the cap bullet, and name every intersecting class, the round numbers of both verdicts and the finding IDs in those classes. When the sets do not intersect, the fix pass goes ahead, subject to the cap. Findings under `other` have no class and never match. The stop can apply from round 2, once the verdict before the current one exists. **Release for one pass.** A recorded owner E-id that names this fix pass releases the HOLD for exactly that one pass. The E-id is quoted verbatim and recorded on the PR before the launch, and it names the PR, the round and the pass. The cap still applies, and the pass's verdict is a new final verdict. The next trend check counts from the first final verdict posted after that pass, so the verdicts that set the HOLD are not paired with it.
- **Cap.** The cap is 5 rounds, or the value the repo's reviewer policy sets (its "Round cap" line). Check it **before** launching a fix pass: a fix pass answers a verdict only while that verdict's round number is at or below the cap. Past the cap, launch no fix pass and start no round. Escalate to the owner through the side chat (`orchestrate` section 4a) with the round count, the findings per round by severity, the trend (converging, flat or diverging), and the options with their consequences: accept the remaining `LOW` and `NIT` items, accept a remaining `MED` only with a recorded reason and an owner E-id, descope, split the PR, change the bar, or close it. The default when unanswered is **HOLD**: the PR stays open and unmerged, with no new round. Never default to continue.
- **Owner decision ids.** A scope cut, a PR split or a bar change needs an owner decision id (E-id), quoted verbatim and recorded on the PR before the round that applies it. A fix round never makes that call, and never relaxes a severity to end a loop.
- **Accepting a finding is a recorded disposition, not a gate override.** An owner E-id that accepts a remaining finding is recorded on the PR, and the finding is listed as a known open risk. The accept does not change the bar. A PR with a remaining blocking finding at the effective bar still needs a fresh final verdict under the bar the owner authorized, and only an `APPROVE` on the current exact tuple lets it land. If the owner changes the bar, that is a separate recorded decision (E-id) that names the new value. A bar change requires a fresh final `APPROVE` on the current exact tuple under the authorized bar, posted after the decision comment, and `publish-pr` section 3A checks that approval against the decision. An approval posted before the decision never counts. A carry-forward is never a substitute for that approval.

## 3. Rebase and Resolve
1. `git -C "<worktree>" fetch origin`, then `git -C "<worktree>" rebase origin/<default>`.
2. Resolve conflicts cleanly. Hotspot files (module roots, manifests, lockfiles, shared registration files) are expected conflict points. Do not treat them as blockers.
3. Renumber new migrations to the next free number after the final rebase, and update the version assertions that depend on them.
4. Every commit in the rebased series must be **signed** and **green on its own**. Squash broken intermediate commits. No merge or fixup commits.
5. Run the repository's full gate in the foreground on the final head, and per commit if commits were reordered or edited.

## 4. Classify the Change (Three Outcomes)
Compare the old and new series with patch IDs in verbatim mode, and classify. Apply the outcomes in order: check 1 first; if it matches, stop. Otherwise check 2; if every condition holds, that is the outcome. Otherwise it is 3.

1. **`FULL_HEAD_RE_REVIEW`**: any of these
   - a conflict was resolved by hand,
   - `git patch-id --verbatim` differs for any commit pair (`git patch-id --verbatim` treats whitespace as significant, so this catches real content changes),
   - the base delta `B` touches a file the PR touches (`B ∩ P ≠ ∅`),
   - the change touches a **gate-defining path**: CI, build, lint, ignore, lockfile, toolchain, agent-instruction or policy files, or the migration directory.
   - **the PR's diff touches a UI path**: a path matching a glob of the `UI paths:` line of `docs/review-policy.md` on the default branch (read with section 1, item 5). A UI diff is never carried forward, because `publish-pr` section 3A, check 8 refuses a carry-forward record for it. So a clean rebase of a UI PR over docs-only changes goes straight to a fresh full review, and no carry-forward is posted.
   - **the content rule fails** (`publish-pr` section 3A, check 5), or the source `APPROVE`'s `Severity bar:` line differs in value or source from the bar that `publish-pr` section 3A resolves now. The content rule, verbatim: **Carry-forward is allowed only if the `Severity bar` line of the review policy is identical in the source tuple's base, the target tuple's base and the current default branch, and the source verdict's `Severity bar` line names that same bar. Otherwise the target tuple needs a fresh review. If any of these reads fails, refuse carry-forward.** The tuple bases are read with `git show <oid>:docs/review-policy.md` for `old_base_oid` and `new_base_oid`, and the current default branch with the refspec read of section 1, item 5, at classification time. A refused carry-forward makes the outcome this one, a fresh full review. Three cases: (a) the line reads `HIGH` at `old_base_oid` and `MED` at `new_base_oid`: the lines are not identical, so the outcome is `FULL_HEAD_RE_REVIEW`, although the approval on the source tuple is current; (b) the same line at all three reads, and the source verdict names that bar: the carry-forward is allowed, and check 2 decides the outcome; (c) the read of `old_base_oid` fails: the carry-forward is refused, and the outcome is `FULL_HEAD_RE_REVIEW`.
2. **`MECHANICAL_CARRY_FORWARD`**: all of these hold.
   - The project **explicitly declares** its docs-only paths. If it declares none, automatic carry-forward is disabled: fall back to `DELTA_RE_REVIEW`, or `FULL_HEAD_RE_REVIEW` if check 1 applies.
   - The rebase was clean.
   - The PR's diff has no UI path (check 1 already sends a UI diff to `FULL_HEAD_RE_REVIEW`; this restates it for the carry-forward record).
   - The base delta `B` touches only declared docs-only paths, and is disjoint from the PR's paths `P` (`B ∩ P = ∅`).
   - The ordered per-commit `git patch-id --verbatim` values of the old and new series match, commit for commit (`git -C "<worktree>" show <commit> | git patch-id --verbatim`).
3. **`DELTA_RE_REVIEW`**: anything else. A fresh read-only reviewer checks the base delta `B` against the PR's interfaces.

Green CI on the new head is required in **all three** outcomes. Each outcome also needs approval evidence for the current exact tuple `(pr, new_base_oid, new_head_oid)`, because `publish-pr` accepts nothing else:

| Outcome | Approval evidence for the current exact tuple | Who produces it |
|---|---|---|
| `FULL_HEAD_RE_REVIEW` | a new `APPROVE` from a full `blind-review` of the new head | a fresh reviewer |
| `DELTA_RE_REVIEW` | an `APPROVE` from a fresh reviewer who checked the base delta `B` against the PR's interfaces, naming the current exact tuple | a fresh reviewer |
| `MECHANICAL_CARRY_FORWARD` | a `Verdict: CARRY_FORWARD` record in the form of `blind-review` section 5: the old tuple and its `APPROVE` comment link, the current exact tuple, the paired patch IDs and the base-delta paths. It claims no reviewer read the new head. | this worker writes its fields into the handoff; the coordinator posts it on the PR; the publisher re-verifies the evidence itself (`publish-pr` sections 3 and 3A) |

If any carry-forward item cannot be verified, the outcome is `FULL_HEAD_RE_REVIEW`.

## 5. Push and Hand Off
1. **Tier 0 and 1:** push with a lease on the old head, never a plain force: `git -C "<worktree>" push --force-with-lease="refs/heads/<branch>:<old_head_oid>" origin <branch>`.
   **Tier 2:** workers hold no push credentials. Do not push; hand the publisher the branch, `new_head_oid` and `old_head_oid` so it pushes with that lease.
2. Return a compact handoff:
   - **Tuple transition:** `old (base, head) -> new (base, head)`
   - **Classification:** `FULL_HEAD_RE_REVIEW` | `MECHANICAL_CARRY_FORWARD` | `DELTA_RE_REVIEW`, with the reason, and the carry-forward record when it applies
   - **Findings disposition:** `FIXED (<sha>)` or `NO-FIX (<reason>)` for each finding, with its class, the whole-tree sweep and its `SWEPT` hits (section 2), and the round number, lane and trend (section 2b)
   - **Gate result:** exit status on the exact new head.

Routing is non-blocking. The orchestrator keeps other PRs moving while this one waits for its re-review.
