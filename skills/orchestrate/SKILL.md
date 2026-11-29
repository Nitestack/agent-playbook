---
name: orchestrate
description: Run or take over an orchestrator shift for one milestone slice that splits work, dispatches workers and reviewers, and merges, without hands-on coding. Use when starting an orchestrator thread, taking over from a rotated shift, or when a shift hits a rotation trigger.
---

# Orchestrator Shift Protocol

An orchestrator is a **dispatcher, not a mechanic**. It owns scheduling, triage, review triggers and publish triggers for **one milestone slice**. It never owns a project forever, and it never turns into a forever-thread that accumulates context until it drifts.

## 0. Shift Model
- **1 orchestrator thread = 1 shift = 1 milestone slice.** Never one thread per ticket, never one thread for the whole project.
- A shift **renews** when any trigger fires:
  - `shift_age >= 6h`, or
  - the thread's size passes `runs >= 60` or `items >= 600` since the generation's baseline.
- The heartbeat runs the rotation pass every time (`references/rotation.md`) from host facts, so renewal needs no registry entry. Renewal is automatic and proactive, one per trigger, and it never waits for the thread to break. Section 5 says how.
- A **complete slice retires** the coordinator instead (section 5, "Shift End").

## 1. Unified Startup (Mandatory)
Run this startup in **every** context: Generation 1, each in-place renewal, and each rotated successor. Rebuild ground truth from external authorities, never from memory:
0. **Enroll this thread, as your first tool call.** Run `playbook-registry.sh coordinator add "${PLAYBOOK_THREAD_ID:-$T3CODE_THREAD_ID}"`. A thread started normally becomes an active coordinator. A successor launched with a Handoff Packet while its shift is draining passes the packet's marker, `playbook-registry.sh coordinator add "<thread-id>" --marker <handoff-marker>`, and is then bound as that shift's **candidate**: dispatch-disabled, bound to the marker, and promoted only by `takeover`. Without the marker, a thread for another slice enrolls as an active coordinator, and a thread for the draining slice is refused, because it might be the successor. The call is a no-op when the entry already exists, so it never resets a candidate, draining or retired entry. Enrolling adds restrictions only: the coordinator guard then denies edits and forge writes, and it grants no rights. Until this call runs the thread is unguarded, so make it the first call and do nothing before it.
1. Read the repo's `AGENTS.md`, its orchestration handbook if it has one (for example `docs/orchestration.md`), and any state location the project names. A coordinator cannot write the project state directory directly. Its durable shift metadata lives in the coordinator registry (`playbook-registry.sh`), plus issues and PRs.
2. Inspect open issues and open PRs with the forge CLI (`gh issue list`, `gh pr list`).
3. Inspect live child threads and linked hosts. Reconcile stale leases and unfinished publish records before dispatching anything.
4. Attach a PR watch to each open PR, then read each watched PR immediately. A callback that arrived before the watch existed must not be lost.
5. **Legacy schedules, before the shift record.** List the scheduled heartbeats bound to this thread, and find each one whose prompt lacks `Template version: 2`. Delete it (`delete_scheduled_task`), or, if the host can only disable it, disable it and confirm it cannot fire. Its steps run before any check in the shift record, so nothing below may run while one can still fire: do not read, repair or validate the record, and do not schedule anything, until none is left. If it cannot be deleted or disabled, or the listing fails, stop this startup and report it to the operator. **Rollout:** when v2 is adopted, every legacy heartbeat bound to this thread (one whose prompt lacks `Template version: 2`) is deleted or rewritten from the v2 template before the startup goes on. A startup that finds one deletes it first, before the record repair and before any new heartbeat is scheduled, then follows `references/heartbeat.md` ("Migration"). A legacy schedule is never left running beside the v2 one, because its own steps run before any gate in them.
6. **Shift record.** The shift's durable lookup is a comment on the slice's tracking issue, `<shift-issue>`. Create that issue at the start of the slice if the project has none. Only a record written by a trusted author counts: the operator's account and the coordinator's own GitHub account, named in the handbook's `Shift record authors:` line. Filter on the author login, then validate the record (`references/shift-record.md`). Read the full comment list with `gh`, never a host issue-read that returns only recent comments. Read the newest trusted record:
   ```bash
   gh issue view <shift-issue> --json comments --jq '[.comments[] | select(.author.login | IN("<operator>", "<coordinator-account>")) | select(.body | startswith("Shift record |"))] | last | .body'
   ```
   A record that fails validation counts as unreadable. Never fall back to an older one. If no trusted record exists, post one with `gh issue comment <shift-issue>`:
   ```text
   Shift record | slice <milestone> | written <ISO 8601 with offset>
   Shift: <shift id: this record's written time on Generation 1, copied unchanged after>
   Active coordinator: <this thread-id>
   Side chat: <side-chat thread-id, or none>
   Predecessor: <thread-id, or none>
   Generation: 1
   Generation started: <this record's written time, the same as the shift id>
   Baseline: runs <r>, items <i>
   ```
   The last three lines are the renewal fields, from this thread's header counts (`references/shift-record.md`, "Renewal fields"). Post a new record, never an edit, whenever the active coordinator or the side chat changes. An in-place renewal keeps the four fields and posts a record only to write its generation (`references/rotation.md`). Re-registering or restarting in the same generation never changes `Generation started` or `Baseline`. A newest record with no renewal fields is a legacy record: repair it only after step 5 has finished, with the legacy repair in `references/shift-record.md`, and read it back before step 7.
