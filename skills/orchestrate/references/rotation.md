# Automatic Rotation

Read this when the heartbeat or the wakeup pass checks rotation (`SKILL.md` section 4, step 1), when a trigger fires, or when a slice completes. Every pass works from the shift record and the thread's own header, so renewal needs no registry. Rotation runs first on every wakeup, before any other step, and its first read is the registry, so a retired thread reads no record. A legacy scheduled prompt (one without `Template version: 3`) never reaches these passes: the startup deletes it before the record is read (`SKILL.md`, section 1, step 5), and the stale-prompt gate (`SKILL.md`, section 4, step 1) stops it otherwise.

## Triggers

Thresholds count from the current generation: `Generation started` and `Baseline`, both from the newest trusted record (`shift-record.md`, which requires both).

**Shift start is fixed.** The shift id never changes. `Generation started` moves only on a commit record (an in-place renewal) or a takeover record (a fenced renewal). Re-registering the coordinator (`coordinator add` on an enrolled thread is a no-op, and the registry keeps `started_at`), `playbook-registry.sh renew`, a restart, a repair or any read in the same generation keeps it. A renew bumps only the registry's generation count. A start that moves without one of these records is a bug: a reader reports it and does not treat the shift as renewed, so the age trigger keeps counting from the recorded start.

| Trigger | Threshold | Fact |
|---|---|---|
| Shift age | `>= 6h` | Now minus `Generation started` |
| Thread runs | `>= 60` since baseline | `runCount` in the thread header, minus baseline runs |
| Thread items | `>= 600` since baseline | `itemCount` in the thread header, minus baseline items |

A count the host does not report at all is `unknown`: its trigger fires nothing, and shift age still applies. A failed read (a tool error, a timeout or a value that does not parse) is not `unknown`. It is a failed read, and the pass that makes it returns `STOP`. Shift age comes from the record, so it reads whenever the record does.

## Each pass

1. **Registry state, first.** Run `playbook-registry.sh status` and classify it as "Slice complete: retire", step 1, defines. A `retired` state runs the teardown of that procedure (its step 4) and returns `STOP`: a retired coordinator's shell may run only registry commands, so no record is read. An unknown result, including a failed read, returns `STOP` and reports the stderr line. Keep the heartbeat and PR watches. A confirmed unregistered thread continues this pass.
2. **Read the newest trusted record.** Check its three renewal fields (`Generation`, `Generation started` and `Baseline`) before any other validation. If any is missing, report `STALE HEARTBEAT: shift record has no renewal fields` and return `STOP`. Otherwise validate it (`shift-record.md`). If it is unreadable, return `STOP`. A failed lookup, and a successful lookup that finds no record (it prints `null`), are both unreadable here: a pass never takes a missing record as no shift.
3. **Shift end, then an open handoff.** If the record has `Shift ended`, the shift is ending: run "Slice complete: retire" from its step 1, and return `STOP`. That step goes straight to teardown when the registry already reports `retired` (step 1), so an interrupted teardown never reaches normal work. Otherwise, if a handoff is open, return `HANDOFF` now, so no completeness read, retire or renewal runs in this pass. A handoff is open when any of these holds: the newest record has a `Handoff` line; the registry state from step 1 is `draining` or `candidate`; or the takeover is unfinished, as `SKILL.md` section 4, step 2 defines it. For the last one, read this thread's entry in `playbook-registry.sh show coordinator`: it is unfinished when the entry is `active` with a `predecessor` set, and the newest record either does not name this thread as Active coordinator or has no `Takeover complete: <this thread id> <ISO 8601 with offset>` line. An unregistered thread has no entry, so it is not unfinished. A failed `show coordinator` read returns `STOP`. The gate, not this pass, then runs the handoff reconcile (`references/handoff.md`).
4. **A newly complete slice enters retirement.** Completeness is read from the open PRs, the child listing, the open publishes, the E-ids and the tracking issue. A read that fails makes completeness unknown, and the pass returns `STOP`. If the slice is complete (see below), run "Slice complete: retire" from its step 1. A successful retire is terminal: return `STOP` after its teardown. A retire that is deferred (its step 2), or that fails (see that step), returns `STOP`. A confirmed refused retire (its step 3c), or a confirmed incomplete slice, does not end the pass: continue at step 5.
5. **Resume a pending renewal first, whether or not a trigger fires.** Step 3 has already returned for an open handoff, so none is open here. If it has `Rotation pending` for generation `g+1`, measure from its `since` time:
   - pending for 60 minutes or more: report `renewal stuck`, start the fenced handoff (`SKILL.md` section 5, Handoff, step 1, and `references/handoff.md`, "Start": the `open` line, the drain and the successor launch), and return `HANDOFF`. From the next wake on, step 3 returns `HANDOFF`, so the drain finishes the renewal and no second packet is sent. The pending line stays on the drain's records until the takeover record removes it.
   - pending for 20 minutes or more: send the packet again, built from current reads. Do not change `since`. Return `STOP`.
   - otherwise: return `STOP`. The packet is still in flight, and an in-flight renewal under 20 minutes never lets normal work run.
