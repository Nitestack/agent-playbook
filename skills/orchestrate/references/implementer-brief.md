# Implementer Brief

Read this when you write the brief for an implementation spawn. The class rules (standard or hard, and which implementer each one gets) are in `SKILL.md` under Implementer choice.

## Brief contents

Fill every line. Write each one in plain words.

- Issues: `#<N>` with its title, one line per issue for a bundle.
- Class: `standard` or `hard`.
- Reason: the trigger from the hard list that applies, for example "changes the schema of the orders table". For standard, write "none of the hard triggers apply".
- Role: `implementation`. Model and effort: the default implementer for standard; the stronger implementer the policy approves for hard. A hard spawn is still one implementation seat, so the one-Opus-seat limit still applies.
- Scope: each acceptance criterion and each non-goal, written out in plain words.
- Edge-case checklist: hard tickets only. See below.
- Gate: the repository's full gate, run in the foreground until it exits 0.
- Reporting: the exact head SHA, and the evidence per acceptance criterion and per checklist item, as `ticket-implement` requires.

## Edge-case checklist (hard tickets)

List the failure modes the change must handle and test. Write each one as a single line: the condition, then the expected result. Typical items by trigger:

- **Persistence, schema or migration:** the migration is interrupted part way; the migration runs again on data it already changed; the table is empty; the rollback path restores the old data.
- **Crash, restart, retry or resume:** the process dies between the write and its acknowledgement; the same request arrives twice; work resumes from a partial state.
- **Concurrency:** two writers change the same row; a reader sees a value that another writer has just replaced.
- **Security, auth or secrets:** the credential is missing or expired; a secret would appear in a log line or an error message; a caller without permission makes the request.
- **Install or update:** a fresh install with no previous state; an upgrade from the previous release; an update that fails half way.

`ticket-implement` says how each item is tested or explained.

## Review rounds per class

Keep one row per PR for the whole slice, and report the totals for each class in every status update. Review rounds belong to the PR, so a bundle is one row, counted once, with the bundle's class.

| PR (issues) | Class | Implementer | Review rounds | Verdict |
| --- | --- | --- | --- | --- |
| `#<PR>` (`#<N>`) | standard | default | 1 | APPROVE |
| `#<PR>` (`#<N>`, `#<M>`) | hard | stronger | 3 | REQUEST_CHANGES, open |

The totals show whether the stronger implementer needs fewer rounds than the default. Do not draw a conclusion from fewer than a few tickets per class.
