# Automatic Rotation

Read this when the heartbeat or the wakeup pass checks rotation (`SKILL.md` section 4, step 5), when a trigger fires, or when a slice completes. Every pass works from the shift record and the thread's own header, so renewal needs no registry.

## Triggers

Thresholds count from the current generation: `Generation started` (or the shift id before any renewal) and the `Baseline`, both from the newest trusted record (`shift-record.md`).

| Trigger | Threshold | Fact |
|---|---|---|
| Shift age | `>= 6h` | Now minus `Generation started` |
| Thread runs | `>= 60` since baseline | `runCount` in the thread header, minus baseline runs |
| Thread items | `>= 600` since baseline | `itemCount` in the thread header, minus baseline items |

A fact the host cannot read is `unknown` and fires nothing. Shift age always reads.

## Each pass

1. Read the newest trusted record. If it is unreadable, stop (`shift-record.md`). If it has `Shift ended`, the shift is over: run the teardown in "Slice complete: retire", step 4, and stop.
2. **Resume a pending renewal first, whether or not a trigger fires.** If it has `Rotation pending` for generation `g+1`, measure from its `since` time:
   - pending for 60 minutes or more: report `renewal stuck` and use the fenced rotation (`SKILL.md` section 5). Stop.
   - pending for 20 minutes or more: send the packet again, built from current reads. Do not change `since`.
   - otherwise: stop. The packet is still in flight.
3. Without a pending record, evaluate the triggers. If one fires, post the pending record, then send the packet.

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

On a match, post the commit record: `Shift`, `Active coordinator`, `Side chat` and `Predecessor` unchanged; `Generation: <g+1>`; `Generation started: <ISO 8601 now>`; `Baseline` from the current header counts (an unreadable count keeps its previous value); no `Rotation pending`. Then run the rest of section 1 startup.

A repeated or late packet finds no matching pending record and is ignored. The thread id, guard, PR watches, heartbeat and side chat carry over, and healthy children are not drained.

## Slice complete: retire

A slice is complete when no PR for it is open, no child is live, no publish is open, no E-id is open and the tracking issue has no open item for it. Nothing is deleted until the registry accepts the retire.

1. **No live work.** Confirm there is no live child or delegated task and no open publish. Use the thread header's `pendingBackgroundTasks` when the host reports it, and it must be `0`. Where the header has no `pendingBackgroundTasks`, use the host's task listing instead (`README.md`, host mapping, "Live child tasks"). Either way, a child or task that is live blocks the retire.
2. **Registry state.** Run `playbook-registry.sh status` and read its exit code and stderr:
   - exit 0 and `state: retired`: the retire already happened. Go to step 4.
   - exit 0 with any other state: the thread is registered. Go to step 3. A draining or candidate entry is refused there.
   - exit 1 and `no coordinator registry at <path>`: the registry file is absent, so the thread is confirmed unregistered. Go to step 4.
   - exit 1 and `thread <id> is not registered`: the registry is readable and has no entry, so the thread is confirmed unregistered. Go to step 4.
   - Anything else, including `cannot read or parse the coordinator registry` and a failure to read the thread id: **unknown**. Stop and report `registry unknown` with the stderr line. Keep the heartbeat and PR watches. Never treat unknown as unregistered.
3. **Retire.** Run `playbook-registry.sh coordinator retire <thread-id> --confirm-no-children --confirm-no-publishes`.
   - Refused (a registered worker or review entry, a draining or candidate entry, or an unreadable registry): keep the heartbeat and PR watches, report the reason it printed in the heartbeat report, and do not force it. The next pass retries.
   - Succeeded (it prints `retired: <thread-id>`): the retire is terminal. Go to step 4 and do nothing else in this pass.
4. **Teardown only.** This runs after a successful retire (step 3), on a `retired` state (step 2), on a confirmed unregistered thread (step 2), or on a record with `Shift ended`. It is the whole pass: no side-chat sends, no PR advance, no dispatch, no normal steps. Make no registry call. In this order:
   a. Post the final delta report.
   b. Post the final shift record: copy the four fields and every renewal field unchanged, remove any `Rotation pending` line, and add `Shift ended: <ISO 8601 with offset>`.
   c. Unwatch each PR watch.
   d. Delete the heartbeat, last.
   The heartbeat stays until the last step, so a teardown that was interrupted resumes on the next run. A repeated final record is harmless.

## Renewals and the registry

`playbook-registry.sh renew` is not part of this protocol, and the shift record is the only renewal authority. The registry's `status` still prints `ROTATE_DUE` from its own start time; no pass uses it.