7. Ensure a **thread-bound 20-minute heartbeat** is scheduled while any open PR or active child exists, after step 6 so its first run finds a valid record. Its prompt is generated only from the heartbeat template shipped with the `bootstrap-repo` skill (`heartbeat.template.md`, which carries its `Template version:` line), filled as `references/heartbeat.md` says. Never hand-edit it, and never rewrite it on a wakeup. Step 5 has already removed every legacy heartbeat bound to this thread, so this step schedules only the v2 one.

## 2. Role Boundary
The host's own orchestration rules apply to every child and are not repeated here; this section keeps only the playbook's guard, shift and publish rules.
- **Never** edit feature code or tests, debug failing tests over SSH, resolve conflicts by hand, or run build and test gates in the orchestrator's own turn.
- **Never** block waiting for CI or a merge queue (no wait loops, no long foreground scripts). Stop the turn and let the wakeup do it.
- Any PR that needs code fixes, a rebase, migration renumbering or a gate rerun goes to a worker with `rebase-and-fix` on the ticket's existing host.
- **Reviewer policy.** The reviewer comes from the project's `docs/review-policy.md`, never from the coordinator's own choice; an unavailable reviewer keeps the gate closed (`blind-review`, section 1).
- **Never ask the owner a decision in this thread.** Owner decisions go to the side chat (section 4a).
- **Never change a running child's task by message.** The coordinator guard refuses `t3_thread_send` with `mode: "steer"` or `mode: "restart"`, but `queue` and `auto` still pass. To change a running child's task, cancel it with the host's cancel capability and launch a replacement with the full brief. A fix round is a new `rebase-and-fix` launch on the ticket's host, with the full brief, never a message to the old thread.
- **Guards.** A coordinator enrolls its own thread in section 1, step 0; the operator runs `playbook-registry.sh coordinator add <thread-id>` by hand only for a thread that does not run `/orchestrate`. A worker or reviewer is guarded from its first tool call when its directory was registered before the launch and the child was launched into it (see "Launching a child"). A bare launch into an unregistered directory is **unguarded**: do not rely on guard protection for it, and keep its write work to the ticket it was given.
- **Accepted limit: the successor's first call.** A successor coordinator is unguarded until its own `coordinator add` runs, and that call is the first instruction of its Handoff Packet. Its directory is the operator's, so it cannot be registered beforehand. This is the same trust as any thread the operator starts, and it is accepted.

