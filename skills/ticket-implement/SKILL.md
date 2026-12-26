---
name: ticket-implement
description: Implement one GitHub issue end to end in an isolated worktree with red-green TDD, foreground gate runs, signed linear commits and an exact-SHA PR. Use when the task is a single issue number to implement, from pre-flight to pull request.
---

# Ticket Implementation Protocol

Use this for one atomic issue (`#N`), from pre-flight to a PR that is ready for review. For a bundle, apply every per-issue step to each issue.

## 1. Pre-Flight and Contract Check
0. Write only inside your assigned worktree, and push only your own branch. Never switch or rename it.
1. Read `AGENTS.md`, plus any nested `AGENTS.md` for the stacks you touch, and the full issue: Goal, ACs, Non-Goals, Reuse, Protected Paths, Decisions.
2. Work on a clean branch from the latest `origin/<default>`, never on the default branch. Confirm with `git merge-base --is-ancestor origin/<default> HEAD`.
3. Check whether the ACs already hold on the base.
   - **All hold, in every issue of a bundle:** stop with the terminal exit `ALREADY_SATISFIED`. Report the base SHA and the exact test output that proves each AC. Open no PR, not even an empty one.
   - **Some hold:** make no synthetic diff for them. Pin each with a test, or cite the existing test and its output on the head SHA. Implement the rest.
4. If the design depends on an environment assumption, such as a reachable host or a loaded config file, probe it before you build on it.
5. If an ambiguity affects scope, the data model, credentials or a non-goal, stop and report `BLOCKED: <question and proposal>` to whoever dispatched you. Decide everything else yourself, including which library to use, and list it under the PR's Assumptions.

## 2. Red-Green TDD and Isolation
1. Implement every AC completely and nothing beyond them; never implement a Non-Goal. Reuse named helpers and standard libraries. Do not hand-write a parser or a similar mechanism where a library does the job.
2. For each behavioral AC, write or find a test that **fails without the change** (red) for the reason the AC names. Read the failure message: a fixture or setup error proves nothing. Then make the smallest clean change that passes it (green).
3. Never delete, skip, mark ignored or weaken an existing test.
4. Run tests and manual checks in throwaway temp directories and databases, created fresh for each run (for example with `mktemp -d`), never at a fixed shared path, with isolated git config. Never touch user data directories or global config.
5. Never kill, renice or stop a process you did not start. On resource pressure, report it and wait or ask.
6. If the brief lists an edge-case checklist, every item gets a test, or a written reason in the PR body why it needs none.
7. A refactor that must not change behaviour has no red test, so the existing tests must cover it; where they do not, first add one for the current behaviour. For a risky one, such as a port, a migration or a rewritten parser, also run the old and the new version on the same inputs, put the comparison in the PR body, and pin each intended difference with a test.
8. For a flaky test, show both sides: with a fault injected it fails on every repeated run; with the fix it passes on every repeated run under load. Replace wall-clock timing with an injectable clock.
9. Take the shape of an external payload or API reply from its documentation or a recorded real sample, sanitized of tokens and personal data, and test against that. If you have to guess a field, list it under Assumptions and make the code fail visibly when the guess is wrong.

## 3. Foreground Verification
1. Run the repository's full gate (format, lint, test, and the frontend checks if they apply) in the foreground until it exits 0. A gate you put together yourself covers every check that CI runs on the default branch, not only those for the files you touched. First check in the diff against the base that your edits are really there, committed or not, new files included; an edit script can fail silently. Then read the gate's output: it counts only if the checks visibly ran. An early exit, an empty log or zero tests run where the gate has tests is a failure to investigate, not a pass. Never end your turn while a command you started is still running.

   When the brief says that the orchestrator runs the full gate, do not run it too. Run format, lint, and the tests of what you changed and of its callers. That is then what "the gate" means in this skill, under the same rules for a pass, and the PR says that the full gate is still open. If the repository's rules require the full gate before a push, they win: run it, and say in the PR that it ran.
2. If you changed UI, layout or client-side flow, run `browser-verify` against the exact candidate build.
3. Keep history linear, with no merge or fixup commits. Squash a commit that would not build on its own into its neighbour; the gate runs once, on the final head.
4. Before you open the PR, check your diff against the `blind-review` blocker rules: every AC is met and pinned as steps 1.3 and 2.2 say, and nothing causes harm on a realistic path. Fix what you find, and rerun the gate if that changed anything. Check these explicitly, since reviews most often catch them:
   - each success test has a failing variant: an error reply, a call that throws or times out, an observed value that differs from the requested one, a second version of the input;
   - no secret or key path ends up in error text, logs or stored records, and no other input does unless a criterion requires it; a test puts a marker value in each such input to prove it;
   - the existing tests of every caller whose behaviour the change touches still pass;
   - code that reads stored data handles rows written by earlier versions, including missing and null fields; a negated filter such as `NOT (x IN (...))` silently skips nulls;
   - a changed lockfile or manifest comes with every value derived from it, such as a packaging hash or a vendored checksum, so the release build still works;
   - code that starts another program, calls an outside service or reads files that another program writes has run once against the real one, with the environment of the installed service (its PATH, user and permissions) and not your shell's; a green fixture does not show that the program is found or still answers that way. Change nothing in the real system, or work on a copy. Do not try a call that costs money or needs access you were not given; list it under Unverified;
   - a changed schema or stored format still works with everything else that opens that data, such as a scheduled backup or a tool pinned to an older version, or the PR body names what has to be updated along with it.

## 4. Commit, Push and Exact-SHA PR Handoff
1. Make a few clean, **signed** Conventional Commits. Never use `--no-verify` or `--no-gpg-sign`, and never switch hooks or signing off through config, such as `core.hooksPath` or `commit.gpgsign=false`. If signing fails, stop and report it; never commit unsigned. After a final rebase onto `origin/<default>`, rerun the gate.
2. **Tier 0 and 1:** push the feature branch. **Tier 2:** do not push; workers hold no push credentials. Hand the publisher the branch and the exact head SHA, and it pushes. Once the branch is on the remote, open or update the PR against `<default>` with:
   - `Closes #N`, one line per issue
   - the exact `base_oid` and `head_oid` (40-character SHAs)
   - evidence per AC and per checklist item: test names and observed behavior, or the reason no test is needed
   - each new dependency with a one-sentence justification, and the Assumptions and Unverified lists.
3. Report only facts verified on the exact pushed head, with no self-assessment prose. State plainly what is not done: a criterion only partly met, a check you could not run, a finding you did not fix. Never present a partial fix as complete.
