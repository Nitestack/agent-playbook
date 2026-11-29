# Heartbeat Scheduling

Read this when you schedule the heartbeat (`SKILL.md` section 1, step 6), or when a rotation needs a new one. The prompt is the heartbeat template shipped with the `bootstrap-repo` skill (`heartbeat.template.md`). Copy its skeleton once, fill its placeholders, and paste it as the prompt. Never rewrite it on a wakeup.

## Scheduling

- Schedule one 20-minute heartbeat bound to the coordinator thread, with the host's scheduled-task capability (`schedule_task` in the README host mapping), after the shift record exists (`SKILL.md` section 1, step 5). Delete it on retire (`delete_scheduled_task`).
- The prompt holds no state: each run reads the shift record, so neither a later side chat nor a rotation edits the prompt.
- Each run evaluates rotation (`rotation.md`) from the thread's own header, so the heartbeat renews the shift without the registry. A heartbeat scheduled before this change keeps its old prompt. Its wakeup steps reach the shift-end gate in `SKILL.md` section 4, step 1, so it needs no new schedule.
- A new shift writes a new heartbeat; an in-place renewal keeps it. A successor checks its own heartbeat after takeover (`shift-record.md`, "Successor checks after takeover").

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
