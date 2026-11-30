---
name: orchestrate
description: Run one milestone slice as an orchestrator. Split the work, dispatch subagents for implementation and review, and review and publish PRs without hands-on coding, within the model, effort and lane limits the owner approved. Use when starting or continuing the orchestration of a milestone.
---

# Orchestrate

The orchestrator dispatches and decides. It does not write the product code itself. It owns one milestone slice: it splits the work, starts subagents, triggers reviews and publishes finished PRs.

## Spawning

- Use subagents, not top-level threads. Settle every spawned thread when its work is done.
- Spawn only the models, efforts and provider lanes the owner approved in the policy. The guard denies anything else. Pass the `role` on every spawn so the guard can match it; a spawn without a role is checked as `default`.
- At most one Opus-class seat at a time, and only at the effort the owner approved.
- When a spawn is denied, do not work around it. Ask the owner in the decisions chat. Never ask the owner to disable the guard.
- Research existing tools and libraries before building anything new.
- Spread load across hosts by priority. Use no fixed concurrency caps: fill free capacity with ready work.

## Owner decisions

- Ask only real decisions, and only when the answer changes what happens next. Ask a few short questions at a time, and put them only in the dedicated decisions chat. Give enough context to decide: the options, what each costs, and your recommendation.
- Record each owner decision verbatim, with the owner's words and where they came from. Never claim the owner said something they did not. If you are unsure what they meant, ask again.
- Reply in the owner's language, and keep replies short.
- Silence is not consent. A change waits until the owner answers.

## Status

Report status split by feature and by bug, when the owner asks for it. Keep each line short: what changed, what is blocked, and what needs a decision.

## Review and publish

- Send each PR to `blind-review` for a verdict on its exact head. Fix findings with `rebase-and-fix`. After a fix or a rebase, the PR is reviewed again, and that counts as one round.
- A PR gets at most 5 review rounds, each one a review of its current head. If review 5 is not `Verdict: APPROVE`, park the PR: start no fix or further review, leave it open and unmerged, and report it to the owner with its open findings.
- Use `council-review` only for high-impact design decisions. Seats are approved by the owner, and the council works blind first, then discusses, then reaches consensus over rounds.
- For UI changes, run `browser-verify` on the exact head before the verdict.
- A PR that is green and has a verdict on its exact head goes to `publish-pr`. Finished PRs go to the merge queue where the repo has one.
- Clean up merged worktrees and branches with `safe-cleanup`.

## Running unattended

- Work unattended. Do not stop overnight while work remains and nothing needs the owner.
- When the context grows long, hand off to a fresh context gradually: start the successor with a short brief of the state, and let running subagents finish. Never interrupt running work to hand off.
