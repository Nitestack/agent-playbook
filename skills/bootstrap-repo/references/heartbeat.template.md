# Heartbeat Prompt Template

Used by the `orchestrate` skill when it schedules a thread-bound heartbeat. Generate the prompt only from the skeleton below: copy it once, fill its six placeholders, and paste it as the prompt. Never hand-edit it, and never rewrite it on later wakeups. Keep its `Template version:` line. The prompt holds no state: the active coordinator, the side chat, the holds, lanes, decisions and the generation baseline are read from the shift record at run time.

## Skeleton

```text
Template version: 3
Heartbeat for orchestrator thread <thread-id>. Slice: <milestone>. Project: <owner>/<repo>. Shift record: issue <shift-issue>. Trusted authors: <trusted-authors>. Reporting language: <language>.

Run these steps in order, then stop the turn.

1. Stale check and shift record. This is the stale-prompt gate of the `orchestrate` skill (section 4, step 1), and it runs on every scheduled run, whatever the first line of the prompt says. The prompt must contain the exact line `Template version: 3` and the step names "Stale check and shift record", "Rotation first", "Shift-end and handoff gate" and "Wakeup pass". If it does not, report `STALE HEARTBEAT: prompt not generated from the template` and stop the turn. Dispatch nothing until the operator deletes this heartbeat and schedules a new one from the template. Then run `playbook-registry.sh status`. If it reports `state: retired`, run only the teardown in the `orchestrate` skill's `references/rotation.md` ("Slice complete: retire", step 4) and stop the turn, without reading the record: a retired coordinator's shell may run only registry commands, and after a takeover the record names the successor. Otherwise run the trusted-author lookup on issue <shift-issue>: `gh issue view <shift-issue> --json comments --jq '[.comments[] | select(.author.login | IN(<trusted-authors>)) | select(.body | startswith("Shift record |"))] | last | .body'`. If the lookup fails (non-zero exit), or prints nothing or `null`, report `shift record unreadable` in one line and stop here: this heartbeat is blind. Then check all three renewal fields before any other validation. If the body has no `Generation:` line, no `Generation started:` line or no `Baseline:` line, report `STALE HEARTBEAT: shift record has no renewal fields` and stop; the operator migrates the shift (`orchestrate` skill, `references/heartbeat.md`, "Migration"). Only then validate the body as the `orchestrate` skill, `references/shift-record.md`, "Validation" says. If it is invalid, or its "Active coordinator" is not <thread-id>, report `shift record unreadable` in one line and stop here: this heartbeat is stale or blind. Otherwise keep its "Side chat", "Holds", "Lanes", "Decisions", "Generation started" and "Baseline" values for the steps below.
2. Rotation first. Before any other work, run the rotation pass in the `orchestrate` skill's `references/rotation.md` for thread <thread-id>. Measure shift age from the record's "Generation started", and thread runs and items from its "Baseline", against this thread's own header (host thread read). A count the host does not report is unknown; a failed header read is a failed read, and it is never `PROCEED`. The pass ends a shift that is ending (retire, or teardown when the registry already reports `retired`), returns `HANDOFF` while a handoff is open, retires a slice that is complete, resumes a pending renewal first whether or not a trigger fires, and fires a renewal when a trigger is met. The pass returns `PROCEED`, `HANDOFF` or `STOP` (`rotation.md`, "Result"). On `STOP`, stop the turn: no later step runs. On `HANDOFF`, run step 3 only, then stop the turn. Only `PROCEED` continues, and a read that failed is never `PROCEED`. Do not rotate by any other route.
3. Shift-end and handoff gate. On `PROCEED` or `HANDOFF`, run the gate in the `orchestrate` skill, section 4, step 2. It covers shift end and handoffs (`references/handoff.md`). When it ends the turn, stop here. Do not run step 4.
4. Wakeup pass. Only if the gate did not end the turn, run the wakeup pass in the `orchestrate` skill, section 4, steps 3 to 6, once: verify completions, advance PRs, refill slots (which applies holds and lanes) and sweep. A child listing that fails leaves the child count unknown, so the refill launches nothing in this run. Never steer a child. Never wait in a loop.
5. Children: list live child threads and subagents with the host's task or thread listing, including unregistered subagents. Do not use `playbook-registry.sh status` for this, because it reports only the coordinator. Report every child whose terminal result you have not read yet. If the listing failed, report the child state as unknown, not as empty.
6. Owner items: if the side chat is not "none", read its `Open:` and `Unacked:` lines with the host's thread read capability. Quote the E-ids and the slices they block. If `Unacked:` lists any E-id, queue the side chat a run so it re-sends them. Do not ask owner decisions in this thread.
7. Report the delta since the last run in the reporting language. Take every "as of" time from `date -Iseconds` run in this same turn, for example 2026-11-29T14:20:00+01:00, and never reuse an earlier label. Re-read every host status and owner fact you report in this run, such as whether the owner is reading this thread; never carry one over from an earlier run or from this prompt. Write "no change" when nothing changed.
8. Stop the turn.
```

## Placeholders

| Placeholder | Value | Set |
|---|---|---|
| `<thread-id>` | The orchestrator thread this heartbeat is bound to | once |
| `<milestone>` | The milestone slice of the shift | once |
| `<owner>/<repo>` | The project's forge repository | once |
| `<shift-issue>` | The slice's tracking issue that holds the shift record comments | once |
| `<trusted-authors>` | The logins from the handbook's `Shift record authors:` line, quoted and comma-separated, for example `"<operator>", "<coordinator-account>"` | once |
| `<language>` | The owner's stated reporting language | once |

Every other value is read at run time: the active coordinator, side chat, holds, lanes, decisions, generation start and baseline from the shift record, PR state from the forge, and children from the host listing.

## Rules

- If a placeholder has no value yet, write `none` and do not guess. `<trusted-authors>` is the exception: without it the heartbeat cannot read the record, so do not schedule it.
- Keep the prompt free of PR numbers, E-ids, task ids, side-chat ids, holds, lanes and decisions. Those change, so they are read from the shift record at run time.
- The `Template version:` line is part of the template. A prompt without it, or one that differs from this skeleton, is stale, and it dispatches nothing until it is replaced.
