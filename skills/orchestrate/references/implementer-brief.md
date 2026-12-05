# Implementer Brief

Read this when you write the brief for an implementation spawn. The class rules (standard or hard, and which implementer each one gets) are in `SKILL.md` under Implementer choice.

## Brief contents

Write the brief in plain words. It names every issue it covers (all of them for a bundle) and states the class with its reason: the hard trigger that applies, such as a schema change, or that none applies. It spells out each acceptance criterion and non-goal, and for a hard class it carries the edge-case checklist below. It asks for the repository's full gate in the foreground, and for evidence on the exact head as `ticket-implement` requires. It names the library to use where one fits, instead of a new hand-written mechanism. It asks the implementer to check the change against the `blind-review` blocker rules before opening the PR. The spawn uses role `implementation` with the implementer the class gets; a hard spawn is still one seat, so the one-Opus-seat limit still applies.

## Edge-case checklist (hard tickets)

List the failure modes the change must handle and test. Write each one as a single line: the condition, then the expected result. Typical items by trigger:

- **Persistence, schema or migration:** the migration is interrupted part way; the migration runs again on data it already changed; the table is empty; the rollback path restores the old data.
- **Crash, restart, retry or resume:** the process dies between the write and its acknowledgement; the same request arrives twice; work resumes from a partial state.
- **Concurrency:** two writers change the same row; a reader sees a value that another writer has just replaced.
- **Security, auth or secrets:** the credential is missing or expired; a secret would appear in a log line or an error message; a caller without permission makes the request.
- **Install or update:** a fresh install with no previous state; an upgrade from the previous release; an update that fails half way.

`ticket-implement` says how each item is tested or explained.

## Review rounds per class

Keep one entry per PR for the whole slice: the PR and the issues it closes, its class, the implementer used, its review rounds so far, and its latest verdict. Review rounds belong to the PR, so a bundle is one entry, counted once, with the bundle's class. Report the per-class summary below in every status update.

For each class, report the number of PRs and the average review rounds per PR, not raw totals. A bundle is one observation, however many issues it holds. Do not draw a conclusion from fewer than a few PRs per class.

## Finding log

Keep one line per finding: the PR, the round and head it was raised on, the finding ID, the reviewer seat (model and effort), its severity and its outcome (`fixed`, `refuted` or `deferred`). Update that line when the outcome changes, and add the evidence for a refuted blocker. From this log, report each reviewer model's refuted share of the blockers it raised. Without the refuted outcomes, a reviewer's false-positive rate cannot be measured, so record them every time.
