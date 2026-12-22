# agent-playbook: Blueprint

This is the living architecture document for the agent playbook. It is portable: it names no hosts, accounts or private repositories. The rationale and the round-by-round history live in the [archive](archive/README.md), which is frozen and never loaded at runtime.

## Tiers

Adopt the tiers in order. Move to the next tier only when its trigger is real.

| Tier | Applies to | What you turn on |
|---|---|---|
| **Tier 0** (solo or quick repo) | Scripts, experiments, configuration repos | A lean global skill baseline, a short `AGENTS.md` with verifiable commands, and repo-scoped stack skills |
| **Tier 1** (active product repo) | Any repo with pull requests and parallel agents | Tier 0, plus the `orchestrate` skill, the guard's spawn allowlist, `blind-review`, and `browser-verify` for UI repos |
| **Tier 2** (multi-host publishing) | Several hosts writing code that lands on a protected branch | Tier 1, plus brokered publishing (workers hold no push credentials), an owner gate for policy paths, and per-host admission control |

Bootstrap a repo with the `bootstrap-repo` skill. It reads only the templates for the tier it is applying.

## 1. Global skill baseline

Deploy skills as files, not as code:

- **Filter:** deploy only `SKILL.md` and `references/**/*.md`. Scripts, shims and embedded hooks from external packs are never materialized.
- **Assertions:** fail the build on duplicate directory names, duplicate frontmatter `name:` values, or references to files that were stripped.
- **Collisions:** check the global catalog against each repo's stack skills before a name is chosen. A repo skill named like a global one is silently shadowed.
- **Size:** keep the global set small. The consensus baseline is **28** skills: the ten workflow skills in this repository plus about eighteen vetted, domain-agnostic skills for debugging, planning, testing, git hygiene, security review and verification.

Stack-specific skills (a framework, a language's build tool, a deploy stack) live in the repo, under `.claude/skills/` and `.agents/skills/`. See `skills/bootstrap-repo/references/stack-packs.md`.

## 2. Orchestration and the guard

- **Subagents, not threads:** an orchestrator splits one milestone slice, dispatches subagents for ticket work and review, and publishes finished PRs. It does not write product code itself. See `skills/orchestrate`.
- **Owner controls:** the owner decides which model, effort and provider lane each role may start. The `playbook-guard` binary (`guard/`) enforces that as a spawn allowlist with an optional `until` time per entry, and can deny tools per role. A spawn that no entry allows is denied. The guard reads only hook JSON, never shell commands, and exits 0 when no policy file exists.
- **Rules as skill text:** the rest is in the skills. The orchestrator decides almost everything itself. It asks the owner short questions in a decisions chat only about product behaviour, spec deviations and what only the owner can do, such as credentials and guard allow entries. Never ask the owner to disable the guard. Record owner decisions verbatim. A PR gets at most two fix rounds and one last round by the hard-ticket implementer, then it is parked (`skills/orchestrate`).
- **Unattended work:** an orchestrator works without waiting for the owner unless a decision blocks it. It hands off to a fresh context gradually, without interrupting running work.

The guard stops a well-meaning agent from drifting. It is not a defense against a determined adversary; the hard boundaries are the credential and publishing boundaries in Tier 2.

## 3. Independent review

- **Context, not vendor:** an independent reviewer starts with a fresh context, has read-only tools, and checks one exact head. The same provider as the author is enough.
- **Inputs:** the reviewer gets the PR tuple (PR, base SHA, head SHA), the scope (acceptance criteria and non-goals) and, on a re-review, the earlier blockers. It never gets the author's self-assessment or the author's transcript. See `skills/blind-review`.
- **Verdict:** a plain PR comment, `Verdict: APPROVE` or `Verdict: REQUEST_CHANGES`, that names the head SHA. Only a `BLOCKER` (with `file:line`, failure scenario, broken contract and reproduction) leads to `REQUEST_CHANGES`; everything else is a note for a follow-up issue. A verdict counts only for the head it names, so a new head needs a new review, unless a clean rebase carries it over (`skills/publish-pr`).
- **Councils:** high-impact design decisions use `skills/council-review`: owner-approved seats work blind first, then discuss, then reach consensus.

## 4. Publishing (Tier 2)

- **No push credentials on workers.** Workers commit locally and read from the remote. They hand the publisher the branch and the expected head SHA; a single publisher identity, serialized by one lock, performs every push, feature branches included.
- **Publish only a green, reviewed head.** CI is green on the exact head, and a verdict comment approves that head. The PR then goes to the merge queue where the repository has one, enqueued with the expected head SHA. Otherwise it is squash-merged with the expected head SHA, so the forge refuses the merge if the head moved. See `skills/publish-pr`.
- **Re-review after changes.** A fix makes a new head, which is reviewed again. A rebase does too, unless the approval carries over under the conditions in `skills/publish-pr`.
- **Owner gate:** changes to CI, build, lint, ignore, lockfile, toolchain or agent-instruction files need the owner's signed approval on the exact head.

## 5. Host admission and containment

- **Caps:** derive per-host concurrent job caps from core count and memory. The coordinator host runs no heavy builds.
- **Hysteresis:** pause new heavy jobs when memory use or pressure stall information (where available) rises above the high threshold, or free disk falls below its floor; resume once they are back past the low threshold.
- **Out-of-memory:** run a user-slice out-of-memory daemon with the pressure-kill policy on worker hosts.
- **Credential separation:** no owner token in any agent shell. No agent has general passwordless `sudo`.

## 6. Lean host configuration switch

Deploy a host configuration only from an exact, verified revision. This is a sketch; the lean form is the default.

1. Take an exclusive lock.
2. As the unprivileged operator, check that the tree is clean and create a single-ref bundle in a private directory.
3. As root, fetch the bundle into a fresh, root-owned bare repository with system and global git config disabled and a pinned signing program. Verify the owner's signature on the revision and refuse a rollback below the last deployed revision.
4. Export the verified revision to a fresh directory. Show a diff of the sensitive paths (policy, allowed signers, hooks). Require a human confirmation.
5. Switch. On success, record the revision. On failure, stop and leave the decision to the operator at the console.

## Reading guide

- Start a new repo: `skills/bootstrap-repo/SKILL.md`, then the tier's templates.
- Run a milestone: `skills/orchestrate/SKILL.md`.
- Implement one issue: `skills/ticket-implement/SKILL.md`.
- Review a head: `skills/blind-review/SKILL.md`.
- Land a reviewed PR: `skills/publish-pr/SKILL.md`.
- Fix or rebase a PR: `skills/rebase-and-fix/SKILL.md`.
- Verify UI changes: `skills/browser-verify/SKILL.md`.
- Recover disk space: `skills/safe-cleanup/SKILL.md`.
- Learn from a run: `skills/session-miner/SKILL.md`.
- Decide a high-impact design question: `skills/council-review/SKILL.md`.
- Guard setup and policy: `guard/README.md`.