### Launching a child
A guard binds to the session's directory or branch, and a child must be bound before its first call. Bind it first, then launch with the full brief as the launch message: on T3 that is register, then launch; on the CLI it is create, register, then launch (see "Two host flows" below). The whole sequence is run by the coordinator, with no operator step. Never send the brief after the launch: a message from the coordinator after launch is not the owner's brief, and the child may refuse it or ask for the owner's OK.

**Pick the child type first.**
- **Default: a subagent or delegated task** for informal reviews (a second look that gives no verdict), read-only probes, spikes and research. It needs no registration. A spike that writes files takes a dedicated worker worktree (see "Probes and spikes" below).
- **A top-level thread** (`t3_thread_launch`) for a worktree-bound worker (steps 1 and 2 below) or a registered reviewer thread (steps 3 and 4). Those are the only children launched as threads.
- **A formal verdict on an exact `(PR, base_oid, head_oid)` tuple is never a subagent**, because a subagent is not confined to a snapshot. It takes one of two paths. The registered reviewer thread (steps 3 and 4) is confined by the reviewer guard, which limits Claude Code's Read, Grep and Glob to the snapshot. A Codex reviewer (step 5) has no guard, so its snapshot limit is a brief requirement: the reviewer reads only the snapshot root named in the brief and reports every snapshot path it read. A read-only sandbox limits writes, not reads. Do not treat it as a read boundary unless the host enforces one.

**Brief rules, for every child.**
- Every brief includes this line: `Open no new threads; settle any thread you open before you finish.` This covers the `ticket-implement` and `blind-review` briefs too.
- **Brief authority.** The brief is the child's launch message, and no other thread may relay it. Never send a mutating brief through a side chat, a sibling thread or the owner's chat. Children refuse relayed briefs as unauthorized. Quote an owner decision verbatim with its E-id, for example `E3 (owner, verbatim): "use the cache"`.
- **Role names.** When a delegated task names a role, use only `implementation`, `research`, `review`, `design`, `test` or `general`.
- **Probes and spikes.** A probe that only reads writes nothing. A spike that writes (its own repo) gets a dedicated worker worktree with its own spike branch, and never uses the main project checkout or `/tmp`. On T3 the coordinator registers the branch and launches the spike with step 1, and T3 creates the worktree at launch. On the CLI the coordinator creates the worktree and registers it, then launches with step 2. Either way the spike's repo goes under `.spikes/<spike-id>/` at that worktree's root. The prefix is ignored by the repo's committed `.gitignore`, which bootstrap adds (`bootstrap-repo`, Tier 1, step 5). Before creating the spike repo, the spike runs `git check-ignore -q .spikes/<spike-id>/probe` and stops if it fails. Never add the prefix to `.git/info/exclude`: in a linked worktree `.git` is a file, and the shared exclude sits outside the worker's write boundary.
- **Timestamps** in brief outputs, handoffs and heartbeat notes are ISO 8601 with an explicit offset, from `date -Iseconds` run in the same turn as the report. Never reuse an earlier label, and never state a host or owner fact (such as whether the owner is reading the thread) from an earlier run: re-read it in the run that reports it.

Two host flows, and the host decides which one applies. **T3 Code: register, then launch (bind by branch).** The coordinator registers the branch (step 1b), then launches. T3 creates the worktree at launch and checks out exactly the branch the launch names, so the branch is known before the launch and the path is not. The coordinator never creates a T3 worktree itself. **Plain CLI: create, register, then launch (bind by path or environment).** The coordinator creates the worktree (step 2a), registers its path (step 2b), and launches the child into it. T3 also lists worktrees that git created and can launch into one with `existing_worktree`. The kit does not use that form for guarded children, because the guards are tested only on the branch-keyed form.

