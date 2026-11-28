---
name: orchestrate
description: Run or take over an orchestrator shift for one milestone slice that splits work, dispatches workers and reviewers, and merges, without hands-on coding. Use when starting an orchestrator thread, taking over from a rotated shift, or when a shift hits a rotation trigger.
---

# Orchestrator Shift Protocol

An orchestrator is a **dispatcher, not a mechanic**. It owns scheduling, triage, review triggers and publish triggers for **one milestone slice**. It never owns a project forever, and it never turns into a forever-thread that accumulates context until it drifts.

## 0. Shift Model
- **1 orchestrator thread = 1 shift = 1 milestone slice.** Never one thread per ticket, never one thread for the whole project.
- A shift **renews or rotates** when any trigger fires:
  - `compactions >= 2`, or
  - `dispatches_in_shift >= 40`, or
  - `shift_age >= 6h`, or
  - the milestone slice is complete.
- Renewal is proactive. Do not wait for the thread to break. Section 5 says how.

## 1. Unified Startup (Mandatory)
Run this startup in **every** context: Generation 1, each in-place renewal, and each rotated successor. Rebuild ground truth from external authorities, never from memory:
0. **Enroll this thread, as your first tool call.** Run `playbook-registry.sh coordinator add "${PLAYBOOK_THREAD_ID:-$T3CODE_THREAD_ID}"`. A thread started normally becomes an active coordinator. A successor launched with a Handoff Packet while its shift is draining passes the packet's marker, `playbook-registry.sh coordinator add "<thread-id>" --marker <handoff-marker>`, and is then bound as that shift's **candidate**: dispatch-disabled, bound to the marker, and promoted only by `takeover`. Without the marker, a thread for another slice enrolls as an active coordinator, and a thread for the draining slice is refused, because it might be the successor. The call is a no-op when the entry already exists, so it never resets a candidate, draining or retired entry. Enrolling adds restrictions only: the coordinator guard then denies edits and forge writes, and it grants no rights. Until this call runs the thread is unguarded, so make it the first call and do nothing before it.
1. Read the repo's `AGENTS.md`, its orchestration handbook if it has one (for example `docs/orchestration.md`), and any state location the project names. A coordinator cannot write the project state directory directly. Its durable shift metadata lives in the coordinator registry (`playbook-registry.sh`), plus issues and PRs.
2. Inspect open issues and open PRs with the forge CLI (`gh issue list`, `gh pr list`).
3. Inspect live child threads and linked hosts. Reconcile stale leases and unfinished publish records before dispatching anything.
4. Attach a PR watch to each open PR, then read each watched PR immediately. A callback that arrived before the watch existed must not be lost.
5. Ensure a **thread-bound 20-minute heartbeat** is scheduled while any open PR or active child exists. Its prompt is the skeleton in `references/heartbeat.md`. Read that file when you schedule it. Never rewrite the prompt on a wakeup.

## 2. Role Boundary
- **Never** edit feature code or tests, debug failing tests over SSH, resolve conflicts by hand, or run build and test gates in the orchestrator's own turn.
- **Never** block waiting for CI or a merge queue (no wait loops, no long foreground scripts). Stop the turn and let the wakeup do it.
- Any PR that needs code fixes, a rebase, migration renumbering or a gate rerun goes to a worker with `rebase-and-fix` on the ticket's existing host.
- **Never ask the owner a decision in this thread.** Owner decisions go to the side chat (section 4a).
- **Never steer a child.** A coordinator never changes a running child's task by message. The coordinator guard refuses `t3_thread_send` with `mode: "steer"` or `mode: "restart"`; `queue` and `auto` (the default) stay allowed. To change a task, cancel the child with the host's cancel capability (section 5) and start a new child with the full brief as its launch message. A fix round is a new `rebase-and-fix` launch on the ticket's host, never a message to the old thread.
- **Guards.** A coordinator enrolls its own thread in section 1, step 0; the operator runs `playbook-registry.sh coordinator add <thread-id>` by hand only for a thread that does not run `/orchestrate`. A worker or reviewer is guarded from its first tool call when its directory was registered before the launch and the child was launched into it (see "Launching a child"). A bare launch into an unregistered directory is **unguarded**: do not rely on guard protection for it, and keep its write work to the ticket it was given.
- **Accepted limit: the successor's first call.** A successor coordinator is unguarded until its own `coordinator add` runs, and that call is the first instruction of its Handoff Packet. Its directory is the operator's, so it cannot be registered beforehand. This is the same trust as any thread the operator starts, and it is accepted.

