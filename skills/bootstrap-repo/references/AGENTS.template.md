# AGENTS.md

<!-- Bootstrap note: replace every <placeholder>, then delete the sections that do not apply.
     Leave out what is plain from the code or the README. Keep every invariant and trap,
     even one a code comment already states. -->

## Commands

- Format: `<format command>`
- Lint: `<lint command>`
- Test: `<test command>`
- Full gate (must exit 0; run before every push, unless the orchestrator runs it on the pushed head): `<gate command>`

## Safety and architecture boundaries

- <for example: never write to the user data directory; never edit generated files>
- <for example: the core module performs no I/O; the adapter layer owns it>

## Invariants and traps

- <for example: the two price tables must change together, or invoices and receipts disagree>

## Definition of done

- Every acceptance criterion of the task is met, with a test that fails without the change.
- The full gate exits 0 on the exact head commit before the merge.
- No test was deleted, skipped or weakened.
- New dependencies are justified in one sentence in the PR or commit message.