1. **Worker, on T3 Code (branch-keyed).**
   a. Choose the ticket's branch name. It must not be protected or the default branch.
   b. Register it: `playbook-registry.sh worker add --branch <branch>`. Refused if the branch is protected or already registered.
   c. Launch with `t3_thread_launch`, `workspaceStrategy: {type: "worktree", branch: <branch>, baseRef: "origin/<default>", startFromOrigin: true}`, and the `ticket-implement` brief as `message`. T3 creates the worktree on that branch, and the worker guard binds to it from its first call. Its write boundary is the toplevel of that worktree.
   d. Fix round, in this order: `playbook-registry.sh worker remove --branch <branch>` (it also clears the path and thread keys the old worktree left, so none of them can block the new one), then `playbook-registry.sh worker add --branch <branch>`, then relaunch with the same strategy. The live probe did not cover a second launch on a branch whose worktree still exists; check it on the first fix round.
2. **Worker, on the plain CLI (path-keyed, or env-keyed).**
   a. Create the worktree: `git -c core.hooksPath=/dev/null worktree add -b <branch> <path> origin/<default>` (the `-c` is required: no hook from the shared config runs), with `<path>` under the worktrees root (`PLAYBOOK_WORKTREES_ROOT`, default `~/.local/state/agent-playbook/worktrees`). The guard allows this one shape to a coordinator, and only when it stands alone on its line. `<branch>` must not be protected.
   b. Register it: `playbook-registry.sh worker add --path <path> <branch>`.
   c. Start the agent in `<path>` with the brief as its first prompt. The worker is guarded from its first call.

**Every reviewer path (steps 3 to 5):** before launch, resolve the `Reviewer:` line from the default branch's policy or the owner's recorded substitute, and the `Severity bar:` line from the default-branch policy or a recorded owner decision (`default` when neither sets one), write both into the brief (`blind-review` section 1), and run the section 2a checks (read-only launch, canary check, pre-launch snapshot digest). After the verdict, the returned `Reviewer:` and `Severity bar:` lines must each equal the one in the brief, and the post-verdict snapshot digest must match. A mismatch, a missing line or a missing digest discards the verdict and keeps the gate closed. Probes the reviewer requests run in a probe child that the coordinator launches, never in its own turn (`blind-review` section 4a, and its adversarial-probes reference).

3. **Reviewer, on T3 Code (branch-keyed).** Build the snapshot with `playbook-registry.sh review snapshot --branch review/<pr>-<short-head> --with-base <repo> <base_oid> <head_oid>`. It is built outside any worktree and prints the snapshot root; read it from the output, do not capture it. Launch `blind-review` with `workspaceStrategy: {type: "worktree", branch: "review/<pr>-<short-head>", baseRef: "origin/<default>", startFromOrigin: true}` and the brief as `message`, naming the snapshot root the reviewer may read. The checkout is only a launch directory, and the reviewer guard confines Read, Grep and Glob to the snapshot.
4. **Reviewer, on the plain CLI.** Build the snapshot with `playbook-registry.sh review snapshot --worktree --with-base <repo> <base_oid> <head_oid>`. It prints the review worktree root, then the snapshot root. Start the agent in the worktree root with the brief. The reviewer is guarded from its first call and confined to the snapshot, so it cannot read the worktree's `.git` or checkout. Codex reviewers take step 5 instead.
5. **Codex reviewer, label-only (no registration).** Build the snapshot under a label with `playbook-registry.sh review snapshot codex-pr-<n> "$repo" <base_oid> <head_oid>`, which registers no directory. Start Codex with the snapshot root as its working directory and its read-only sandbox set on the launch command, never in a config file inside the snapshot. Follow `blind-review` sections 2 and 2a for the rest of the launch, including the canary check and the snapshot digest. The brief names the snapshot as an absolute path, makes it the only read scope, and requires the reviewer to report every snapshot path it read. The working directory and the sandbox do not enforce that scope unless the host does.
6. **Teardown.** When a child has finished (terminal state read, not before), unregister it. The child is unguarded from then on, so this is the last step. A worker on T3 runs `playbook-registry.sh worker remove --branch <branch>`; on the CLI, `worker remove --path <worktree>`. A reviewer on T3 runs `playbook-registry.sh review remove --branch review/<pr>-<short-head>` after the final verdict (never after a provisional one, which still needs the snapshot), which deletes the snapshot, the T3 worktree and the review branch when it holds no commit beyond `origin/<default>`. On the CLI, `review remove --path <review worktree root>` does the same. A Codex label snapshot is removed with `playbook-registry.sh review remove codex-pr-<n>`. A worker's worktree is removed by `safe-cleanup`, which a guarded coordinator does not run.