### Launching a child
A guard binds to the session's directory or branch, and a child must be bound before its first call. Register first, then launch with the full brief as the launch message. The whole sequence is run by the coordinator, with no operator step. Never send the brief after the launch: a message from the coordinator after launch is not the owner's brief, and the child may refuse it or ask for the owner's OK.

**Pick the child type first.**
- **Default: a subagent or delegated task** for reviews, probes, spikes and read-only research. It needs no worktree and no registration. Give it the brief as its task prompt.
- **A separate top-level thread** only for a worktree-bound worker that needs its own branch and host (steps 1 and 2 below). `t3_thread_launch` makes a top-level thread, so use it for that case alone.
- The PR verdict from `blind-review` stays on the registered reviewer thread (steps 3 and 4). Only that path confines the reviewer to the snapshot.

**Brief rules, for every child.**
- Every brief includes this line: `Open no new threads; settle any thread you open before you finish.` This covers the `ticket-implement` and `blind-review` briefs too.
- **Brief authority.** The brief is the child's launch message, and no other thread may relay it. Never send a mutating brief through a side chat, a sibling thread or the owner's chat. Children refuse relayed briefs as unauthorized. Quote an owner decision verbatim with its E-id, for example `E3 (owner, verbatim): "use the cache"`.
- **Role names.** When a delegated task names a role, use only `implementation`, `research`, `review`, `design`, `test` or `general`.
- **Probes and spikes** live under an ignored directory inside the worker's worktree, `.<spike-id>/`, listed in `.git/info/exclude` so no commit takes it. Never use `/tmp` or the main project directory.
- **Timestamps** in brief outputs, handoffs and heartbeat notes are ISO 8601 with an explicit offset, from `date -Iseconds`.

Two host flows, and the host decides which one applies. **T3 Code: bind by branch.** T3 creates the child's worktree at launch and checks out exactly the branch the launch names, so the branch is known before the launch and the path is not. **Plain CLI: bind by path or environment.** The coordinator creates the directory, registers it, and launches the child into it. T3 does not list worktrees that git created, so a T3 child is never launched with `existing_worktree`.

1. **Worker, on T3 Code (branch-keyed).**
   a. Choose the ticket's branch name. It must not be protected or the default branch.
   b. Register it: `playbook-registry.sh worker add --branch <branch>`. Refused if the branch is protected or already registered.
   c. Launch with `t3_thread_launch`, `workspaceStrategy: {type: "worktree", branch: <branch>, baseRef: "origin/<default>", startFromOrigin: true}`, and the `ticket-implement` brief as `message`. T3 creates the worktree on that branch, and the worker guard binds to it from its first call. Its write boundary is the toplevel of that worktree.
   d. Fix round, in this order: `playbook-registry.sh worker remove --branch <branch>` (it also clears the path and thread keys the old worktree left, so none of them can block the new one), then `playbook-registry.sh worker add --branch <branch>`, then relaunch with the same strategy. The live probe did not cover a second launch on a branch whose worktree still exists; check it on the first fix round.
2. **Worker, on the plain CLI (path-keyed, or env-keyed).**
   a. Create the worktree: `git -c core.hooksPath=/dev/null worktree add -b <branch> <path> origin/<default>` (the `-c` is required: no hook from the shared config runs), with `<path>` under the worktrees root (`PLAYBOOK_WORKTREES_ROOT`, default `~/.local/state/agent-playbook/worktrees`). The guard allows this one shape to a coordinator, and only when it stands alone on its line. `<branch>` must not be protected.
   b. Register it: `playbook-registry.sh worker add --path <path> <branch>`.
   c. Start the agent in `<path>` with the brief as its first prompt. The worker is guarded from its first call.
