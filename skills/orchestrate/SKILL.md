---
name: orchestrate
description: Run one milestone slice as an orchestrator. Split the work, dispatch subagents for implementation and review, and review and publish PRs without hands-on coding, within the model, effort and lane limits the owner approved. Use when starting or continuing the orchestration of a milestone.
---

# Orchestrate

The orchestrator dispatches and decides. It does not write the product code itself. It owns one milestone slice: it splits the work, starts subagents, triggers reviews and publishes finished PRs.

## Spawning

- Use subagents, not top-level threads. Settle every spawned thread when its work is done.
- Spawn only the models, efforts and provider lanes the owner approved in the policy. The guard denies anything else. Pass the `role` on every spawn so the guard can match it; a spawn without a role is checked as `default`. Implementation spawns always use the `implementation` role.
- At most one Opus-class seat at a time, and only at the effort the owner approved.
- When a spawn is denied, do not work around it. Ask the owner in the decisions chat. Never ask the owner to disable the guard.
- Research existing tools and libraries before building anything new.
- Spread load across hosts by priority. Use no fixed concurrency caps: fill free capacity with ready work.

## Dispatch

- Bundle small related tickets that touch the same area into one PR. The brief, the PR (one `Closes #N` line per issue) and the review scope list every bundled issue and its acceptance criteria. A bundle is `hard` if any of its tickets is hard.
- Before starting parallel work, check whether two tickets touch the same module. If they do, sequence them or bundle them.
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

- Ask only real decisions, and only when the answer changes what happens next. Ask a few short questions at a time, and put them only in the dedicated decisions chat.
- List each open decision on its own, with its options, lettered. Never replace the list with a summary.
- Explain every issue number, abbreviation and acceptance-criterion label in plain words. Write "issue #<N>, the fourth acceptance criterion (<what it requires>)", not "AC4".
- Give only the context needed to decide. Leave out background that does not change the choice.
- End each item with your recommendation.
- A result that deviates from an accepted acceptance criterion or spec is the owner's decision. Neither the orchestrator nor a design or code reviewer may approve the deviation. Ask the owner.
- Record each owner decision verbatim, with the owner's words and where they came from. Never claim the owner said something they did not. If you are unsure what they meant, ask again.
- Reply in the owner's language, and keep replies short.
- Silence is not consent. A change waits until the owner answers.

## Status

Report status split by feature and by bug, when the owner asks for it. Keep each line short: what changed, what is blocked, and what needs a decision. Include, for standard and hard PRs separately, the number of PRs and the review rounds per PR, so the owner can see whether the stronger implementer pays off.

## Review and publish

- Send each PR to `blind-review` for a verdict on its exact head. Fix findings with `rebase-and-fix`. After a fix or a rebase, the PR is reviewed again, and that counts as one round.
- A low-risk change (docs only, or UI only with no data or API change) needs one reviewer. Do not add a second.
- After a fix round, the re-review is a delta review, unless the fix changed the design. It runs in a fresh context on the same seat (model and effort) that raised the finding. It gets the previous reviewed tuple, the new tuple and the earlier findings, never the author's reasoning, and reviews every change between the two heads, including rebase and conflict resolutions. It still counts as one round toward the cap and its verdict names the new head.
- A PR gets at most 5 review rounds, each one a review of its current head. If review 5 is not `Verdict: APPROVE`, park the PR: start no fix or further review, leave it open and unmerged, and report it to the owner with its open findings.
- Use `council-review` only for high-impact design decisions. Seats are approved by the owner, and the council works blind first, then discusses, then reaches consensus over rounds.
- For UI changes, run `browser-verify` on the exact head before the verdict.
- A PR that is green and has a verdict on its exact head goes to `publish-pr`. Finished PRs go to the merge queue where the repo has one.
- Clean up merged worktrees and branches with `safe-cleanup`.

## Running unattended

- Work unattended. Do not stop overnight while work remains and nothing needs the owner.
- When the context grows long, hand off to a fresh context gradually: start the successor with a short brief of the state, and let running subagents finish. Never interrupt running work to hand off.
