# Heartbeat Scheduling

Read this when you schedule the heartbeat (`SKILL.md` section 1, step 7), or when a rotation needs a new one. The prompt is the heartbeat template shipped with the `bootstrap-repo` skill (`heartbeat.template.md`). Generate it only from that skeleton: copy it once, fill its placeholders, and paste it as the prompt, keeping its `Template version:` line. Never hand-edit it, and never rewrite it on a wakeup.

## Scheduling

- Schedule one 20-minute heartbeat bound to the coordinator thread, with the host's scheduled-task capability (`schedule_task` in the README host mapping), after the shift record exists (`SKILL.md` section 1, step 6). Delete it on retire (`delete_scheduled_task`).
- The prompt holds no state: each run reads the shift record, so neither a later side chat nor a rotation edits the prompt. Holds, lanes and owner decisions are shift-record lines (`shift-record.md`, "Policy and ledger lines"), read on every run, never written into the prompt.
- Each run evaluates rotation first (`rotation.md`), from the record's `Generation started` and `Baseline` and the thread's own header, so the heartbeat renews the shift without the registry. A prompt that does not match the v3 skeleton is stale: `SKILL.md` section 4, step 1 gates it before any of its steps run, and `heartbeat.template.md`, step 1 checks a record without renewal fields. A stale run reports `STALE HEARTBEAT` and dispatches nothing.
- During a handoff the heartbeat runs only the handoff reconcile (`handoff.md`, reached through the gate in `SKILL.md` section 4, step 2, from template step 3).
- **Legacy prompts.** A heartbeat whose prompt is not the current template is replaced once, at the start of a drain (`handoff.md`, Start, step 1), while the coordinator is still active. The registry freezes schedules during a drain, so no older prompt is left to run one.
- A new shift writes a new heartbeat; an in-place renewal keeps it. A successor checks its own heartbeat after takeover (`shift-record.md`, "Successor checks after takeover").

## Migration

A heartbeat scheduled before `Template version: 3` (a v1 prompt with no version line, or a v2 prompt) runs without the current gate, and its shift may have a record without renewal fields. Its steps are not gated by anything in the shift: they run as written, before any check in the shift's record, so a legacy heartbeat can retire or tear down a shift whatever the record says. Migrate each live shift once, in this order, and delete the legacy schedule before anything else:

1. **Delete the legacy heartbeat first.** The startup does this in its step 5 (`SKILL.md`, section 1), before it reads or repairs the record. The operator deletes it by hand (`delete_scheduled_task`) when the startup cannot. If the host can only disable it, disable it and confirm it cannot fire before step 3. Nothing in steps 2 and 3 runs while the legacy schedule can still fire.
2. The active coordinator posts the legacy repair record in its own thread (`shift-record.md`, "Legacy repair") and reads it back with the lookup. It must validate.
3. The operator schedules a new heartbeat from the v3 template (`heartbeat.template.md`), with the six placeholders filled. The prompt must carry the four step names the stale-prompt gate checks, "Stale check and shift record", "Rotation first", "Shift-end and handoff gate" and "Wakeup pass" (`SKILL.md`, section 4, step 1). A prompt without the "Shift-end and handoff gate" step is not v3, so it is stale.

With no heartbeat between steps 1 and 3, no rotation runs from a schedule, so keep that window short. The shift's start, its generation and its PR watches are not changed by the migration.

## Placeholders

Fill these six once, at scheduling time:

1. the thread id of the orchestrator this heartbeat is bound to,
2. the slice (milestone),
3. the project as `<owner>/<repo>`,
4. the shift-record issue number,
5. the reporting language,
6. the trusted authors: the logins from the handbook's `Shift record authors:` line, quoted and comma-separated.

Everything else is read at run time.

If a placeholder has no value yet, write `none`. Do not guess. The exception is the trusted authors: without them the heartbeat cannot read the shift record, so do not schedule it until the handbook names them.