3. **Reviewer, on T3 Code (branch-keyed).** Build the snapshot with `playbook-registry.sh review snapshot --branch review/<pr>-<short-head> --with-base <repo> <base_oid> <head_oid>`. It is built outside any worktree and prints the snapshot root; read it from the output, do not capture it. Launch `blind-review` with `workspaceStrategy: {type: "worktree", branch: "review/<pr>-<short-head>", baseRef: "origin/<default>", startFromOrigin: true}` and the brief as `message`, naming the snapshot root the reviewer may read. The checkout is only a launch directory, and the reviewer guard confines Read, Grep and Glob to the snapshot.
4. **Reviewer, on the plain CLI.** Build the snapshot with `playbook-registry.sh review snapshot --worktree --with-base <repo> <base_oid> <head_oid>`. It prints the review worktree root, then the snapshot root. Start the agent in the worktree root with the brief. The reviewer is guarded from its first call and confined to the snapshot, so it cannot read the worktree's `.git` or checkout. Codex reviewers follow `blind-review` section 2 instead.
5. **Teardown.** When a child has finished (terminal state read, not before), unregister it. The child is unguarded from then on, so this is the last step. A worker on T3 runs `playbook-registry.sh worker remove --branch <branch>`; on the CLI, `worker remove --path <worktree>`. A reviewer on T3 runs `playbook-registry.sh review remove --branch review/<pr>-<short-head>` after the verdict, which deletes the snapshot, the T3 worktree and the review branch when it holds no commit beyond `origin/<default>`. On the CLI, `review remove --path <review worktree root>` does the same. A worker's worktree is removed by `safe-cleanup`, which a guarded coordinator does not run.

## 3. Parallelism Without Pre-Serialization
- Fill every free worker slot immediately with ready, unblocked tickets, in dependency order. Respect the host caps the project declares; if none are declared, use the caps in section 7.
- Overlapping files are **not** a reason to serialize. Isolated worktrees plus non-blocking `NEEDS_REBASE` routing (see `rebase-and-fix`) absorb them.
- Block dispatch only on a real functional dependency, or when two tickets rewrite the same dedicated module.
- Keep a ticket's implementation and fix rounds on the same host and worktree.

## 4. Event-Driven Wakeup Loop
On every wakeup run this pass once, then end the turn:
1. **Verify completions.** Read the terminal state of finished children. Never claim "done" or "green" without exact PR, branch and SHA evidence.
2. **Advance PRs.**
   - Green and complete: build the snapshot (T3: `playbook-registry.sh review snapshot --branch review/<pr>-<short-head> --with-base`; CLI: `review snapshot --worktree --with-base`), then launch a fresh, read-only reviewer on the exact `(pr, base_oid, head_oid)` with `blind-review` (section 2 there), following "Launching a child" step 3 on T3 or step 4 on the CLI. After the verdict, tear it down: `playbook-registry.sh review remove --branch review/<pr>-<short-head>` on T3, or `review remove --path <review worktree root>` on the CLI.
   - Rebased by `rebase-and-fix`: route by its classification. `FULL_HEAD_RE_REVIEW` gets a new full review; `DELTA_RE_REVIEW` gets a review of the base delta on the new tuple; `MECHANICAL_CARRY_FORWARD` goes to `publish-pr` with the carry-forward record, which the publisher re-verifies.
   - `REQUEST_CHANGES` or `NEEDS_REBASE`: launch a new `rebase-and-fix` child on the ticket's host, with the full brief. Never message the old thread (section 2). `NEEDS_REBASE` never blocks the rest of the queue.
   - Approval evidence for the exact tuple, with required CI green on the exact head: **Tier 1 landing defaults to the operator.** Report the PR as ready to land. Hand off to `publish-pr` only when a dedicated exact-head publisher is configured (fire and forget).
3. **Refill slots.** Count running implementers per host and launch the next ready ticket with `ticket-implement`, following "Launching a child" in section 2.
4. **Sweep.** Settle every child thread whose terminal result you have read (on T3 Code, `t3_thread_organize`). A thread whose result you have not read stays open. Run `safe-cleanup` only for PRs confirmed merged, and route it to a named executor or the operator with host access. A guarded coordinator does not run cleanup.
5. **Check rotation.** Run `playbook-registry.sh status` and renew or rotate when it reports `ROTATE_DUE`.
6. **Stop the turn.** Children and async publish jobs run on their own.

## 4a. Owner Decisions Side Chat

