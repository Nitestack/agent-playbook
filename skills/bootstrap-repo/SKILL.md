---
name: bootstrap-repo
description: Set up agent rails in a new or existing repository in tiers (Tier 0 day-zero baseline, Tier 1 multi-agent rails, Tier 2 multi-host publishing) and add repo-scoped stack skills in .claude/skills/ and .agents/skills/. Use when equipping a repo for agents, adding AGENTS.md or CLAUDE.md, or adding project-specific skills.
---

# Repo Bootstrap for Agent-Driven Work

Give a repository what agents need to work in it safely, and nothing it has no use for. Start at **Tier 0** and add a tier only when its trigger is real. Never add infrastructure for a problem the repo does not have.

Templates live in `references/` next to this file. Read only the ones you are about to use. They are a starting shape: what matters is the knowledge from this repo that you put into them.

## Tier 0: day-zero baseline (always)

1. **Learn the repo first.** Read its README, existing agent instruction files (nested ones and those for other tools too), manifests, CI, code comments, tests and recent history. Collect what an agent would get wrong: an invariant that only a comment states, two places that must change together, a command with a trap, a file nobody may edit.
2. **`AGENTS.md`:** from `AGENTS.template.md`. If the repo has one, improve it and keep its rules. It holds the repo's real build, lint and test commands, and every finding from step 1 with its reason, even when a comment beside the code says it too: an agent that edits another file never sees that comment. Leave out what is plain from the code, and delete sections that stay empty.
3. **`CLAUDE.md`:** from `CLAUDE.template.md`, a single line: `@AGENTS.md`. Move what an existing one says into `AGENTS.md` first.
4. **Isolated tests:** tests never read or write user data directories, the user's git config or live databases. If they do, put temp-dir and git-environment isolation in one shared test helper.
5. **Fail-closed CI:** `.github/workflows/ci.yml` with format, lint and test, written to the repo's own toolchain. Use locked dependencies (`--locked`, `--frozen-lockfile`), `permissions: { contents: read }`, and actions pinned to full commit SHAs.
6. **Issue and PR templates**, if work arrives as issues and lands through PRs: copy `ISSUE_TEMPLATE.md` to `.github/ISSUE_TEMPLATE/work-item.md` and `PULL_REQUEST_TEMPLATE.md` to `.github/pull_request_template.md`.

## Tier 1: multi-agent and verified quality

Trigger: two or more agents work in parallel, UI changes need browser checks, or a defect escaped review.

1. **`REVIEW.md`:** from `REVIEW.template.md`. Reviewers are fresh, read-only and independent of the author.
2. **Structural lints:** add an AST or compiler rule only for a failure that has actually recurred.
3. **UI smoke gate (UI repos only):** one production-build browser check. UI changes are verified in a real browser, not only by tests.
4. **Spike ignore:** add `.spikes/`, for throwaway probes, to the committed `.gitignore`, in its own commit if the file exists. `.git/info/exclude` does not travel with the repo. `git check-ignore -q .spikes/probe` must succeed in the repo root and in a linked worktree.
5. **Merge route:** read the default branch's rules (`gh api --hostname <host> repos/<owner>/<repo>/rules/branches/<default>`) and write into `AGENTS.md` whether it has a merge queue and whether it allows squash merges. `publish-pr` needs one of the two. If the repo has neither, report it to the owner and do not pick another merge method.
6. **Merge queue (only when the default branch has one):** every required check must report on the queue's merge-group commit, or each entry times out. Read `references/merge-queue.md` for the trigger and the settings.

## Tier 2: multi-host publishing

Trigger: several hosts write code that lands on a protected branch.

1. **Brokered publishing:** workers hold no push credentials. One publisher identity, serialized by one lock, performs every push.
2. **Owner gate for policy paths:** changes to CI, build, lint, ignore, lockfile, toolchain or agent-instruction files need the owner's signed approval on the exact head.
3. **Host admission:** per-host caps on concurrent heavy jobs, with pause and resume thresholds on memory, pressure and free disk.

## Repo-scoped stack skills

Read `references/stack-packs.md` before you add one. Check for name collisions with the global catalog first, keep each skill to what an agent cannot infer from the code, and mirror the same content into `.claude/skills/` and `.agents/skills/`.

## Constraints

- Respect the repo's existing conventions and package managers.
- Never invent ticket-tracking tables, fake abstractions or premature infrastructure.
- Before you report the bootstrap done, run the build, lint and test commands you document and every check you add, and run the repo's own checks over the files you added. Never run a command that deploys, publishes, or changes or deletes data outside the checkout, or data inside it that neither git nor a rebuild can restore, such as a local database. A throwaway directory is fine. Name what failed, what was already failing, and what you did not run, with the reason.