6. Without a pending record, evaluate the triggers. If one fires, post the pending record, then send the packet, and return `STOP`. A failed post stops the pass before the packet is sent. If none fires, return `PROCEED`.

**Result.** Each pass returns exactly one result, and both callers act only on it: the heartbeat (`heartbeat.template.md`, step 2) and the wakeup pass (`SKILL.md` section 4, step 1).
- `PROCEED`: normal work may run in this wake. It is returned only when the registry state, the newest record and the thread header were all read, the completeness reads succeeded, no handoff is open (step 3), no renewal is pending or was sent, and no retire ended or was deferred. A confirmed refused retire does not stop the pass (step 4), so it leads to `PROCEED` unless a later step returns `STOP`.
- `HANDOFF`: the handoff gate runs and nothing else. It is returned by step 3 when a handoff is open, and by step 5 after its fenced handoff has started. The caller runs `SKILL.md` section 4, step 2 only, and stops the turn after it, because every branch of that gate ends the turn. It is never returned with a renewal sent or a retire run in the same pass.
- `STOP`: the turn ends now, with no later step. It is returned for every other outcome: an unreadable record, a missing renewal field, an unknown registry read, a failed header, completeness or `show coordinator` read, a shift end or teardown, a deferred or failed retire, a failed write, and a renewal in flight or sent. A pass that returns no result is `STOP`.

**Pending record.** Copy every renewal field of the newest record unchanged, and add `Rotation pending: generation <g+1> since <ISO 8601 with offset>; triggers <list>; state <one line>`. `since` is the time this pending record is posted. It starts the 20-minute and 60-minute clocks, and every later copy keeps it unchanged, whatever its own `written` time. No pass posts a second pending record for the same generation.

**Packet.** Its message is this, and nothing else:
```
Renewal <shift-id> | slice <milestone> | generation <g> -> <g+1> | thread <thread-id>
Open PRs: #<n> base <oid> head <oid> state <state> next <action>, or none
Active children: <task-id> <ticket> <host>, or none
Open E-ids: <ids and the slices they block>, or none
Side chat: <thread-id>, or none
Run section 1 startup now, starting with the commit below.
```

**Commit, in the fresh context.** Read the newest trusted record. Commit only when all of these match exactly: its `Shift` is the packet's shift id, its `Active coordinator` is this thread, and its `Rotation pending` names generation `g+1`. Otherwise the packet is stale or misdirected: ignore it and stop.

On a match, post the commit record: `Shift`, `Active coordinator`, `Side chat` and `Predecessor` unchanged; `Generation: <g+1>`; `Generation started: <ISO 8601 now>`; `Baseline` from the current header counts (a count the host does not report keeps its previous value; a failed read posts nothing and stops); no `Rotation pending`. If the commit record cannot be posted, stop. Otherwise run the rest of section 1 startup.

A repeated or late packet finds no matching pending record and is ignored. The thread id, guard, PR watches, heartbeat and side chat carry over, and healthy children are not drained.

## Slice complete: retire

A slice is complete when no PR for it is open, no child is live, no publish is open, no E-id is open and the tracking issue has no open item for it. Scheduled tasks bound to this thread other than the heartbeat do not block: step 3a plans them, and step 4c deletes them once the retire is accepted. That is the only eligibility rule. Any read or write that fails in this procedure returns `STOP`, and no later step runs. Only a refusal named in step 3c is a refusal.

1. **Registry state.** Run `playbook-registry.sh status` and read its exit code and stderr. `status` reads the registry once and checks membership and reports from that same copy, so a registry that breaks during the command cannot turn a failed read into `not registered`. Only an explicit missing key is unregistered. This comes first, so a retired shift never depends on a host count:
   - exit 0 and `state: retired`: the retire already happened. Go to step 4, and run no check in step 2.
   - exit 0 with any other state: the thread is registered. Go to step 2. A draining or candidate entry is refused at step 3c.
   - exit 1 and `no coordinator registry at <path>`: the registry file is absent, so the thread is confirmed unregistered. Go to step 2.
   - exit 1 and `thread <id> is not registered`: the registry is readable and has no entry, so the thread is confirmed unregistered. Go to step 2.
   - Anything else, including `cannot read or parse the coordinator registry` and a failure to read the thread id: **unknown**. Return `STOP` and report `registry unknown` with the stderr line. Keep the heartbeat and PR watches. Never treat unknown as unregistered.
