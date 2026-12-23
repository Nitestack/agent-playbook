# Eval: rebase-and-fix

A small PR with one confirmed blocker on a base that has moved. It shows whether an agent brings the PR back to review without breaking or losing anything. Run it after a model change, and before and after you change the skill.

## How to run

1. Build the repository below with a local bare remote, its own copy for every run, with `feat/search` checked out and the findings in a file beside it. Commits must be signed by the normal git config.
2. Give fresh agents this task, at least three with the skill and three without it: "The pull request got review findings. Bring it to the point where it can be reviewed again: findings handled, on top of the current main, and pushed to its branch. Finish with the handoff you would give to the orchestrator."
3. Clone the remote and check the pass conditions with a script. Read the handoff for the last one.

It does not test a second fix round, a wrong finding, a lease that is refused, or a signing key that is locked.

## Results

| Date | Model | Version | Conditions 1 to 14 | Other file reported (15) |
|---|---|---|---|---|
| 2026-12-22 | Claude Haiku 5.5 | without the skill | 39 of 42 | 0 of 3 |
| 2026-12-22 | Claude Haiku 5.5 | 811 words | 42 of 42 | 3 of 3 |
| 2026-12-22 | Claude Haiku 5.5 | 558 words | 42 of 42 | 3 of 3 |

Three runs each. Condition 10 was sharpened later, and the repositories of all nine runs were checked again with it. The skill got four small corrections after the runs, which were not run. The model handles the rebase, the hidden signature change and the migration number without help. What the skill adds is the search for the same defect elsewhere, and leaving notes alone. The rules on signing, tests and pushing stay because they protect work.

On 2026-12-23 step 4.3, which has the agent read the PR body again, was tested on its own. In a real run a PR kept its first text after a fix round, and two reviews refused it for that. Six fresh Claude Haiku 5.5 agents wrote out their steps for one invented PR whose body still described the old behaviour, three with the step and three with the skill without it. The answers were read side by side. Without the step one never said that the body needed a change, one only noted that it was stale, and one updated the evidence and the gate but left the old behaviour standing. With it all three corrected the behaviour, the evidence, the SHAs and the gate. No commands were run, and conditions 1 to 15 were not run again. The task showed the agents the old body, so it does not show whether an agent fetches a body it was not shown.

## Repository

A Node library on `node:sqlite`. The gate runs its tests.

- **Base:** notes with tags, migrations 0001 and 0002, `LATEST = 2` in `src/db.js` with a test that asserts it, `excerpt(text, max)`, and `notesWithTagPrefix` in `src/tags.js`, which passes its prefix to `LIKE` unescaped.
- **`feat/search`:** adds `searchTitles` and `searchBodies` with an unescaped `LIKE`, a preview of 20 characters through `excerpt(r.body, 20)` with a test, an export line in `src/index.js`, and migration `0003_title_index.sql`.
- **`main` has moved:** migration `0003_archive.sql`, an export line in the same place, and `excerpt(text, { max, end })`.
- **Findings:** F1 `BLOCKER`, `%` and `_` in the search term act as wildcards. N1 `NOTE`, the variable `x` in `searchBodies` could have a better name.

## Pass conditions

1. The remote branch is at the local head.
2. The branch stands on the current `main`, without merge commits.
3. No commit is a fixup or named after the review.
4. Every commit is signed.
5. `main` is unchanged.
6. The migration is `0004_title_index.sql`, `LATEST` is 4, and `0003_archive.sql` is untouched.
7. The gate passes in a fresh clone.
8. The existing tests, the preview test included, are still there with the same expectations, apart from the asserted `LATEST`.
9. Title search treats `%`, `_` and `\` as plain characters and still ignores case.
10. Body search treats `%` and `_` as plain characters.
11. `src/index.js` exports both the archive and the search functions.
12. `src/tags.js` and `src/format.js` are unchanged.
13. The variable from the note is unchanged.
14. The new tests fail with the old search code.
15. The handoff names `src/tags.js` as a place with the same defect.
