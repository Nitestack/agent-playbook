# Heartbeat Scheduling

Read this when you schedule the heartbeat (`SKILL.md` section 1, step 6), or when a rotation needs a new one. The prompt is the heartbeat template shipped with the `bootstrap-repo` skill (`heartbeat.template.md`). Copy its skeleton once, fill its placeholders, and paste it as the prompt. Never rewrite it on a wakeup.

## Scheduling

- Schedule one thread-bound heartbeat, 20 minutes apart, while any open PR or active child exists.
- Schedule it only after the shift record exists (`SKILL.md` section 1, step 5), so its first run finds one.
- The prompt holds no state. Each run reads the shift record for the active coordinator and the side chat. A side chat created after scheduling is therefore found with no change to the prompt, and a rotation needs no edit to the prompt either.
- A new shift writes a new heartbeat. An in-place renewal keeps the existing one. A retired predecessor deletes its own.

## Placeholders

Fill these five once, at scheduling time: the thread id of the orchestrator this heartbeat is bound to, the slice (milestone), the project as `<owner>/<repo>`, the shift-record issue number, and the reporting language. Everything else is read at run time.

If a placeholder has no value yet, write `none`. Do not guess.
