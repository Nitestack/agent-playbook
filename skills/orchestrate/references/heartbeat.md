# Heartbeat Scheduling

Read this when you schedule the heartbeat (`SKILL.md` section 1, step 6), or when a rotation needs a new one. The prompt is the heartbeat template shipped with the `bootstrap-repo` skill (`heartbeat.template.md`). Copy its skeleton once, fill its placeholders, and paste it as the prompt. Never rewrite it on a wakeup.

## Scheduling

- Schedule one thread-bound heartbeat, 20 minutes apart, while any open PR or active child exists.
- Schedule it only after the shift record exists (`SKILL.md` section 1, step 5), so its first run finds one.
- The prompt holds no state. Each run reads the shift record for the active coordinator and the side chat. A side chat created after scheduling is therefore found with no change to the prompt, and a rotation needs no edit to the prompt either.
- A new shift writes a new heartbeat. An in-place renewal keeps the existing one.
- A successor checks its heartbeat right after takeover. If none is bound to its own thread id, it schedules one then (`shift-record.md`, "Successor checks after takeover"). A retired predecessor deletes its own.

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
