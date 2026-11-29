# Automatic Rotation

Read this when the heartbeat or the wakeup pass checks rotation (`SKILL.md` section 4, step 5), when a trigger fires, or when a slice completes. The checks run every pass from host facts. The registry is an extra signal, so a shift rotates even when the coordinator is not registered.

## Triggers

Any one fires a renewal. Thresholds count from the start of the current generation (the `Baseline` in the newest trusted record, `shift-record.md`).

| Trigger | Threshold | Fact, and where it is read |
|---|---|---|
| Shift age | `>= 6h` | Now minus `Generation started` of the newest trusted record, or the shift id on generation 1 |
| Thread runs | `>= 60` since baseline | Own thread header from the host's thread read (`runCount`), minus baseline runs |
| Thread items | `>= 600` since baseline | Own thread header (`itemCount`), minus baseline items. Each dispatch adds several items, so this also stands in for dispatches |
| Dispatches | `>= 40` since baseline | The host's task listing, when it reports a count of started tasks. Otherwise covered by the item trigger |
| Compactions | `>= 2` | A host signal, when the host exposes one. Otherwise it is not observable, and the size triggers cover it |
| Registry | `ROTATE_DUE` | `playbook-registry.sh status`, only when the coordinator is registered. Extra, never required |

A fact the host cannot read is `unknown` and fires nothing. Shift age always reads, since it comes from the record. The header counts include the heartbeat's own runs, so the thresholds are generous on purpose.

## Renewal

Renewal is automatic and runs once per trigger. The shift record makes it idempotent: a generation is committed by one record only.

1. **Record the state.** When the newest trusted record has no `Rotation pending`, post a new record: the four fields unchanged, `Generation: <g>`, the current `Baseline`, and `Rotation pending: generation <g+1>; triggers <list>; state <open PRs with next actions, live children, publishes, open E-ids, side chat>`. Keep the whole line short. A record already pending is not posted again.
2. **Send the renewal.** Use the host's fresh-context send to the coordinator's own thread (`README.md`, host mapping). Its message is the packet below, and nothing else:
   ```
   Renewal <shift-id> | slice <milestone> | generation <g> -> <g+1> | thread <thread-id>
   Shift record: issue <shift-issue> | pending generation <g+1> written <ISO 8601 with offset>
   Open PRs: #<n> base <oid> head <oid> state <state> next <action>, or none
   Active children: <task-id> <ticket> <host>, or none
   Open E-ids: <ids and the slices they block>, or none
   Side chat: <thread-id>, or none
   Run section 1 startup now, starting with the commit below.
   ```
   A pass that finds a pending record resends the packet only when it has been pending for more than 20 minutes, so a slow context is not doubled.
3. **Commit, in the fresh context.** Read the newest trusted record. If it already has `Generation: <g+1>` or higher, this packet is stale: stop. Otherwise, when the registry holds the thread, run `playbook-registry.sh renew` (it is optional; the record is the authority). Then post the commit record: the four fields unchanged, `Generation: <g+1>`, `Generation started: <ISO 8601 now>`, and `Baseline: runs <R>, items <I>` with the current header counts. Then run the rest of the section 1 startup.

The thread id, the guard registration, the PR watches, the heartbeat and the side chat all carry over. Healthy children are not drained. A renewal that is still pending after 60 minutes, or whose send fails twice, stops here: report `renewal stuck` in the heartbeat report and use the fenced rotation in `SKILL.md` section 5. Never start a renewal for a generation that is already committed.

## Slice complete: retire

A slice is complete when no PR for it is open, no child is live, no publish is open, no E-id is open and the tracking issue has no open item for it. Then the coordinator ends its shift:

1. Confirm no live child or delegated task in the host's task listing, and no open publish. These are the two flags below.
2. Post the final delta report.
3. Unwatch each PR watch and delete the heartbeat. Retirement makes the thread inert, and teardown still works after it.
4. Run `playbook-registry.sh coordinator retire <thread-id> --confirm-no-children --confirm-no-publishes`.

The command refuses when a worker or review entry is registered anywhere on the host, and it names the entries. A refusal means the slice is not yet complete. Do not force it. A retired coordinator runs nothing but reads and teardown.

## Renewals and the registry

When the coordinator is registered, the registry's `started_at` and `generation` follow the record through `renew`. When it is not, the record alone is the authority and the renewal still runs. `status` reports `not registered` and exits 1 for an unregistered thread. The heartbeat reads that as "registry: not registered" and carries on.
