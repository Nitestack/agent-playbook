---
name: ticket-implement
description: Implement one GitHub issue end to end in an isolated worktree with red-green TDD, foreground gate runs, signed linear commits and an exact-SHA PR. Use when the task is a single issue number to implement, from pre-flight to pull request.
---

# Ticket Implementation Protocol

Use this for one atomic issue (`#N`), from pre-flight to a PR that is ready for review. For a bundle of issues, apply every per-issue step to each issue. Use the `ALREADY_SATISFIED` exit only when every issue in the bundle already holds; otherwise record the evidence for the issues that hold and implement the rest.

## 1. Pre-Flight and Contract Check
0. You were launched with this brief as your first message, in your assigned worktree or on your assigned branch. Write only inside that worktree, and push only your own branch. Never switch or rename your branch.
1. Read `AGENTS.md`, plus any nested `AGENTS.md` for the stacks you touch, and the full issue `#N`: Goal, ACs, Non-Goals, Reuse, Protected Paths, Decisions.
2. Work on a clean branch from the latest `origin/<default>`. Confirm with `git merge-base --is-ancestor origin/<default> HEAD`. Never work on the default branch.
3. Check whether the ACs already hold on the base.
   - **All ACs already hold:** stop with the terminal exit `ALREADY_SATISFIED`. Report it with the base SHA and the exact test output that proves each AC. Open no PR, not even an empty or synthetic one.
   - **Some ACs hold:** make no synthetic diff for them. Pin each with a test, or cite the existing test and its output on the head SHA.
4. If the design depends on an environment assumption, such as a host being reachable or a config file being loaded, check it with a quick probe before you build on it.
5. If an ambiguity affects scope, the data model, credentials or a non-goal, stop and report `BLOCKED: <question and proposal>` to whoever dispatched you. Decide other choices yourself, including which library to use, and list them under PR Assumptions.

## 2. Red-Green TDD and Isolation
1. Implement every AC completely and nothing beyond the ACs; never implement a Non-Goal. Reuse named helpers and standard libraries. Do not hand-write a parser or a similar mechanism where a library does the job.
2. For each behavioral AC, write or find a test that **fails without the change** (red) for the reason the AC names; read the failure message, since a test that fails on a fixture or setup error proves nothing. Then make the smallest clean change that passes it (green).
3. Never delete, skip, mark ignored or weaken an existing test.
4. Keep tests and manual runs in throwaway temp directories and databases, created fresh for each run (for example with `mktemp -d`), never at a fixed shared path, with isolated git config. Never touch user data directories or global config.
5. Never kill, renice or stop a process you did not start, even to free resources on a shared host. On resource pressure, report it and wait or ask.
6. If the brief lists an edge-case checklist, every item gets a test. An item that needs none gets a written reason in the PR body.
7. A refactor that must not change behaviour has no red test; the existing tests must cover it, so add one for the current behaviour first where they do not. For a risky one, such as a port, a migration or a rewritten parser, also run the old and the new version on the same inputs and compare the results. Put the comparison in the PR body, and pin each intended difference with a test.
8. For a flaky test, show both sides: with a fault injected, the test fails on every repeated run; with the fix, it passes on every repeated run under load. A test that measures wall-clock time flakes under load; give the code an injectable clock instead.
9. Take the shape of an external payload or API reply from its documentation or a recorded real sample, sanitized of tokens and personal data, and test against that. If neither exists and you have to guess a field, list it under the PR's Assumptions and make the code fail visibly when the guess is wrong.

## 3. Foreground Verification
1. Run the repository's full gate (format, lint, test, and the frontend checks if they apply) in the foreground until it exits 0. Before you start it, check in the diff against the base that your edits are really there, committed or not, new files included; an edit script can fail without changing anything, and the gate then tests the old code. Read its output: it counts only if the checks visibly ran. An early exit, an empty log or zero tests run where the gate has tests is a failure to investigate, not a pass. Never end your turn while a command you started is still running.
2. If you changed UI, layout or client-side flow, run `browser-verify` against the exact candidate build.
3. Keep history linear, with no merge or fixup commits. Squash a commit that would not build on its own into its neighbour; the gate runs once, on the final head.
4. Check your diff against the `blind-review` blocker rules before you open the PR: every AC you implemented is met and pinned by a test that fails without the change, every AC that already held is pinned by a test or cites the existing test with its output on the head, and nothing causes harm on a realistic path. Fix what you find first, and rerun the gate if that changed anything. Reviews most often catch these, so check them explicitly:
   - each success test has a failing variant: an error reply, an observed value that differs from the requested one, a second version of the input;
   - no secret or key path ends up in error text, logs or stored records, and no other input does unless a criterion requires it; a test puts a marker value in each such input to prove it;
   - the existing tests of every caller whose behaviour the change touches still pass;
   - code that reads stored data handles rows written by earlier versions, including missing and null fields; a negated filter such as `NOT (x IN (...))` silently skips nulls;
   - a changed lockfile or manifest comes with every value derived from it, such as a packaging hash or a vendored checksum, so the release build still works;
   - a changed schema or stored format still works with everything else that opens that data, such as a scheduled backup or a tool pinned to an older version, or the PR body names what has to be updated along with it.

## 4. Commit, Push and Exact-SHA PR Handoff
1. Make a few clean, **signed** Conventional Commits. Never use `--no-verify` or `--no-gpg-sign`, and never switch hooks or signing off through config, such as `core.hooksPath` or `commit.gpgsign=false`. If signing fails, stop and report it; never commit unsigned. If you rebase onto `origin/<default>`, rerun the gate after the final rebase.
2. **Tier 0 and 1:** push the feature branch. **Tier 2:** do not push; workers hold no push credentials. Hand the publisher the branch and the exact head SHA, and it pushes. Once the branch is on the remote, open or update the PR against `<default>` with:
   - `Closes #N`, one line per issue
   - the exact `base_oid` and `head_oid` (40-character SHAs)
   - evidence per AC and per edge-case checklist item: test names and observed behavior, or the reason no test is needed
   - each new dependency with a one-sentence justification, and the Assumptions and Unverified lists.
3. Report only facts verified on the exact pushed head. No self-assessment prose. State plainly what is not done: a criterion only partly met, a check you could not run, a finding you did not fix. Never present a partial fix as complete.