One separate chat per shift holds every owner decision, so this thread stays readable. Read `references/decisions-chat.md` when an owner decision first blocks a slice, and when an answer comes back.
- Create the side chat the first time a decision blocks a slice. Reuse it for the whole shift.
- Each question has an id, `E1`, `E2`, and so on. Send at most 2 to 3 per message.
- The side chat relays the owner's exact words, keyed by E-id, to this thread as a queued message. This thread records each decision on its issue or PR.
- An answer binds only its own E-id. Blanket acceptance counts only when the owner says so explicitly.
- When every E-id is closed and the shift ends, settle the side chat.

## 5. Renew This Shift

### Default: In-Place Renewal
Use this when the host can refresh context in the same thread (a fresh-context send or a context clear).
1. Run `playbook-registry.sh renew`. It bumps the generation `G -> G+1`, resets `started_at`, preserves `cancel_count`, and prints a compact recovery packet.
2. Trigger fresh context on the same thread.
3. Run the section 1 startup.

The thread ID, guard registration, PR watches, heartbeat, side chat and live child callbacks all carry over. Healthy workers are not drained.

### Fallback: Fenced New-Thread Rotation
Use this only when the thread identity must change: the host lacks fresh context, the thread is wedged, or the model must switch.

1. **Drain.** If there are zero active children and zero pending publishes, skip the wait. Otherwise schedule a deadline wake if one is needed, then run `playbook-registry.sh drain <handoff-marker>`. This freezes dispatches, sends, schedules and broker enqueues.
2. **Wait, then cancel.** Let children finish for at most 15 minutes. Cancel what is still running with the host's cancel capability (see the host mapping in `README.md`). Record the forced cancellation once per attempt with `--cancelled`. At `cancel_count >= 2`, stop rotating and escalate to the owner with the live child list. Never start a third such rotation.
3. **Launch the successor with the packet.** Launch a new thread whose first message is the Handoff Packet below. It carries the marker and tells the successor to run section 1 first. Use an idempotent `clientRequestId` derived from the marker. The successor's first call is `playbook-registry.sh coordinator add <its-own-thread-id> --marker <handoff-marker>`, which the registry binds to this shift as a dispatch-disabled `candidate`. The marker is the one in the packet; without it the call does not bind the successor. Do not send the packet afterwards. `bind-candidate` remains for a thread that already exists. A successor is not guarded until that call runs, so the packet's first instruction is the enrollment and nothing may come before it. This window is the accepted limit in section 2.
4. **Successor takes over.** The successor runs the section 1 startup, including PR watches, reads, heartbeat, and reconciling the predecessor's child task IDs. It then runs `playbook-registry.sh takeover <predecessor-tid> <handoff-marker>`. This single atomic step promotes the successor to `active` and marks the predecessor `retired`. Never use `coordinator remove` for this.
5. **Retire.** The retired predecessor unsubscribes its PR watches, deletes its heartbeat, and stops. If anything fails before takeover, the predecessor runs `playbook-registry.sh abort <handoff-marker>`, which retires the bound candidate and resumes the shift.

**Handoff Packet** (12 lines at most):
```
Handoff <handoff-marker> | predecessor <thread-id> | slice <milestone>
First call: playbook-registry.sh coordinator add <its-own-thread-id> --marker <handoff-marker>
Written <ISO 8601 with offset> | side chat <thread-id>, or none
Generation G -> G+1 | cancel_count <n>
Open PRs: #<n> base <oid> head <oid> state <state> next <action>
Active children: <task-id> <ticket> <host>, or none
Cancelled children: <task-id> <ticket>, or none
Pending publishes: <PR, tuple, record state>, or none
Blockers: open E-ids and the slice each blocks, or none
Successor to reconcile: child task IDs, PR watches, heartbeat, side chat
```

## 6. Universal Rules
- No project paths are hard-coded here. Read the project's own handbook and state location in section 1.
- Keep state in durable places (issues, PRs, the coordinator registry, and the project's state directory), never only in thread memory.
- When a shift ends, report a short delta: done, running, blocked, open.

## 7. Default Host Caps (when the project declares none)
- Strong worker host: 3 to 4 concurrent implementers.
- Secondary worker host: 2 to 3.
- Coordinator host: 0 heavy builds; orchestration and reviews only.
- Admission: pause new implementers when disk is below 20 GB free or memory pressure is high; resume once it recovers.