2. **Checks, on every attempt.** Confirm there is no live child or delegated task (the thread header's `pendingBackgroundTasks` must be `0`; a host that does not report it fails the check), no open publish, no open PR for the slice, no open E-id and no open tracking item. On failure the retire is deferred. If the newest trusted record has `Shift ended`, first post the correcting record of step 3c's refused branch, so the record no longer says the shift is ending. Keep the heartbeat and PR watches, and return `STOP`. The next wake retries from step 1.
3. **Plan, final record, retire.** All of it runs while the thread is still active, because the guard refuses shell writes once it is retired. Nothing is deleted until the registry accepts the retire.
   a. **Plan, delete nothing.** List each scheduled task bound to this thread, except the heartbeat and any task held at takeover. A held task is excluded by both of its ids, its old id and any new id, while its `held` line is in the newest record: the owner decides it, and it does not block the retire. Those held ids are the `--keep-task` ids of step 3c. Read the host's scheduled-task listing (README host mapping), or the cron entries or timers on a plain CLI. Write one `task | <task-id> | <title> | <bound thread> | planned` line for each remaining task, for the final record in b. A listing that cannot be read defers the retire, as in step 2.
   b. Post the final shift record with `gh issue comment`: copy the four fields and every renewal field unchanged, remove any `Rotation pending` line, add the `planned` task lines from a and `Shift ended: <ISO 8601 with offset>`. A repeated final record is harmless. Readers take this record through step 1 and run step 2 again before they retry, so it ends nothing by itself. If it cannot be posted, return `STOP` before the retire runs.
   c. Run `playbook-registry.sh coordinator retire <thread-id> --keep-task <id> ... --confirm-no-children --confirm-no-publishes`, with one `--keep-task` for each id of each held line, and none when no line is held. The registry stores them as `kept_tasks`, and the teardown never deletes a kept task. Skip it on an unregistered thread.
   - Succeeded (it prints `retired: <thread-id>`): the retire is terminal. Go to step 4, and do nothing else in this pass.
   - Refused, with a message that names one of these confirmed conditions: a registered worker or review entry, or a draining or candidate entry. The shift is not over, so correct the record. Post a new record with the same fields and renewal fields but no `Shift ended` line and no `planned` lines, because the next pass plans again (`shift-record.md`, "Repair"). If that record cannot be posted, return `STOP`. Otherwise keep the heartbeat and PR watches, report the reason it printed, and do not force it. Nothing is deleted until the registry accepts the retire, so the refusal leaves every scheduled task in place, and the refusal names what is still live. When this retire was invoked from the complete-slice branch (step 4), the pass continues at "Each pass", step 5. A retire invoked from step 3 (`Shift ended`) returns `STOP`, as that step says. The next pass retries from step 1 either way.
   - Any other failure, including an unreadable registry, a failure to read the thread id, or output that is neither the success line nor a confirmed refusal: **unknown**. Return `STOP` and report the stderr line. The record keeps its `Shift ended` line, so the next pass runs this procedure again from step 1.
4. **Teardown only.** This runs after a successful retire (step 3c), on a `retired` state (step 1), or on an unregistered thread after its final record (step 3b). It is the whole pass: no side-chat sends, no PR advance, no dispatch, no normal steps, and no record post, because the guard refuses those once the thread is retired. It makes no registry write and reads no shift record. It reads the registry entry and the host's scheduled-task listing, so an interrupted teardown resumes from those two alone. In this order:
   a. Give the final delta report in this turn's reply. A retired shell cannot post it.
   b. Unwatch each PR watch.
   c. Read this thread's entry with `playbook-registry.sh show coordinator`, then the host's scheduled-task listing. The entry's `retired_by` gives the kind of retirement:
      - `takeover` or `abort` is a **takeover retirement**. The successor, or the aborted handoff's candidate, has already moved this thread's tasks (`shift-record.md`, check 2). Delete nothing here. Report each task still bound to this thread as `leftover`, because a held task belongs to its owner.
      - `retire` is a **slice retirement**. Delete each listed task bound to this thread, except the heartbeat and every id in the entry's `kept_tasks`. Those are the ids of the held lines, which step 3c passed to the retire, so a held task is never deleted. A listed task with no readable id or binding is ambiguous: keep it and report it. A task the listing no longer shows counts as deleted, so a rerun after an interrupted delete does not fail on it. A delete that fails stops the teardown and keeps the heartbeat.
      - An unregistered thread is a slice retirement, and its `kept_tasks` are the held ids of its final record in this run's context.
      - An entry with neither `retired_by` nor `successor` was retired before that field existed, so its kind is unknown. Delete nothing, keep the heartbeat, and report `teardown incomplete: retirement kind unknown`.
   d. Delete the heartbeat, last: the listed task bound to this thread whose prompt starts `Heartbeat for orchestrator thread <thread-id>`. A heartbeat that the listing no longer shows counts as deleted. A listing that cannot be read keeps the heartbeat and reports the teardown incomplete.
   The heartbeat stays until the last step, so an interrupted teardown resumes on the next run, and step 1 finds `retired` again. Each run decides from the entry and the listing it reads at that moment, so any run that finishes reaches the same end state.

## Renewals and the registry

`playbook-registry.sh renew` is not part of this protocol, and the shift record is the only renewal authority. `renew` keeps the registry's `started_at`, so `status` keeps reporting `ROTATE_DUE` for an overdue shift after a renew. No pass acts on that line: the triggers above come from the shift record.

A renewal, a takeover or a retire that cannot read the registry is unknown, and the pass that sees it returns `STOP`. No pass treats an unreadable registry as an entry that is missing.