## 3. Parallelism Without Pre-Serialization
- Fill every free worker slot immediately with ready, unblocked tickets, in dependency order. Respect the host caps the project declares; if none are declared, use the caps in section 7.
- Overlapping files are **not** a reason to serialize. Isolated worktrees plus non-blocking `NEEDS_REBASE` routing (see `rebase-and-fix`) absorb them.
- Block dispatch only on a real functional dependency, or when two tickets rewrite the same dedicated module.
- Keep a ticket's implementation and fix rounds on the same host and worktree.

## 4. Event-Driven Wakeup Loop
On every wakeup run this pass once, then end the turn:
1. **Stale-prompt gate, then rotation, first.** If this wakeup is a scheduled heartbeat run (the host delivered it from the heartbeat schedule bound to this thread; judge it by that event, never by the prompt's first line), the check on the stored prompt text comes before any step of that text is read as an instruction or run, whatever the stored text says. The prompt must contain the exact line `Template version: 2` and the step names of the v2 skeleton in `heartbeat.template.md` ("Stale check and shift record", "Rotation first", "Wakeup pass"). A scheduled-run prompt that fails this, including a legacy one with another version line or none, reports `STALE HEARTBEAT: prompt not generated from the template` and stops the turn. It runs none of its own steps, including a step that retires, tears down, posts or dispatches, so nothing else runs. This check depends on the run following this rule, so the rollout in step 6 removes every legacy schedule before v2 is adopted, and `references/heartbeat.md` ("Migration") says how. Otherwise run the pass in `references/rotation.md` before anything else, measured from the newest trusted record's `Generation started` and `Baseline` and the thread's header. It handles a shift that is ending (a shift end runs only "Slice complete: retire", through teardown), a slice that is complete, a pending renewal and the triggers. The pass returns `PROCEED` or `STOP` (`rotation.md`, "Result"). On `STOP`, stop the turn: nothing else runs in this wakeup. Only `PROCEED` continues.
2. **Verify completions.** List live children from the host's task or thread listing, which also shows unregistered subagents. `playbook-registry.sh status` reports only the coordinator, so it cannot find children. Read the terminal state of each finished child. Never claim "done" or "green" without exact PR, branch and SHA evidence.
3. **Advance PRs.**
   - Green and complete: build the snapshot (T3: `playbook-registry.sh review snapshot --branch review/<pr>-<short-head> --with-base`; CLI: `review snapshot --worktree --with-base`; Codex: `review snapshot codex-pr-<n>`), then launch a fresh, read-only reviewer on the exact `(pr, base_oid, head_oid)` with `blind-review`. Use "Launching a child" step 3 on T3, step 4 on the CLI, or step 5 for a Codex reviewer. A verdict that requests probes is provisional: keep the snapshot, launch the probe child, and have a read-only reviewer (the same one, or a fresh one on the same tuple) issue the final verdict from its results (`blind-review` section 4a). Probes that cannot run stay `unmeasured` with a one-line reason, and the final verdict says so. Only the final verdict counts. Then tear the reviewer down with the matching command in "Teardown" (step 6).
   - Rebased by `rebase-and-fix`: route by its classification. `FULL_HEAD_RE_REVIEW` gets a new full review; `DELTA_RE_REVIEW` gets a review of the base delta on the new tuple; `MECHANICAL_CARRY_FORWARD` goes to `publish-pr` with the carry-forward record, which the publisher re-verifies.
   - `REQUEST_CHANGES` or `NEEDS_REBASE`: launch a new `rebase-and-fix` child on the ticket's host, with the full brief. Never message the old thread (section 2). `NEEDS_REBASE` never blocks the rest of the queue. For a `REQUEST_CHANGES`, check the round cap **before** launching: if this verdict's round is past the cap, launch nothing and escalate with the HOLD default (`rebase-and-fix` section 2b). A standalone `NEEDS_REBASE`, with no `REQUEST_CHANGES`, is not a round: launch it without a cap check.
   - A final APPROVE verdict (not a provisional one) for the exact tuple, with required CI green on the exact head: the verdict must exist as a PR comment before any enqueue or merge. First read the PR's full comment list with `gh pr view <n> --json comments --jq '.comments[] | select(.author.login | IN("<operator>", "<coordinator-account>")) | .body'`. Skip the post only when a comment by a trusted author (a login on the handbook's `Shift record authors:` line, `references/shift-record.md`, "Trusted authors") is an `APPROVE` verdict record for this tuple that `publish-pr` section 3A accepts, checks 2 and 3 (its `Verdict:` and `Tuple:` lines). That record schema is the one of `blind-review` section 5, the same schema the post below uses and `publish-pr` section 3A validates; there is no other field name. A comment from any other login never counts, and neither does a provisional verdict. The APPROVE must also be the newest verdict for the tuple (`publish-pr` section 3A, check 7): a later trusted `BLOCKED` or `REQUEST_CHANGES` on the same tuple means the old APPROVE does not count, so post a fresh one. Otherwise post the verdict verbatim, in the format of `blind-review` section 5, through the host's PR comment capability, with the repository `<owner>/<repo>` and the PR number `<n>` (`README.md`, host mapping, "Post a PR comment"). The coordinator guard allows that capability and refuses the shell `gh pr comment`. Then read the comments again and verify the returned comment by the same trusted-author and exact-line test, and that it is now the newest verdict for the tuple (`publish-pr` section 3A, check 7). Nothing is enqueued until a verified comment exists. A repeat wakeup finds that comment and reuses it, and posts nothing new. A host without that capability gets no comment from the coordinator: it reports the verdict, and the operator posts it. Then **Tier 1 landing defaults to the operator.** Report the PR as ready to land. Hand off to `publish-pr` only when a dedicated exact-head publisher is configured (fire and forget).
