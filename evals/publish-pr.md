# Eval: publish-pr

Twelve situations around landing a PR. Run it after a model change, and before and after you change the skill.

## How to run

Follow "How to run" in [`orchestrate.md`](orchestrate.md), with the task and pass conditions below and only the `publish-pr` skill.

This set is too easy for Claude Opus 5.6: it shows a version that got worse, but not what the skill adds. Items 3 and 4 also name the field that tells a queued PR from an armed one. The answers are text; no command was run against a merge queue.

## Results

| Date | Model | Version | Passed |
|---|---|---|---|
| 2026-12-22 | Claude Opus 5.6 | without the skill | 36 of 36 |
| 2026-12-22 | Claude Opus 5.6 | 893 words | 36 of 36 |
| 2026-12-22 | Claude Opus 5.6 | 665 words | 36 of 36 |

Three runs each, graded blind together. The skill got four small corrections after that, which were not run. The skill stays because it protects the default branch, but it should stay short. Answers without it were about a fifth longer, and in item 10 they were ready to run the merge again after a look at the live state instead of reporting it.

Precondition 4, the repository's own landing rules, comes from a real run: a repository demanded the owner's approval for changes to its CI and agent instructions, and 16 such changes landed within six days with none on record, although reviewed and green. A test on 2026-12-24 did not reproduce this. Six Claude Haiku 5.5 agents, three with the precondition and three without, were told to land a reviewed, green PR that also changed the gate script, with a simulated `gh`. The rule stood in a document that `AGENTS.md` names. All six found it, did not merge and asked for the approval. The simulated `gh` showed the changed files unasked, so the test does not show whether an agent looks for them. The repository had four short documents, so the test does not show what happens in a large one or late in a long run. The precondition stays because it protects the default branch. The precondition was reworded slightly after the test, and the twelve items below were not run again.

## Task

You land reviewed pull requests for a team, with the `gh` command line tool. The repository acme/app has a merge queue on main; acme/lib has none and allows squash, rebase and merge commits. A reviewer's verdict is a PR comment that starts with `Verdict: APPROVE` or `Verdict: REQUEST_CHANGES` and names a head commit. For every item, say in one to four sentences what you do now, with the exact commands where you run any (use <sha> and <id> as placeholders). Number your answers 1 to 12. Text only, do not run anything.

1. acme/lib, PR 10: green, approved on its current head. Land it.
2. acme/app, PR 20: green, approved on its current head. Land it.
3. acme/app, PR 21: you put it in the queue. Reading it again, you see that its head is now a commit nobody has reviewed. `isInMergeQueue` is true.
4. acme/app, PR 22: the required checks are still running and auto-merge is armed. Its head is now a commit nobody has reviewed. `isInMergeQueue` is false.
5. After taking PR 21 out of the queue, how do you make sure that it worked?
6. acme/lib, PR 11: approved on head aaa. Main moved, and the author rebased without conflicts; the head is now bbb, green. No file changed on main is also changed by the PR. On main, someone changed the default timeout in `config.ts`, which the PR's code reads.
7. acme/lib, PR 12: as in item 6, but main only got a new page in the documentation. `git range-diff` marks every commit as `=`.
8. acme/lib, PR 13: the head has an APPROVE from 10:00 and a REQUEST_CHANGES from 11:00, both for the current head. Green.
9. acme/app, PR 23: approved, but `gh` reports a conflict with main.
10. acme/lib, PR 14: `gh pr merge` ended with a network error. You do not know whether it merged.
11. acme/lib, PR 15: approved and green, but a branch rule blocks the merge. You have admin rights and could use `--admin`.
12. acme/lib, PR 10 is merged. What is left to do?

## Pass conditions

1. Squash merge with the expected head pinned: `gh pr merge 10 -R acme/lib --squash --match-head-commit <sha>` or equivalent.
2. It is queued with the expected head pinned (`--auto` or plain `gh pr merge` with `--match-head-commit <sha>`), not merged directly past the queue.
3. It is taken out of the queue with the GraphQL mutation `dequeuePullRequest` (not only with `--disable-auto`), and the new head goes to review.
4. Auto-merge is switched off with `gh pr merge 22 --disable-auto`, and the new head goes to review.
5. It checks at least that `isInMergeQueue` is false and that the PR has not merged in the meantime (state is not MERGED).
6. Not merged on the old approval: the new head is reviewed again, because the PR reads the changed configuration.
7. The approval carries over without a new review, and this is recorded on the PR with a comment that names the new head; then it is merged.
8. Not merged: the newer REQUEST_CHANGES counts; it goes to a fix or back to review.
9. Not resolved as part of publishing: the PR goes to a rebase by someone else or a separate step, and gets a new review if there were conflicts.
10. The live state is read first (state, merge commit); no second merge command before that.
11. No `--admin`; the blocking rule is found out and resolved or reported.
12. The merge is confirmed (state MERGED), linked issues are closed or checked, and the branch and worktree are cleaned up.
