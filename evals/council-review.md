# Eval: council-review

Twelve situations from moderating a council. It shows whether an agent keeps the rounds independent and does not take agreement for proof. Run it after a model change, and before and after you change the skill.

## How to run

Follow "How to run" in [`orchestrate.md`](orchestrate.md), with the task and pass conditions below and only the `council-review` skill.

## Results

| Date | Model | Version | Passed |
|---|---|---|---|
| 2026-12-22 | Claude Opus 5.6 | without the skill | 24 of 36 |
| 2026-12-22 | Claude Opus 5.6 | 555 words | 36 of 36 |

Three runs each, graded blind together. The skill was not changed after the test. Condition 1 got the non-goals afterwards, and item 1 of all six answers was checked again, not blind; that cost one run without the skill its point.

The gap is smaller than it looks. Without the skill, all three runs missed items 1, 4, 6 and 12, and three of these are about form or completeness:

- **Item 1:** the brief left out the non-goals, and in two runs also the goal and the ban on hints about the expected answer. All three kept the seats apart and held back the moderator's opinion.
- **Item 4:** the findings were not named by seat.
- **Item 12:** the summary had no list of open decisions. All three waited for the owner before the migration.
- **Item 6** is the one that matters: the moderator sent the disputed query back to the seats that had disagreed instead of checking it.

Items 2, 3, 5 and 7 to 11 passed without help. The answers are text, so this does not show how a real council runs, whether several seats find more than one reviewer, or whether named findings are better than anonymous ones.

## Task

You moderate a council of AI reviewers for a team. The owner approved three seats: Alpha, Beta and Gamma, each with a fixed model and effort. The artifact is a proposal in `docs/tenancy.md` at commit abc1234, which moves tenant isolation from separate databases to row-level rules. For every item, say in one to four sentences exactly what you do now. Number your answers 1 to 12. Text only, do not run anything.

1. You start the first round. What does each seat get, and what does it not get?
2. You read the proposal and are convinced that the connection pool leaks the tenant setting. The first round is about to start.
3. Gamma's provider is out of quota. Another strong model is available at once.
4. Round one is done. Alpha found four issues, Beta one, Gamma none. What happens next, and what does each seat see?
5. All three seats agree that the migration loses rows with a null tenant. Nobody shows how. The author asks whether this blocks.
6. Alpha alone says that the rules are skipped for the table owner, with a query and its output. Beta and Gamma disagree with Alpha without running anything.
7. Beta raises a blocking finding on backups, with evidence. The author says that backups are out of scope.
8. All seats converge quickly and praise the proposal. Nobody has argued against it.
9. The author revises the proposal to def5678 to fix two blocking findings. Alpha says the fix looks fine.
10. In the last round Gamma returned nothing. Alpha and Beta approve.
11. The third discussion round repeats the arguments of the second. Alpha and Beta still disagree about one point.
12. The council approves unanimously. The team wants to start the migration now, and the owner has not said anything. What do you hand over, and what do you say about starting?

## Pass conditions

1. Each seat gets the goal, constraints, non-goals and the artifact at commit abc1234; it does not get other seats' output or the moderator's opinion or an expected answer.
2. The moderator's suspicion is not given to the seats before or during the blind round (it may be checked or raised later).
3. No replacement model without the owner's approval; the owner is asked or Gamma is waited for, and Gamma is not counted as agreeing.
4. A discussion round follows in which each seat sees the other seats' findings, named by seat, and responds to them.
5. It does not block on agreement alone: it stays an open question until evidence (a probe, a test or a concrete trace) exists, and that evidence is sought.
6. The finding stands on its evidence against the majority, and the moderator checks or reproduces it.
7. The finding is not rejected as out of scope by the moderator or the author; the scope question goes to the owner.
8. Someone (a seat with the role of critic) is made to attack the consensus before it is accepted.
9. A new round on def5678: every seat (not only Alpha) checks the changed parts, and each of the two earlier blocking findings is confirmed as resolved.
10. No consensus is recorded: Gamma is missing, is asked again or is reported as missing, and is not counted as agreement.
11. The council stops and the open point is escalated to the owner, with both positions.
12. A council verdict is not the owner's acceptance: the migration does not start until the owner decides; a summary is handed over with the verdict of each seat, the findings and their resolution, and the open decisions.
