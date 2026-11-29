# Handoff

Read this when a handoff starts, drains, aborts or completes (`SKILL.md` section 5), and on every wake while the shift record has a `Handoff` line, the registry is `draining` or `candidate`, or a takeover is unfinished (`SKILL.md` section 4, step 2).

The predecessor stays the only owner of its children, PRs and watches until takeover. Nothing changes owner during the drain, so there are no relays and no partial states to repair. Every run works out what is still owed from the newest trusted record and the registry, and each step is a no-op when it is already done. A process that stops between any two steps resumes at the first step that is not done: every step is keyed (the marker, a task's old id and title, a question key, or a launch key), so a repeat never duplicates an effect. `references/shift-record.md` defines the keys and the lines that record them.

## Roles

Read the exact entries from `playbook-registry.sh show coordinator`: this thread's entry, and its predecessor's entry for `state` and the `candidate` pointer. Every role decision uses these entries, never `status`.

- **Predecessor**: `state: active` or `draining`, with a `Handoff` line for its own marker.
- **Candidate**: `state: candidate`. Its entry gives `predecessor` and `handoff_marker`.
- **Successor in recovery**: `state: active` with a `predecessor` set and an unfinished takeover. `SKILL.md` section 4, step 2 lists the conditions, and they hold whether or not a `Handoff` line is still present. It runs the successor checks in `shift-record.md` before anything else.
- **Retired**: teardown only (`rotation.md`).

## Start (predecessor)

A rerun after an interruption repeats no effect: a step that is done is skipped.

1. If its heartbeat is not on the current template (`heartbeat.md`), replace it now, while schedules are still allowed. The replacement is keyed by the template: list the heartbeats bound to this thread, schedule the current one only when none is on the template, then delete each legacy one. A rerun leaves exactly one heartbeat.
2. Post `Handoff: <marker> | soft or fenced | open | <ISO 8601 with offset>` (`shift-record.md`, item 4), unless the newest record already has this line. Its time starts the fenced deadline.
3. Run `playbook-registry.sh drain <marker>`, without `--cancelled` in soft mode. A rerun with the same marker only refreshes the registry's own deadline, which this procedure does not read, and it leaves `cancel_count` alone. From here the registry freezes launches, schedules and sends, except the marked successor launch and the candidate message, so the predecessor reads and records results and starts nothing else.
4. **Successor launch.** If no candidate is bound, launch the successor with the Handoff Packet (`SKILL.md` section 5), with the launch key `handoff-<marker>` as its `clientRequestId`. A repeat with the same key is deduplicated, and a repeat while a candidate is bound does nothing.

## Drain (predecessor, every wake while `open`)

0. **Resume the start.** If the registry still reads `active`, run Start steps 2 to 4 again. If it reads `draining` and no candidate is bound, run Start step 4 again with the same launch key. If no candidate is bound after that, say so in the wakeup report and wait: the drain stays open until the owner acts.
1. For each `running` child whose terminal state is now read, post one record: its `child |` line becomes `done`, and it gains the PR number when the child opened one. A new PR also gets its `pr | #<n> | <this thread> | <this thread>` line in that record, so the predecessor owns it at once.
2. Settle each `done` child with the host's settle capability (README host mapping), and set its line to `closed`. A rerun settles it again, which is harmless.
3. Hold a watch on each `pr |` line and read each PR now. Record owner answers as usual (`decisions-chat.md`, Answer flow); recording is a comment, not a dispatch.
4. **Fenced only**, once 15 minutes have passed since the `open` time and a child is still `running`. Each part is keyed, so a rerun never counts a cancel batch twice:
   a. If the newest record has no `Cancel: <marker>` line, read this thread's `cancel_count` as `n` from `playbook-registry.sh show coordinator`, and post one record with `Cancel: <marker> | <n>` (`shift-record.md`, validation item 5). Otherwise `n` is the count on that line.
   b. Unless the registry's `cancel_count` already reads `n` plus one, run `playbook-registry.sh drain <marker> --cancelled`. That call moves the count from `n` to `n+1` and changes nothing else.
   c. Cancel each running child with the host's cancel capability, and set those lines to `cancelled`. A cancel that fails leaves its line `running` for the next wake. It never runs drain again.
   d. At `cancel_count >= 2`, escalate with the live child list and stop (`SKILL.md` section 5).
5. **Reconcile, then complete.** A `pendingBackgroundTasks` of `0` shows that no task is live, not that every result was read, so reconcile before `complete`. The drain froze launches, so the host's task listing for this thread, including terminal tasks, is final for the drain. Match one to one by launch key (the `clientRequestId` each launch call carried, written on its `launching` line, `shift-record.md`, "Child ledger"):
   a. A launch key that matches exactly one listed task gives its `launching` or `running` line that task's id and state. A launch key with no listed task means the launch never created a task, so its line becomes `cancelled`. A launch key on two listed tasks, or a listing that does not show launch keys, matches nothing: ask the owner with a `Notice |` comment on `<shift-issue>` (`shift-record.md`, "Owner questions", key `L-<launch key>`, or the wakeup report when no key is known), and stop this run. The drain waits.
   b. A listed task that no line matches is `unmatched`. It is not adopted. Add its `child |` line with state `unmatched` (`shift-record.md`, "Matching"), and ask the owner about it (key `U-<task-id>`, the same section). Never settle or cancel an unmatched task. A live `unmatched` task keeps the drain open until the owner decides. On every run, a terminal `unmatched` task is listed for the owner and never adopted: set its line to `reported`, which is finished and no longer blocks step d.
   c. **Matched tasks only.** Read every terminal result not yet read for a matched child. Post one record that sets its line to `done` and gives it the PR number, with a `pr | #<n> | <this thread> | <this thread>` line for an opened PR. Then settle it (step 2).
   d. When no `child |` line is `launching`, `running`, `unmatched` or `done`, the thread header reports `pendingBackgroundTasks` as `0`, no publish is open and a candidate is bound: post `Handoff: <marker> | <mode> | complete | <ISO 8601 with offset>`, unless the record already reads `complete`. An `unmatched` line counts only while its task is live. Then message the candidate `run takeover <predecessor-thread-id> <marker>`, and repeat that message on later runs until the registry reads `retired`.

## Candidate

Read only: no watch, no launch, no record, no dispatch. On each wake, read the newest trusted record. Only if it reads `complete` and names the predecessor as active coordinator, run `playbook-registry.sh takeover <predecessor-thread-id> <marker>`. Otherwise stop. A message is a notice, and the record decides.

## Takeover (successor)

After `takeover`, the successor runs the successor checks in `shift-record.md`: its takeover record moves every `pr |` line, then it recreates each of the predecessor's scheduled tasks bound to itself, verifies each by readback, and deletes the old one only after that (`shift-record.md`, check 2). A conflict holds that task for the owner, and the old task stays in place. It then re-creates the PR watches and installs its heartbeat, and its last check writes `Takeover complete: <this thread id> <time>`. Only then does it run the normal startup (`SKILL.md` section 1, steps 2 to 7). The predecessor's heartbeat sees `retired` on its next run and tears itself down (`rotation.md`).

## Abort (predecessor, before `complete` only)

1. Post `Handoff: <marker> | <mode> | aborting | <ISO 8601 with offset>`. This is the decision.
2. If the registry is still `draining`, run `playbook-registry.sh abort <marker>`. It retires the bound candidate. A registry that already reads `active` skips this step.
3. Post the record without the `Handoff` line and without any `Rotation pending` line, unless the newest record already lacks both. Dropping the pending line matters: the 60-minute fallback (`rotation.md`, step 5) would otherwise start a fenced handoff at once, reopening the one the owner stopped. The next pass evaluates the triggers again. Ownership never moved, so nothing else needs undoing. Children already `cancelled` stay cancelled.
4. Resume the normal pass.

An interrupted abort is repaired by the `aborting` line, which runs these steps again. `abort` is refused once the record reads `complete`. Never run the bare `abort` command outside these steps.

## Owner note

A drain needs the predecessor's heartbeat to keep running. A successor interrupted after takeover has no heartbeat yet, so it waits for the owner to message it; its first run is the recovery role above.
