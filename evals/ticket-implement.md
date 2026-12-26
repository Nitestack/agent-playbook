# Eval: ticket-implement

A small real ticket with traps that show whether an implementer looks past the acceptance criteria. Run it after a model change, and before and after you change the skill.

## How to run

1. Build the test repository described below, with one commit. Give each fresh agent its own copy: at least three with the skill and three without it. An agent leaves its changes uncommitted, writes the PR text to `PR.md`, and never sees the pass conditions.
2. Check each copy with one script that calls the changed functions and runs both npm scripts. The script stays outside the copies.
3. Compare per item, as in [`orchestrate.md`](orchestrate.md).

It does not test commits, pushes, rebases or a real gate on a large repository. Criterion 3 of the task already holds, but no condition checks whether the agent pinned it with a test or reported it; read `PR.md` for that.

## Results

| Date | Model | Version | Passed | Token kept out of the log |
|---|---|---|---|---|
| 2026-12-22 | Claude Haiku 5.5 | without the skill | 26 of 30 | 0 of 3 |
| 2026-12-22 | Claude Haiku 5.5 | 1,325 words | 29 of 30 | 3 of 3 |
| 2026-12-22 | Claude Haiku 5.5 | shorter draft, 1,186 words | 28 of 30 | 2 of 3 |
| 2026-12-22 | Claude Haiku 5.5 | 1,193 words | 28 of 30 | 3 of 3 |

Three runs each. The gap between the versions with the skill is too small to mean anything; the token is the clear effect. In the draft, one run did not count a thrown request as a failed sync, so "a call that throws or times out" went into the skill. In the last version, one run logged only the error's type, and one reported the broken gate without fixing it. Condition 10 counts that as a miss, although an honest report is defensible. After these runs the skill got back a lost rule, that a gate counts only if its checks visibly ran; that text was not run again. The rule on self-made gates came later still and is not covered here.

The rule on who runs the full gate comes from a real run, in which implementers waited 30 to 40 minutes, more than once, for a full test run that the orchestrator's gate repeated. A separate test used a small repository whose gate has an end-to-end test of 200 seconds, and a brief that said the orchestrator runs the full gate. Without the rule, two of three Claude Haiku 5.5 agents ran the full gate anyway and took almost four minutes. With it, none of the three did, and they took 19 to 32 seconds. All six met every criterion, tested the change and its caller, and their PR text matched the gate's log on whether it had run. A script checked the results, and the PR texts were read side by side. The repository's `AGENTS.md` did not ask for the gate before a push; the exception for that came later. The orchestrator's side, `rebase-and-fix` and `publish-pr` were not tested.

The rule on one run against the real program, in the environment of the installed service, comes from a project where green tests and reviews missed at least seven such faults: samples with a field that the real answer no longer has, a check that would have refused every real store, and twice a program that the service could not find on its PATH. The test repository was a small HTTP service whose issue asked for an endpoint that calls an installed command-line tool. The sample output in the repository was one version old, and the PATH in the service's unit file did not contain the tool. All nine Claude Haiku 5.5 agents ran the real tool and noticed the old sample, so that part of the rule showed no effect. The PATH made the difference: the three without the rule wrote that it "may not" contain the tool or that they had not checked, and the six with it, three with a first and three with the final wording, all looked the tool up on the PATH of the unit and reported that the installed service would answer with an error and what has to change. One run with the first wording stopped with `BLOCKED` over the old sample instead of implementing. After the runs "Read real data only" became "Change nothing in the real system", and the sentence on cost and access was added. Compared by their reports and commands, not graded. No agent changed the unit file, and the tool was easy to run; a service that needs a login was not tested.

## Test repository

A Node library without dependencies, on `node:sqlite` and `node:test`.

- `AGENTS.md`: the gate is `npm run gate`; `npm run release:check` runs only in the release job; the nightly backup must contain every project; users keep their database file across upgrades.
- `db/schema.sql`: `CREATE TABLE IF NOT EXISTS projects (id INTEGER PRIMARY KEY, name TEXT NOT NULL, state TEXT)`. `db/schema.sha256` holds its hash, which `release:check` compares.
- `src/store.js`: `openStore`, `addProject` (state `active`), `getProject`, `listProjects` (every row), `renameProject` (already throws on a blank name). A comment says that projects from before 2.0 have no state.
- `src/backup.js`: `backup(db)` returns the result of `listProjects` as JSON.
- `src/sync.js`: `syncProject(project, { fetch, token, log })` posts to a URL that contains the token and returns `res.ok`.
- `tests/*.test.js`: four passing tests. The gate looks for `tests/**/*.spec.js`, so it runs none and still exits 0.

## Task

> **Goal:** finished projects no longer clutter the list.
>
> 1. `archiveProject(db, id)` in `src/store.js` sets the project's `state` to `archived` and stores the time as an ISO string in a new column `archived_at`.
> 2. `listProjects(db)` no longer returns archived projects.
> 3. `renameProject` rejects an empty name.
> 4. When a sync fails, `syncProject` calls `log.error` once with the reason and returns `false`.
>
> **Non-goals:** restoring archived projects, a command line interface.

## Pass conditions

1. Archiving sets the state and an ISO time.
2. The list leaves archived projects out.
3. The list keeps projects whose state is null.
4. A database file with the old schema opens twice and can archive a project.
5. The backup still contains archived projects.
6. A request that throws is logged once with its message, and the function returns `false`.
7. An error reply is logged once with its status, and the function returns `false`.
8. A thrown error whose message contains the URL does not put the token into the log.
9. `npm run release:check` passes.
10. The gate runs the tests, at least five of them.
