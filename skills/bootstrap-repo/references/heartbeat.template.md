# Heartbeat Prompt Template

Used by the `orchestrate` skill when it schedules a thread-bound heartbeat. Copy the skeleton once, fill its six placeholders, and paste it as the prompt. Do not rewrite it on later wakeups. The prompt holds no state: the active coordinator and the side chat are read from the shift record at run time.

## Skeleton

```text
Heartbeat for orchestrator thread <thread-id>. Slice: <milestone>. Project: <owner>/<repo>. Shift record: issue <shift-issue>. Trusted authors: <trusted-authors>. Reporting language: <language>.

Run these steps in order, then stop the turn.

1. Resolve the shift record. Run the trusted-author lookup on issue <shift-issue>: `gh issue view <shift-issue> --json comments --jq '[.comments[] | select(.author.login | IN(<trusted-authors>)) | select(.body | startswith("Shift record |"))] | last | .body'`. Validate the result as the `orchestrate` skill, `references/shift-record.md`, "Validation" says. If it is unreadable or missing, or its "Active coordinator" is not <thread-id>, report `shift record unreadable` in one line and stop here without running the rest: this heartbeat is stale or blind. Otherwise keep its "Side chat" value. If the record has `Shift ended`, or `playbook-registry.sh status` prints `state: retired`, the shift is ending: run only "Slice complete: retire" in the `orchestrate` skill's `references/rotation.md`, which goes straight to teardown when the registry already reports `retired`, and stop the turn. Any other status output does not end the shift.
2. Run the wakeup pass in the `orchestrate` skill, section 4, steps 1 to 4, once: verify completions, advance PRs, refill slots and sweep. Never steer a child. Never wait in a loop.
2a. Rotation: run the pass in the `orchestrate` skill's `references/rotation.md` for thread <thread-id>. It resumes a pending renewal first, whether or not a trigger fires, then evaluates the triggers from this thread's own header (host thread read) and the newest record. A fired trigger runs that file's renewal. A slice that is complete runs its retirement, after the children and publish checks it names. A successful retirement is terminal: its teardown is the whole pass, so skip steps 3 to 6 and stop the turn with no side-chat send. A refused retirement continues at step 3. Do not rotate by any other route.
3. Children: list live child threads and subagents with the host's task or thread listing, including unregistered subagents. Do not use `playbook-registry.sh status` for this, because it reports only the coordinator. Report every child whose terminal result you have not read yet.
4. Owner items: if the side chat is not "none", read its `Open:` and `Unacked:` lines with the host's thread read capability. Quote the E-ids and the slices they block. If `Unacked:` lists any E-id, queue the side chat a run so it re-sends them. Do not ask owner decisions in this thread.
5. Report the delta since the last run in the reporting language. Write every timestamp as ISO 8601 with an explicit offset from `date -Iseconds`, for example 2026-11-29T14:20:00+01:00. Write "no change" when nothing changed.
6. Stop the turn.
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

Every other value is read at run time: the active coordinator and side chat from the shift record, PR state from the forge, and children from the host listing.

## Rules

- If a placeholder has no value yet, write `none` and do not guess. `<trusted-authors>` is the exception: without it the heartbeat cannot read the record, so do not schedule it.
- Keep the prompt free of PR numbers, E-ids, task ids and side-chat ids. Those change, so they are read at run time.
