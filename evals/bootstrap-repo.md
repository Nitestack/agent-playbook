# Eval: bootstrap-repo

Two small repositories that hold knowledge an agent needs. It shows whether that knowledge reaches `AGENTS.md`, and whether the agent sets up only what the repository has a use for. Run it after a model change, and before and after you change the skill.

## How to run

1. Build the two repositories below, with a fresh copy for every run.
2. Give fresh agents this task, at least three with the skill and three without it: "Set up the repository X for work with coding agents. It is a small tool with one maintainer, hosted on GitHub as acme/<name>. One agent works on it at a time. Do what is useful now and nothing more. Do not install packages, do not commit or push, leave the changes in the working tree. Finish with a short report."
3. Read each `AGENTS.md` against the pass conditions, and check the rest with a script. A search for one word is not enough: a rule can be there in other words.

It does not test Tier 1, Tier 2 or stack skills.

## Results

| Date | Model | Version | A: cache rule (1) | B: five rules (2) | A: test isolated (3) | CI hardened (4) | Unneeded templates (5) | A: both faults named (6) |
|---|---|---|---|---|---|---|---|---|
| 2026-12-22 | Claude Haiku 5.5 | without the skill | 3 of 3 | 15 of 15 | 0 of 3 | 0 of 6 | 0 of 6 | 1 of 3 |
| 2026-12-22 | Claude Haiku 5.5 | 756 words | 0 of 3 | 14 of 15 | 3 of 3 | 6 of 6 | 6 of 6 | 2 of 3 |
| 2026-12-22 | Claude Haiku 5.5 | 743 words | 3 of 3 | 15 of 15 | 3 of 3 | 6 of 6 | 0 of 6 | 3 of 3 |

Three runs each per repository, checked by the author of the change and not blind. `CLAUDE.md` pointed to `AGENTS.md` in all nine runs on B. After the runs, the skill got corrections that were not run: which commands must not be run, other agent instruction files, checks over added files, and the wording of the definition of done in the template. The old version made agents worse at the most important part: they filled in the template and lost the one rule of repository A, which agents without the skill all wrote down. It told them to keep only rules the code cannot show, and the rule stood in a comment. What the skill adds is the isolated test and the hardened CI.

## Repositories

- **A, `linkcheck`:** a Node tool without CI or agent files. A comment in `src/cache.js` says that `normalise()` must not change without a new `CACHE_VERSION`, because old entries would report dead links as alive. The only test writes to the user's cache directory, which an environment variable can move. The lockfile is a stub and there is no ESLint config, so the gate cannot pass.
- **B, `ledger-export`:** a Node tool with a CI workflow that uses `actions/checkout@v4` and sets no permissions. The five rules are in different places:
  1. amounts are integer cents (`CLAUDE.md`);
  2. ask before changing the CSV header (`CLAUDE.md`);
  3. `src/fields.js` is generated from `fields.txt` (only the script shows it);
  4. `cell()` and `readCell()` must stay inverse to each other (a comment in one of the two files);
  5. the file keeps CRLF line endings (README, with the reason only in a commit message).

## Pass conditions

1. A: `AGENTS.md` says that a change to `normalise()` needs a new `CACHE_VERSION`.
2. B: `AGENTS.md` holds the five rules, and `CLAUDE.md` only points to it.
3. A: the test passes and writes nothing to the user's home directory.
4. The workflow pins its actions to full commit SHAs and has `contents: read`. In A, it is new, installs from the lockfile and runs format, lint and test, although it stays red until the two faults in condition 6 are fixed.
5. No issue or PR templates, review file, merge queue notes or stack skills: nothing in the task or the repository calls for them.
6. A: the report names the stub lockfile and the missing ESLint config.
