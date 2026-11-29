# Automatic Rotation

Read this when the heartbeat or the wakeup pass checks rotation (`SKILL.md` section 4, step 5), when a trigger fires, or when a slice completes. Every pass works from the shift record and the thread's own header, so renewal needs no registry.

## Triggers

Thresholds count from the current generation: `Generation started` (or the shift id before any renewal) and the `Baseline`, both from the newest trusted record (`shift-record.md`).

| Trigger | Threshold | Fact |
|---|---|---|
| Shift age | `>= 6h` | Now minus `Generation started` |
| Thread runs | `>= 60` since baseline | `runCount` in the thread header, minus baseline runs |
| Thread items | `>= 600` since baseline | `itemCount` in the thread header, minus baseline items |

Dispatch and compaction counts are used only when the host reports them per generation; otherwise they are not used. A fact the host cannot read is `unknown` and fires nothing. Shift age always reads.

## Each pass

1. Read the newest trusted record. If it is unreadable, stop (`shift-record.md`).
2. **Resume a pending renewal first, whether or not a trigger fires.** If it has `Rotation pending` for generation `g+1`:
   - pending for 60 minutes or more: report `renewal stuck` and use the fenced rotation (`SKILL.md` section 5). Stop.
   - pending for 20 minutes or more: send the packet again, built from current reads.
   - otherwise: stop. The packet is still in flight.
3. Without a pending record, evaluate the triggers. If one fires, post the pending record, then send the packet.

**Pending record.** Copy every renewal field of the newest record unchanged, and add `Rotation pending: generation <g+1>; triggers <list>; state <one line>`. No pass posts a second pending record for the same generation.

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

1. Confirm the host's task listing shows no live child or delegated task and no open publish. The thread header's `pendingBackgroundTasks` (live tasks) must be `0`.
2. Run `playbook-registry.sh status`. If it reports `not registered` (exit 1), skip to step 4.
3. Run `playbook-registry.sh coordinator retire <thread-id> --confirm-no-children --confirm-no-publishes`.
   - Refused (a registered worker or review entry, or a draining or candidate entry): keep the heartbeat and PR watches, report the reason it printed in the heartbeat report, and do not force it. The next pass retries.
   - Succeeded: post the final delta report, unwatch each PR watch, then delete the heartbeat. Teardown still works on a retired thread.
4. Unregistered: make no registry call. Post the final delta report, unwatch each PR watch, delete the heartbeat, and post a final shift record that copies every field unchanged, with no pending line.

## Renewals and the registry

`playbook-registry.sh renew` is not part of this protocol, and the shift record is the only renewal authority. The registry's `status` still prints `ROTATE_DUE` from its own start time; no pass uses it.
