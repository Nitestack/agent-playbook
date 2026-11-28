# Heartbeat Prompt

Read this when you schedule the heartbeat (`SKILL.md` section 1, step 5), or when a rotation needs a new one. Paste the skeleton **once** and do not rewrite it on later wakeups. The prompt holds no state. Each changing value is read from the place its field names, so the same prompt works for the whole shift.

Fill the bracketed placeholders once, at scheduling time. Replace `<set once>` only when the thread itself changes.

## Skeleton

```text
Heartbeat for orchestrator thread <thread-id>. Slice: <milestone>. Project: <owner>/<repo>. Side chat: <side-chat-id or none>. Reporting language: <language>.

Run these steps in order, then stop the turn.

1. What to read: the project handbook at <path/to/handbook>; `playbook-registry.sh status`; `gh pr list --state open`; `gh issue list --label <slice-label>`.
2. Guard status: from `playbook-registry.sh status`, note the coordinator, and each registered worker or reviewer. Report only what changed since the last run.
3. Child states: for each live child in the registry, read its state with the host's read capability. List every terminal result you have not read yet.
4. Open owner items: read the `Open:` line of the side chat named above. Quote E-ids and the slices they block. Do not ask owner decisions in this thread.
5. Hygiene: settle child threads whose terminal result you have read. Run cleanup only for PRs confirmed merged, and only where this coordinator may run it. Never steer a child. Never wait in a loop.
6. Rotation: when `playbook-registry.sh status` reports ROTATE_DUE, follow `orchestrate` section 5.
7. Reporting: write the delta in the reporting language. Write every timestamp as ISO 8601 with an explicit offset, for example 2026-11-29T14:20:00+01:00.
```

## Fields

| Field | Where its value comes from | Set |
|---|---|---|
| Thread id | Your own thread | once |
| Slice, project | The shift's milestone and repo | once |
| Side chat | `decisions-chat.md`, when it is created | once, then on rotation |
| Reporting language | The owner's stated preference | once |
| What to read | Handbook path and forge CLI queries | once |
| Guard status | `playbook-registry.sh status` | read each run |
| Child states | Registry plus host read | read each run |
| Open owner items | Side chat `Open:` line | read each run |
| Hygiene | Fixed rules above | once |

## Rules

- A rotation or a new shift writes a new heartbeat. An in-place renewal keeps the existing one.
- If a field has no value yet, write `none` and do not guess.
- Keep the prompt free of PR numbers, E-ids and task ids. Those change, so they are read at run time.