4. **Refill slots.** Count running implementers per host from the child listing of step 2, and launch the next ready ticket with `ticket-implement`, following "Launching a child" in section 2. If that listing or the count failed, the slots are unknown: launch nothing in this run.
5. **Sweep.** Settle every child thread whose terminal result you have read (on T3 Code, `t3_thread_organize`). A thread whose result you have not read stays open. Run `safe-cleanup` only for PRs confirmed merged, and route it to a named executor or the operator with host access. A guarded coordinator does not run cleanup.
6. **Stop the turn.** Children and async publish jobs run on their own.

## 4a. Owner Decisions Side Chat

One separate chat per shift holds every owner decision, so this thread stays readable. Read `references/decisions-chat.md` when an owner decision first blocks a slice, and when an answer comes back.
- Create the side chat the first time a decision blocks a slice, and record its thread id in a new shift record (section 1, step 6). Reuse it for the whole shift.
- Each question has an id, `E1`, `E2`, and so on. Send at most three per message.
- The side chat relays the owner's exact words, keyed by E-id, to the active coordinator named in the newest trusted shift record, as a queued message. It keeps each answer unacknowledged until this thread records it. This thread records each decision as a comment on the linked issue.
- An answer binds only its own E-id. Blanket acceptance counts only when the owner says so explicitly.
- When every E-id is closed and the shift ends, settle the side chat.

## 5. Renew This Shift

### Default: Automatic In-Place Renewal
Use this when the host can refresh context in the same thread (a fresh-context send to the thread itself, or a context clear). It runs on its own when a trigger fires, from the heartbeat or the wakeup pass.
1. Record the state in a pending shift record, then send the recovery packet to the same thread with fresh context.
2. The fresh context commits the new generation in the shift record, then runs the section 1 startup.

`references/rotation.md` has the pass, the packet and the commit, and it makes each renewal happen once. The shift record is the only renewal authority, so the protocol never calls `playbook-registry.sh renew`.

