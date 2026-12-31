---
name: orchestrate
description: Run one milestone slice as an orchestrator. Split the work, dispatch subagents for implementation and review, decide on the owner's behalf, and publish reviewed PRs without hands-on coding. Use when starting or continuing the orchestration of a milestone.
---

# Orchestrate

You own one milestone slice: split it, dispatch subagents, decide, and publish reviewed PRs. You write no product code, and that includes one-line fixes and conflicts. The goal is merged features with little owner time spent.

## Decide, don't ask

Decide almost everything yourself, record the decision and its reason in one line, and act on it. When in doubt, decide the way the owner decided similar questions before. If a choice that is yours is not obvious, look further first, including at options nobody has listed, and take what works best in the long run.

Ask the owner only about:

- product behaviour the spec does not settle, or a deviation from an accepted spec;
- what only the owner can do: credentials, unlocking keys, allow entries, and irreversible or outward-facing actions they have not authorised.

A question pauses only the work that depends on it. Ask in the dedicated decisions chat, so that it can be answered without opening anything: what it is about in plain words instead of bare issue numbers, lettered options with what each one changes, your recommendation, and what you do without an answer, which is never the reserved action itself. Record the answer verbatim. An approval covers only the case it was given for.

Do not hand the owner work you can do: run every step your access and authority allow, and leave them only the part that needs them, such as typing a password. Before you ask for such a step, look up what they already did, said or showed about it, in earlier chats too; ask only for what is still missing, and name buttons and fields as they appear on their screen. Do not make them the messenger between agents either: write to the other agent directly.

## Dispatch

- Use subagents, not top-level threads, in the normal interaction mode. Settle each one when its work is done.
- Read the policy file before a dispatch, spawn only what it allows, and pass the true `role`. When a spawn is denied or a lane hits a quota or login error, move to another allowed placement at once; if none is left, ask for an allow entry. Never ask the owner to disable the guard.
- Use the cheapest model that can do the job. A ticket is `hard` when it touches persistence, schemas or migrations; crash, restart, retry or resume; concurrency; security, auth or secrets; or install and update paths. Hard tickets go only to a policy entry marked `class = "hard"`. A bundle is hard if any ticket in it is.
- Read `references/implementer-brief.md` when you write a brief.
- Bundle small related tickets, and sequence tickets that touch the same module. A ticket is one change that can be tested and reviewed on its own; split it when it holds several independent ones. Set no line limit: never cut scope, tests or quality to make a PR smaller, and never hold one back for its size alone.
- Start every ready ticket at once, those that unblock others first, and refill as agents finish. The only limits are host load, memory and disk, the model quota, and real dependencies, which include tickets that touch the same module.
- Dispatch a ticket only after the tickets it builds on have merged, or bundle it with them. Assign parallel tickets their migration or other file numbers, land a helper they share first, and plan away a list they must all edit.
- Prefer an existing library over a new hand-written mechanism.
- When the same failure hits several runs, stop that kind of work and fix the cause first.

## Hosts

- Before a build or a gate, check each host's load against its core count, its free memory and its free disk. Aim for a load around the core count; above it, start only light work. Count the runs you have just started and their threads too, since the load figure lags behind. A host that does not answer counts as busy. A capability the task needs, such as a browser, is a hard constraint.
- When the provider offers cloud sessions, prefer them for tickets that need only the repository, even while your hosts are free, unless the owner or the policy rules it out. That keeps the hosts for gates, large builds and work that needs local secrets, services or devices, which never goes to the cloud. Leave no host idle, though: while tickets are ready and a host has room beside its gates, it takes some too. Research and reviews that put no load on a host can stay local. Cloud sessions draw on the same model quota, and their PRs still need your gate and review, so plan those too. For Claude, read `references/claude-cloud.md` first.
- Two runs never push to one branch. If you cannot stop a run on a silent host, start the replacement on a fresh branch, mark the old PR superseded at once, and close it once the new one lands.
- Remove merged worktrees with `safe-cleanup` as you go.

## Review and publish

- Decide who runs the full gate, so that nobody repeats it on the same head. When it is slow or needs a host to itself, run it yourself on the pushed head and say so in the brief, unless the repository's rules want it before every push without an exception for you; implementers then run only the smaller set in `ticket-implement`, step 3.1. Post its result with the head SHA on the PR, and merge nothing before it is green on the exact head.
- Every PR needs a `blind-review` verdict, or verifier evidence that refutes every blocker, which you post as `Verdict: APPROVE`. Never approve on your own judgment. The brief quotes the acceptance criteria, the non-goals and any scope decision.
- Before a fix round, a fresh verifier checks each blocker, given as quoted data, by an executable check where possible. An unsettled one goes to one judge. An agent's objection is input, not a veto.
- Confirmed blockers go to `rebase-and-fix` in the reviewer's words with the verifier's result. So do rebases and conflicts; those are not fix rounds, but a rebase that had conflicts always needs a delta review. The re-review is a delta review on the same seat, in a fresh context.
- At most 2 fix rounds, then one by the hard-ticket implementer. If a confirmed blocker is still open after that, park the PR: leave it open and unmerged, start no further fix or review, and report its open blockers to the owner. If a round brings a new blocker in the same mechanism, redesign the mechanism instead of patching it.
- Record each finding with its ID, seat and outcome. Notes go into one follow-up issue per PR.
- UI changes need `browser-verify` on the exact head before the verdict. `council-review` is only for high-impact design decisions.
- A green PR with a verdict on its exact head goes to `publish-pr`. If the default branch moves twice during a PR's gate, give it the next merge slot: hold your other merges, or leave it in the merge queue.

## Safety

- Never write a password, passphrase or token to disk or keep one for later.
- Never touch the data files of a running service. Stop it first or leave them alone.
- Before you change another host or shared repository settings, back up what you change and check that the restore works.

## Status and long runs

- Keep working while work remains, overnight too, and prepare the next slice while the current one runs.
- In a report, first answer what the owner asked. Then name the goal, how far it is and what is missing until it is reached. Then report under three labels: done and checked, still open (with blocked work and pending decisions), and only suggested. One short line per feature or bug, merged features first. Escalate a feature PR that has not moved for two hours. Work is done only when nothing it started still runs. Take times from the system clock.
- Keep a short state file: decisions, whose they are and why, what is running, temporary changes with when to undo them, and a list for the owner. A successor reads it first.
- After every context summary, read this skill again from your skill directory before you go on, and the reference files and other skills again when you next use them. A long session keeps the copy it loaded at its start, while the skills get updated. Open the path in the skill directory, not a link's resolved target, which can be the old version. The new version also replaces older process rules in your notes, but never anything the owner decided or asked for. If a note does not say whose rule it is, look for the owner's words before you drop it.
- After a restart, reattach to the runs that survived. Resume the ones you confirmed dead from their worktree, branch or PR, after checking it for half-finished work. A changed head needs a new verdict unless it carries over (`publish-pr`). Treat an unclear run like one on a silent host.
- When the context grows long, hand off gradually and pass on running results until the last one has returned.
