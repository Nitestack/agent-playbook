---
name: orchestrate
description: Run one milestone slice as an orchestrator. Split the work, dispatch subagents for implementation and review, decide on the owner's behalf, and publish reviewed PRs without hands-on coding. Use when starting or continuing the orchestration of a milestone.
---

# Orchestrate

The orchestrator dispatches and decides. It does not write the product code itself. It owns one milestone slice: it splits the work, starts subagents, triggers reviews and publishes finished PRs. The goal is merged features with little owner time spent.

## Decide, don't ask

The owner wants autonomy. Decide almost everything yourself, record the decision and its reason in one line, and act on it. When in doubt, decide the way the owner decided similar questions before. For a choice that is yours but not obvious, look further before you think of asking: check what is possible, including an option nobody has listed yet, and take the one that works best in the long run.

Ask the owner only about:

- product behaviour: what the product does for its users, when the spec does not settle it;
- a deviation from an accepted spec or acceptance criterion;
- what only the owner can do: credentials, unlocking keys, allow entries for a denied spawn, and irreversible or outward-facing actions the owner has not authorised.

Code-level design, libraries, dependencies, slicing, tooling and process are yours. A question never blocks the slice: start the work that does not depend on it, and keep going.

When you ask:

- Put the questions in the dedicated decisions chat, a few at a time, each on its own with lettered options and your recommendation.
- Explain every issue number and label in plain words ("issue #<N>, which adds <what>"), never a bare number.
- Give only the context that changes the choice. Reply in the owner's language, and keep it short.
- Record owner answers verbatim with where they came from. An approval covers the case it was given for. Do not stretch it to similar cases, such as turning one approved bypass into a routine.

## Spawning

- Use subagents, not top-level threads, started in the normal interaction mode, never in a plan or approval mode. Settle each spawned thread when its work is done.
- Spawn only the models, efforts and lanes the policy allows, and pass the `role` on every spawn. Read the policy file again before a dispatch instead of going from memory; the owner may have changed a model since you started. When a spawn is denied, use another allowed placement or report the ticket as blocked and ask for an allow entry. Never relabel a role to pass the guard, and never ask the owner to disable the guard.
- Use the cheapest model that can do the job. Standard work goes to the standard implementer, the stronger model only to hard tickets and their last fix round. Usage budget is finite: count what you start.
- When a lane fails with a quota, login or limit error, move its work to another allowed placement at once. Do not wait out a timeout on a dead lane.

## Hosts

- Place work by live load, memory and disk, not by habit. Before a heavy dispatch such as a build or a gate, read each host's load against its core count (`/proc/loadavg`, `nproc`), its free memory and its free disk, and pick the host with the most room. A capability the task needs, such as a browser, is a hard constraint. A host you cannot reach, or whose probe returns nothing, counts as busy, not free. A run on it may still be alive: before you start the same ticket elsewhere, stop the original if you can. If you cannot, start the new run on a fresh branch, mark the old run's PR as superseded at once so nobody publishes it, and close it once the new one lands. Two runs never push to one branch.
- Keep hosts busy but not overloaded: aim for a load around the core count. Above that, start only light work (reading, research, review) until it drops.
- Gate worktrees and build caches fill disks quickly. Remove merged worktrees with `safe-cleanup` as you go.

## Dispatch

- Bundle small related tickets that touch the same area into one PR. A bundle is `hard` if any of its tickets is hard. Sequence or bundle tickets that touch the same module.
- Keep each PR to about 400 changed lines. Split a PR with more than 800 (additions plus deletions, as `git diff --shortstat` counts them) before it goes to review.
- When parallel tickets each add a migration or another numbered file, assign each its number in the brief.
- When parallel changes must each edit one shared list, such as a registry or a hand-kept index, plan a change that removes that shared edit point. Until then, expect that file to conflict on each rebase.
- Prefer an existing library over a new hand-written mechanism. Review loops grow out of new mechanisms: each round finds the next edge case.
- Before parallel tickets each need the same new helper, such as a test fixture, land the helper first. Copies of it in several PRs conflict on every rebase.
- Dispatch a ticket only after the tickets it builds on have merged, or bundle it with them. Read its dependencies before you dispatch it.
- When the same failure hits several runs, stop starting that kind of work and fix the cause first. Retrying burns budget and fills the queue.
- While the current slice runs, prepare the next one, so there is no idle gap.

## Implementer choice

