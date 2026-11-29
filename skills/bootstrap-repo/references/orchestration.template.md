# Orchestration

<!-- Bootstrap note: Tier 1 sections apply to any repo with parallel agents.
     Tier 2 sections apply only to a multi-host repo that publishes. Delete what does not apply. -->

## Tier 1: roles and capacity

| Role | Does | Does not |
|---|---|---|
| Orchestrator | Splits work, dispatches, triages, triggers review and publish | Edit code, run build gates, resolve conflicts by hand |
| Implementer | Implements one issue in its own worktree, opens a PR | Push to the default branch, merge |
| Reviewer | Reviews one exact `(PR, base, head)` tuple from a read-only snapshot | Write anything |
| Fixer | Applies review findings and rebases a PR on its ticket's host | Start new tickets |

- **Host admission:** no fixed count of implementers, reviewers or council seats. Each host admits a launch by its measured load (memory use, pressure, free disk, with pause and resume thresholds) and by quota (`orchestrate` skill, section 7). Coordinator host: no heavy builds.
- **Hotspot files** (module roots, manifests, lockfiles, registration files) are expected conflict points. They never block dispatch.
- **Rotation:** one orchestrator per shift. Rotate on `age >= 6h`, `runs >= 60` or `items >= 600` since the generation's baseline, or milestone completion.
- **Wakeup:** on each wakeup, verify completions by exact SHA, advance PRs, refill free slots, and stop. Never wait in a loop.
- **State and registry:** coordinator registry `<registry path>`, written only by `playbook-registry.sh`. Project state directory `<state path>`. A coordinator does not write the state directory directly.
- **Child threads:** a separate thread is for a worktree-bound worker or a registered reviewer thread. A formal verdict on an exact tuple is never a subagent: it takes the registered reviewer thread, or a read-only snapshot in a Codex sandbox. Every child brief says: open no new threads; settle any thread you open before you finish.
- **Shift record:** the slice's tracking issue `<shift-issue>` holds the shift record comments (active coordinator, side chat). The newest trusted one is the lookup for the heartbeat, the side chat and any successor.
- **Policy in the shift record:** holds, lanes, owner decisions and the child ledger live in the shift record comments, not in the heartbeat prompt. The `orchestrate` skill, `references/shift-record.md`, defines them.
- **Shift record authors:** `"<operator>", "<coordinator-account>"`. Only these GitHub logins may write a shift record: the operator's account and the coordinator's own account. Readers ignore every other author.
- **Spike prefix:** `.spikes/` is listed in the committed `.gitignore` (added by bootstrap, Tier 1 step 5), so every worktree inherits it. A spike checks it with `git check-ignore` before it writes there.
- **Reviewer policy:** `docs/review-policy.md`, from `review-policy.template.md`. It sets the reviewer's provider, model and effort per review role. Its `Role lanes` table binds every role, the coordinator and the council judge included (`orchestrate`, section 2). The coordinator reads it and never edits it.
- **Verdict record:** every verdict is posted verbatim as a PR comment before any enqueue or merge (`blind-review` section 5). `publish-pr` refuses a merge without one for the exact head.
- **Merge method:** `<rebase | squash | merge>`, one concrete method. It must qualify under section 1 of the `publish-pr` skill's merge-path reference: enabled in the repository, allowed by every active `pull_request` rule, and not `merge` when linear history is required. Check it as the bootstrap step in `SKILL.md`, Tier 1, step 7, and again when the rules change.
- **Owner decisions:** one side chat per shift, with questions keyed `E-<shift>-<n>` in the shift's namespace, where `<shift>` is the shift id. Legacy bare `E<n>` ids stay valid. Its rules are in the `orchestrate` skill, `references/decisions-chat.md`.
- **Decision ledger:** `<decision-ledger>`, one project-wide issue, created once per project. Its trusted `E-ledger |` comments list the ids of every shift namespace. Each shift's owner decisions side chat writes only the lines of its own namespace (`orchestrate` skill, `references/owner-decisions.md`, section 4).
- **Wakeup and heartbeat owner:** `<orchestrator role>` schedules a thread-bound 20-minute heartbeat while open PRs or active children exist, and runs the rotation pass in the `orchestrate` skill's `references/rotation.md` on each run.
- **Tier 1 landing owner:** the coordinator lands its own direct `APPROVE` on the exact head, with the one `gh pr merge --match-head-commit` form the coordinator guard allows (`orchestrate` skill, section 4). Any other publish, such as a carry-forward, is the `operator`'s. Name a dedicated publisher only once it is configured with a durable intent record: `<publisher or none>`. Cleanup (`safe-cleanup`) runs on that owner, never on a guarded coordinator.
- **Docs-only paths:** `<none declared>` by default. With none declared, automatic carry-forward is disabled and every base delta gets a delta or full re-review. List the globs to enable it: `<docs/** ...>`.
- **Gate-defining paths:** `<CI, build, lint, ignore, lockfile, toolchain, agent-instruction, policy and migration paths>`.

## Tier 2: publishing across hosts

- Workers hold no push credentials. Only the publisher pushes, under one lock.
- Policy paths (CI, build, lint, ignore, lockfile, toolchain, agent instructions) need the owner's signed approval on the exact head.
- Admission: pause new heavy jobs above `<memory %>` memory use, pressure `some avg10 > <n>`, or below `<gb>` GB free disk. Resume below the lower thresholds.
