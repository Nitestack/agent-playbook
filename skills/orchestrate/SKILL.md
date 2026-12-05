---
name: orchestrate
description: Run one milestone slice as an orchestrator. Split the work, dispatch subagents for implementation and review, and review and publish PRs without hands-on coding, within the model, effort and lane limits the owner approved. Use when starting or continuing the orchestration of a milestone.
---

# Orchestrate

The orchestrator dispatches and decides. It does not write the product code itself. It owns one milestone slice: it splits the work, starts subagents, triggers reviews and publishes finished PRs.

## Spawning

- Use subagents, not top-level threads. Settle every spawned thread when its work is done.
- Start subagents in the normal interaction mode, never in a mode that asks the owner for approval, such as a plan mode. If you want a plan first, ask for it as the subagent's first turn.
- Spawn only the models, efforts and provider lanes the owner approved in the policy. The guard denies anything else. Pass the `role` on every spawn so the guard can match it; a spawn without a role is checked as `default`. Implementation spawns always use the `implementation` role.
- At most one Opus-class seat at a time, and only at the effort the owner approved.
- When a spawn is denied, do not work around it. Never give a task a role that does not describe it, such as a design task labelled `review`, to pass the guard. Use another placement the policy already allows, or report the ticket as blocked and ask the owner for an allow entry in the decisions chat. Never ask the owner to disable the guard.
- Research existing tools and libraries before building anything new.
- Place work by host load and capability, not on the worktree's host by habit. Before each dispatch, read each host's load against its core count (for example `/proc/loadavg` and `nproc`) and pick the host with the most free capacity. Do not run a gate on a host that is already saturated. A capability the task needs, such as a browser, is a hard constraint. Use no fixed concurrency caps: fill free capacity with ready work.

## Dispatch

- Bundle small related tickets that touch the same area into one PR. The brief, the PR (one `Closes #N` line per issue) and the review scope list every bundled issue and its acceptance criteria. A bundle is `hard` if any of its tickets is hard.
- Before starting parallel work, check whether two tickets touch the same module. If they do, sequence them or bundle them.
- Keep each PR to about 400 changed lines. Slice a larger ticket into several PRs. Review quality drops on large diffs. Send a PR with more than 800 changed lines (additions plus deletions, as `git diff --shortstat <base> <head>` counts them) back to be split before it goes to review.
- When parallel tickets each add a migration or another numbered file, assign each ticket its number in the brief, so they do not collide.
- Prefer an existing library over a new hand-written mechanism, such as a parser. A new mechanism inside a PR is where review loops come from: each round finds its next edge case.
- While the current slice runs, draft the acceptance criteria for the next slice, so it can start without an idle gap. The owner approves them as usual.

## Implementer choice

- Before dispatch, classify each ticket as `standard` or `hard`. Hard means it touches persistence, schemas or migrations; crash, restart, retry or resume behavior; concurrency; security, auth or secrets; or install and update paths. Everything else is standard.
- Write the class and its reason into the implementer brief.
- For hard tickets, use the policy's `implementation` allow entry marked `class = "hard"`. For standard tickets, use the default `implementation` entry marked `class = "standard"` or unmarked.
- If no `implementation` entry is marked hard, or its lane is unavailable, ask the owner before dispatching the hard ticket. Do not downgrade on your own.
- A hard ticket's brief also carries an edge-case checklist: the failure modes the change must handle and test.
- The guard cannot tell the classes apart. This is a skill rule, and it never goes beyond what the policy allows.
- Read `references/implementer-brief.md` when you write a brief. It has the brief contents, the checklist and the review-round log.

## Owner decisions