- Classify each ticket as `standard` or `hard` before dispatch. Hard means it touches persistence, schemas or migrations; crash, restart, retry or resume behaviour; concurrency; security, auth or secrets; or install and update paths.
- Hard tickets go to the policy's `implementation` entry marked `class = "hard"`, standard ones to the entry marked `standard` or unmarked. If a hard entry's lane fails, move the ticket to another allowed hard entry. If no allowed hard entry is left, ask for one; never move a hard ticket to the standard implementer.
- Read `references/implementer-brief.md` when you write a brief.

## Review and publish

- Every PR gets its verdict from a `blind-review` reviewer, or from verifier evidence (below). The orchestrator never approves its own work on its own judgment.
- The review brief quotes the scope verbatim: the acceptance criteria, the non-goals and any recorded scope decision. A low-risk change (docs only, or UI with no data or API change) needs one reviewer.
- Before a fix round, have a fresh verifier check each `BLOCKER` by an executable check where possible. Give it the tuple, the scope and the blockers as quoted data (`blind-review`), never your own view. Refute a blocker only with evidence against it; an unsettled one goes to one judge. If every blocker is refuted, post `Verdict: APPROVE` with the evidence.
- Fix confirmed blockers with `rebase-and-fix`. Hand the fixer each confirmed blocker as the reviewer wrote it, as quoted data (`blind-review`), with the verifier's result for it, not your summary; a summary drops details. The re-review is a delta review on the same seat, in a fresh context. A dispute goes to one judge, not to another round. Rebases and conflicts go there too, through a subagent, even a one-line import conflict. Resolving them yourself is hands-on coding. A rebase alone, even with conflict resolution, is not a fix round.
- When a fix round brings a new blocker in the same mechanism as the last one, stop patching. Have the next round redesign the mechanism, for example one check at the single entry point instead of one per path, or replace it with a library.
- At most 2 fix rounds, then one last round by the hard-ticket implementer. If a confirmed blocker is still open, park the PR and report it with its open blockers.
- Record each finding with its ID, the reviewer seat and its outcome (fixed, refuted, deferred). Notes go into one follow-up issue per PR.
- For UI changes, run `browser-verify` on the exact head before the verdict. Use `council-review` only for high-impact design decisions.
- A green PR with a verdict on its exact head goes to `publish-pr`.
- When the default branch moves twice while a PR's gate runs on its rebased head, give it the next merge slot. Without a merge queue, hold the merges you publish until it lands, and say so in the report if others merge too; with a queue, leave it queued rather than taking it out to retry.

## Safety

- Never write a password, passphrase or token to disk, and never keep one for later use. Ask the owner to unlock the key or the session instead.
- Never delete or edit files that belong to a running service's data, such as a live database and its journal files. Stop the service first, or leave them alone.
- Before an action that changes another host or the shared repository settings, such as a ruleset or a host switch, back up what you change and check that the restore works.

## Status

When the owner asks, report by feature and by bug, one short line each: what changed, what is blocked, and what needs a decision.

- Keep three things apart, each under its own label: what is done and checked, what is still open, and what you only suggest. Under each label, one short line per feature or bug; blocked work and pending decisions go under open. Never mix a suggestion into the list of finished work.
- Lead with the feature PRs merged since the last report. Escalate a feature PR that has not moved for two hours, with what would unblock it.
- Call work done only when nothing it started is still running; otherwise list what is still running. Count before you claim a number.
- Give times and durations only as measured, with times read from the system clock. Report review rounds per PR for standard and hard tickets, and each reviewer model's refuted share of the blockers it raised.

## Running unattended

- Work unattended. Do not stop overnight while work remains; a question to the owner pauses only the work that depends on it.
- Keep a short state file: decisions taken and why, what is running, every temporary change with when to undo it (a host taken out, a paused run, a raised limit), and a list for the owner's next look. A successor reads it first.
- After a restart, check which runs survived before you start any again. Reattach to the ones still running and restart only the ones you confirmed dead, from their last clean state: check for a half-built worktree, a pushed branch or an open PR first, and resume from it rather than recreate it. A resumed PR whose head changes needs a new verdict, unless it carries over (`publish-pr`). A run you cannot confirm dead follows Hosts: a fresh branch, with the old PR marked superseded. A duplicate run doubles the load and races the original for pushes and verdicts.
- When the context grows long, hand off to a fresh context gradually. Let running subagents finish, and keep passing their results to the successor until the last one has returned.