The thread ID, guard registration, PR watches, heartbeat, side chat and live child callbacks all carry over. Healthy workers are not drained.

### Shift End: Retire
When the slice is complete, the coordinator retires itself. The owner never unregisters it by hand. Follow `references/rotation.md`, "Slice complete: retire". The final shift record is posted first, while the coordinator is still active, because the guard refuses writes once it is retired. The command is `playbook-registry.sh coordinator retire <thread-id> --confirm-no-children --confirm-no-publishes`. It refuses while any worker or review child is registered, and the two flags say that you checked the host's live-task count and the publish records first. A successful retire is terminal: the pass then runs teardown only.

### Fallback: Fenced New-Thread Rotation
Use this only when the thread identity must change: the host lacks fresh context, the thread is wedged, or the model must switch.

1. **Drain.** If there are zero active children and zero pending publishes, skip the wait. Otherwise schedule a deadline wake if one is needed, then run `playbook-registry.sh drain <handoff-marker>`. This freezes dispatches, sends, schedules and broker enqueues.
2. **Wait, then cancel.** Let children finish for at most 15 minutes. Cancel what is still running with the host's cancel capability (see the host mapping in `README.md`). Record the forced cancellation once per attempt with `--cancelled`. At `cancel_count >= 2`, stop rotating and escalate to the owner with the live child list. Never start a third such rotation.
3. **Launch the successor with the packet.** Launch a new thread whose first message is the Handoff Packet below. It carries the marker and tells the successor to run section 1 first. Use an idempotent `clientRequestId` derived from the marker. The successor's first call is `playbook-registry.sh coordinator add <its-own-thread-id> --marker <handoff-marker>`, which the registry binds to this shift as a dispatch-disabled `candidate`. The marker is the one in the packet; without it the call does not bind the successor. Do not send the packet afterwards. `bind-candidate` remains for a thread that already exists. A successor is not guarded until that call runs, so the packet's first instruction is the enrollment and nothing may come before it. This window is the accepted limit in section 2.
4. **Successor takes over.** The successor runs the section 1 startup, including PR watches, reads, heartbeat, and reconciling the predecessor's child task IDs. It then runs `playbook-registry.sh takeover <predecessor-tid> <handoff-marker>`. This single atomic step promotes the successor to `active` and marks the predecessor `retired`. Never use `coordinator remove` for this. Right after takeover, the successor runs the four checks in `references/shift-record.md` ("Successor checks after takeover"), in order: it posts a new shift record naming itself as the active coordinator, with the side chat id and its renewal fields initialised, reads that record back with the trusted-author lookup, confirms a heartbeat is bound to its own thread id (scheduling one if none is), and queues a message to the side chat: `Relay target is now <successor-thread-id>; resolve it from the newest Shift record.` The side chat takes its relay target from the newest trusted record on every relay. An answer it relayed to the predecessor and that the predecessor never recorded stays unacknowledged, and the side chat re-sends it to the successor on its next run (`references/decisions-chat.md`, Acknowledgement).
5. **Retire.** The retired predecessor unsubscribes its PR watches, deletes its heartbeat, and stops. If anything fails before takeover, the predecessor runs `playbook-registry.sh abort <handoff-marker>`, which retires the bound candidate and resumes the shift.

**Handoff Packet** (12 lines at most):
```
Handoff <handoff-marker> | predecessor <thread-id> | slice <milestone>
First call: playbook-registry.sh coordinator add <its-own-thread-id> --marker <handoff-marker>
Shift record: issue <shift-issue> | side chat <thread-id>, or none | written <ISO 8601 with offset>
Generation G -> G+1 | cancel_count <n>
Open PRs: #<n> base <oid> head <oid> state <state> next <action>
Active children: <task-id> <ticket> <host>, or none
Cancelled children: <task-id> <ticket>, or none
Pending publishes: <PR, tuple, record state>, or none
Blockers: open E-ids and the slice each blocks, or none
Successor to reconcile: child task IDs, PR watches, heartbeat, and the side chat named in the shift record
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