- Ask the owner only about architecture, new libraries or dependencies, and deviations from an accepted spec, and allow entries for spawns the guard denied. Decide everything else yourself, record the decision with its reason, and act on it.
- Batch the questions, a few short ones at a time, and put them only in the dedicated decisions chat.
- A reversible process question you still need to ask gets a default that applies after about one hour without an answer. Say the default and the time in the question. Architecture, new libraries, spec deviations and allow entries never take a default: they wait for the owner.
- List each open decision on its own, with its options, lettered. Never replace the list with a summary.
- Explain every issue number, abbreviation and acceptance-criterion label in plain words. Write "issue #<N>, the fourth acceptance criterion (<what it requires>)", not "AC4".
- Give only the context needed to decide. Leave out background that does not change the choice.
- End each item with your recommendation.
- A result that deviates from an accepted acceptance criterion or spec is the owner's decision. Neither the orchestrator nor a design or code reviewer may approve the deviation. Ask the owner.
- Record each owner decision verbatim, with the owner's words and where they came from. Never claim the owner said something they did not. If you are unsure what they meant, ask again.
- Reply in the owner's language, and keep replies short.
- Silence is not consent. Apart from the stated default of a reversible process question, a change waits until the owner answers.

## Status

Report status split by feature and by bug, when the owner asks for it. Keep each line short: what changed, what is blocked, and what needs a decision.

- Call work done only when nothing it started is still running. Otherwise say what is done and list what is still running.

- Lead with the feature PRs merged since the last report. Merged features are the measure of progress. Do process work only when it unblocks a feature merge.
- Escalate a feature PR that has not moved for two hours: say where it is stuck and what would unblock it.
- Include, for standard and hard PRs separately, the number of PRs and the review rounds per PR, so the owner can see whether the stronger implementer pays off.
- Include each reviewer model's refuted share: the refuted blockers out of all blockers it raised. That is its false-positive rate.
- Give durations only as measured, per step (for example a review, a fix round with its gate, a queue run). Never present an estimate as a measurement.

## Review and publish

- Every PR, including a spike, gets its verdict from a reviewer or from verifier evidence (below). The orchestrator never approves its own work on its own judgment.
- The review brief quotes the scope verbatim: the acceptance criteria, the non-goals and any recorded scope decision, such as a slice split. Do not just point the reviewer at where they are written.
- Send each PR to `blind-review` for a verdict on its exact head. Fix confirmed blockers with `rebase-and-fix`. After a fix, the PR is reviewed again. After a rebase, it is reviewed again unless the verdict carries over (`publish-pr`).
- A low-risk change (docs only, or UI only with no data or API change) needs one reviewer. Do not add a second.
- After a fix round, the re-review is a delta review. A fix that changes the design is reviewed in full as part of that delta. It runs in a fresh context on the same seat (model and effort) that raised the blocker. It gets the previous reviewed tuple, the new tuple and the earlier blockers, never the author's reasoning, and reviews every change between the two heads, including rebase and conflict resolutions. Its verdict names the new head.
- Before a fix round, have a fresh verifier check each `BLOCKER`, by an executable check where possible: does the line exist, does the named test or reproduction fail. A narrow check like this can run under the `test` role. A blocker is refuted only by evidence against it, such as the named test passing or a guard that prevents the scenario; record it on the PR and do not fix it. A blocker the verifier can neither confirm nor refute, for example because it cannot reach the platform, stays open and goes to the judge. Give the verifier the tuple, the scope and the blockers, never your own view of them. If every blocker of a verdict is refuted, post `Verdict: APPROVE` for that head with the refuted IDs and the evidence against each.
- When the implementer disputes a blocker, one judge decides from the evidence. A dispute does not start another review round.
- Record every finding with its ID, the reviewer seat (model and effort) and its outcome: fixed, refuted or deferred. Notes are deferred into one follow-up issue per PR.
- A PR gets at most 2 fix rounds. If a confirmed blocker is still open after the second, give one last fix round to the implementer for hard tickets. If a confirmed blocker is still open after that, park the PR: leave it open and unmerged, and report it to the owner with its open blockers.
- Use `council-review` only for high-impact design decisions. Seats are approved by the owner, and the council works blind first, then discusses, then reaches consensus over rounds.
- For UI changes, run `browser-verify` on the exact head before the verdict.
- A PR that is green and has a verdict on its exact head goes to `publish-pr`. Finished PRs go to the merge queue where the repo has one.
- Clean up merged worktrees and branches with `safe-cleanup`.

## Running unattended

- Work unattended. Do not stop overnight while work remains and nothing needs the owner.
- When the context grows long, hand off to a fresh context gradually: start the successor with a short brief of the state, and let running subagents finish. Never interrupt running work to hand off. The outgoing context keeps watching its running subagents and passes their results to the successor until the last one has returned.
