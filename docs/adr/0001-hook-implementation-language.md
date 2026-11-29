# 0001. Implementation language for the guard hooks

- Status: Proposed
- Date: 2026-11-29

## Context

The guard hooks are bash: `coordinator-guard.sh` (743 lines), `guard-lib.sh` (874), `playbook-registry.sh` (1193), `worker-guard.sh` (623), `reviewer-guard.sh` (105). The suite `hooks/tests/test-hooks.sh` is 2466 lines with 1097 assertions, and it is the behaviour spec.

Most of the review cost is in one place: a hand-written shell tokenizer and screen in `guard-lib.sh` (`parse_command` and `split_cmd`, 196 lines) and `coordinator-guard.sh` (the screens, 183 lines). One PR needed six review rounds (as reported by the maintainer). Each round found another way the shell reads a line differently from the guard: `uniq -`, globs, `$'…'` ANSI-C strings, `$"…"` locale strings, backslash-newline, abbreviated GNU long options, and unquoted expansions. The registry's `status` command needed three failure outcomes, split late. The tokenizer is shared: `coordinator-guard.sh` (10 references), `worker-guard.sh` (3) and `guard-lib.sh` (3) depend on it. `reviewer-guard.sh` does not.

The kit is consumed by other repositories. Hooks are wired into agent hosts such as Claude Code and Codex, so consumer install friction counts as much as code quality. The current rule in `AGENTS.md` is that a guard needs only bash 4 or newer, `jq`, `git` and GNU coreutils.

Question: is bash still the right language for the hooks, and if not, what should replace it and how do we get there without breaking consumers?

## Options

**A. Keep bash and freeze the parser.** No new parser features. A guard fails closed on anything that is not a simple command from a small allowlist: refuse `$'…'`, `$"…"`, line continuations, globs and expansions in any argument, not only in screened tools.
- Correctness: unchanged in kind. Each new edge case is still found by review and fixed by hand, but the freeze removes allowed syntax, so the surface stops growing.
- Maintainability: the tokenizer stays hand-written and only a few people can change it safely.
- Consumers: no change. Nothing to install.
- Latency: about 46 ms per active Bash call (measured below).
- CI: no change. Migration: none.

**B. Hybrid: a small Go core, thin bash entrypoints.** Command analysis uses the `mvdan.cc/sh/v3/syntax` AST, and the registry state machine can move to Go later. The hook files stay as thin `exec` shims, so the paths in consumer settings stay valid. When the binary is missing and a role is active, the shim denies (fail closed) and prints how to install it. Passive sessions still exit 0 before reading input, as now.
- Correctness: the parser is a real shell parser. Quoting, expansions and separators come from the AST, not from hand-written rules. In the prototype (below), every parser probe and in-scope case matched the expected decision, except one backslash-newline case that is discussed under Evidence.
- Maintainability: the policy is typed Go with table tests. Registry work can wait.
- Consumers: needs a release binary per platform, with checksums and provenance. Nix can build it from source.
- Latency: about 3 ms per call, measured.
- CI: adds a Go toolchain job and a release job.

**C. Full rewrite in Go.** One static binary with a subcommand per guard, no bash in the hooks. Same distribution cost as B.
- Correctness and maintainability: as B, plus the registry.
- Migration: the registry (1193 lines of jq, leases and a mkdir lock) is the largest rewrite and the least evidence-backed. Its review churn is smaller than the parser's. Doing it at the same time as the parser port would multiply the parity work.
- Recommendation: do not start here. C is the end state of B if the registry is still painful after B lands.

**D. Another language.** Judged on the same criteria; not prototyped.
- TypeScript or Node: consumers would need Node on every machine. I did not evaluate shell-parser packages or measure startup here. Rejected on install friction alone.
- Python: consumers need an interpreter on every machine, and packaging is less predictable than one binary. Not evaluated further. Rejected on install friction alone.
- Rust: produces a single binary and tree-sitter has a Bash grammar. A tree-sitter tree is a concrete syntax tree, so the quoting and expansion rules would still be hand-written. It is viable but gives less than mvdan for this problem, and it costs more build time and a harder contributor path. Second choice after Go; the decision would be revisited only if Go's binary or toolchain cannot be accepted.

**Host-native enforcement (applies to every option).** Some rules are simpler to enforce in the host than in a shell parser. Moving them first shrinks what the analyzer has to cover, so the port gets smaller.

| Rule today | Host-native candidate | Keeps a hook? |
|---|---|---|
| Coordinator makes no file edits (Edit, Write, apply_patch, NotebookEdit) | Per-thread tool profile without edit tools (to verify in the host) | Yes, as a backstop until verified |
| Forge tools that merge or write code (`*pull_request_merge`, GitHub merge, push, file create) | Tool profile deny list (to verify) | Yes, as a backstop |
| Protected branches for worker pushes | Server-side branch protection on the remote | Yes, for the local refusal message |
| Read-only shell allowlist | None: the host has no read-only runtime mode and approves calls one at a time | Yes |
| Registry state (draining, candidate, retired), worktree paths, publish broker | None: the host does not know the kit's state | Yes |
| Reviewer confined to a snapshot | Read-only snapshot or OS sandbox, if the host offers one (not verified) | Yes, until verified |

## Evidence

**Prototype.** A throwaway Go program in a scratch directory outside the repo (not committed). Go 1.24 ran in Docker; no toolchain was installed on the host. It reads the hook JSON on stdin, parses the command with `mvdan.cc/sh/v3` v3.12.0, and returns allow or deny for the coordinator allowlist. The newest release of that module (v3.14.1) requires Go 1.26, so the prototype pins v3.12.0. Any production build must pin a version its toolchain supports.

**Corpus.** A scratch copy of `test-hooks.sh` recorded every coordinator expectation (name, hook payload, expected outcome, environment) without changing the cases. The copy still ran the real guards and gave `1095 passed, 2 failed`; both failures came from the copy's relative `skills/` path. The original file passes `1097 passed, 0 failed`.

- 404 coordinator records. 244 are in scope: the active fixture coordinator with the fixture registry.
- 160 are out of scope because they depend on state: draining, candidate or retired coordinators, a worktree root, or another registry.
- In scope: **224 pass, 0 fail, 20 skipped.** The skips are 9 registry, broker, worktree or sudo cases that need the state machine, and 11 cases for MCP tool names that the prototype does not model.

**What went wrong first.** The first run had 15 mismatches. All were in the prototype's policy code, not in the parser: `gh api -XPATCH`, `-f`, `-F` and `--input` were allowed; `git branch --merged` and similar listing forms were refused; `2>/dev/null` was refused; `[` was screened for globs (the bash guard exempts the command name); and ANSI-C strings were refused outright. The `tr a b < f` mismatch also came from the policy: the bash guard refuses input redirection. The parser never gave a wrong answer. The policy still has to be written, and that work did not shrink.

**Parser probes.** 20 hand-written probes across the owner's edge-case list: `uniq a b`, `sort --rev`, `sort -o`, unquoted and quoted globs, `$'…'`, `$"…"`, `git -C`, process substitution, `;`, `&&`, `|`, `eval`, background jobs, an unterminated quote, and redirection to a file. All matched the expected decision. One difference: `grep -\<newline>i x f` is allowed. The shell joins the continuation into `-i`, so the argument is literal. The bash guard refuses it. This is a change in direction (old deny, new allow), so the parity rule below applies.

**Latency.** Same machine (x86_64 Linux), 200 calls each, the allow path `git log --oneline -20 | head -5`, one run:

| Measurement | ms per call |
|---|---|
| Bash guard, active coordinator | 45.8 |
| Bash guard, unlisted thread (passthrough) | 16.8 |
| Go prototype (same call) | 3.4 |
| Process start floor (`bash -c 'exit 0'`) | 3.9 |

**Size.** Stripped static `linux/amd64` binary: 2,318,520 bytes (2.3 MB). Not measured: darwin and arm64 builds.

**Code size.** The prototype is 488 lines and covers the parser glue, the coordinator screens, the git and gh read-only lists, ANSI-C decoding and redirect rules. The bash it replaces for the same scope is about 196 lines of tokenizer, 183 lines of screens and about 90 lines of segment policy. The Go program is not much smaller. The difference is that the quoting and expansion rules come from the library, not from hand-written code.

**Repo gates on the current main.** `bash hooks/tests/test-hooks.sh`: 1097 passed, 0 failed. `shellcheck -x -P SCRIPTDIR -S warning hooks/*.sh hooks/tests/*.sh`: clean. `bash hooks/tests/lint-skills.sh`: ok. `actionlint` is not installed on the host and this change does not touch workflows, so it was not run.

## Decision

Adopt **option B**, staged: a Go command analyzer first; the registry stays in bash until a separate decision says otherwise. The hook files remain the public entry points.

Why B over A: A stops the growth of the parser surface but keeps the hand-written tokenizer, which is where the review cost comes from. B removes the tokenizer and gives typed policy code, at the cost of a release artifact. The cost is one-time and visible; the review churn recurs.

Why not C now: the registry is the largest rewrite, and the evidence for it is weaker than for the parser. Porting it with the parser would double the parity work at once. Revisit after B.

Why not D: Node and Python add a runtime to every consumer. Rust is viable, but a tree-sitter tree is not a shell model, so it saves little on the hard part.

Fallback rule: once the Go analyzer is the default, there is no bash analyzer fallback (that would keep two implementations alive). A role that needs the binary, with the binary missing, is denied with an install message. Passive sessions are unaffected.

## Consequences

- Positive: the quoting and expansion rules come from a maintained parser. Policy changes are typed code with table tests. Latency on an active Bash call drops from about 46 ms to about 3 ms.
- Negative: consumers without Nix must install a binary and verify its checksum. Each release needs a build for four targets and provenance. A Go toolchain joins CI. The parser version is a dependency to pin and update.
- Neutral: `hooks/tests/test-hooks.sh` stays the spec. No case may be deleted, skipped or weakened, and every new rule gets a case there.
- Some rules will move to the host (table above). That work is independent and can land before or after the port.

## Migration plan

Each PR keeps `bash hooks/tests/test-hooks.sh` at `0 failed`, `shellcheck`, `lint-skills` and `actionlint` green.

1. **This ADR.** Docs only.
2. **Export the corpus from the suite.** `expect_allow` and `expect_deny` in `test-hooks.sh` write `{name, guard, payload, env, expect}` lines to a file when an environment variable names one. The cases do not change. This replaces the scratch instrumentation used here.
3. **Go analyzer for the coordinator policy, not wired.** A Go module in `guard/` at the repository root, with table tests for every screen and the parser glue. CI runs `go vet`, `gofmt` and `go test`. The corpus runner from step 2 is written in Go, so the Go code has a direct test against the same expectations.
4. **Parity job.** Run the corpus through the bash entrypoint and the Go analyzer; the two must agree on every in-scope case. Out-of-scope state cases stay in bash. Start advisory, then make it required.
5. **Switch the coordinator entrypoint** to call the analyzer when `PLAYBOOK_ANALYZER=go` is set. The default stays bash. CI runs `test-hooks.sh` in both modes.
6. **Release pipeline.** Build `linux` and `darwin` on `amd64` and `arm64` with `CGO_ENABLED=0`; publish `SHA256SUMS` and a build provenance attestation; add an install step that verifies the checksum. Add a Nix package built from the module. Hooks never download anything at run time.
7. **Default to the analyzer.** A missing binary with an active role denies with an install message. Update the README requirements section and the `AGENTS.md` rule (wording below).
8. **Delete the bash analyzer** (`parse_command`, `split_cmd` and the screens) once the parity job has run clean for a release. Keep every test case.
9. **Worker guard** on the same analyzer (three references), then a separate decision on the registry.
10. **Host-native moves**, each as its own PR after the host behaviour is verified. Each one shrinks the analyzer's scope.

**Parity rule.** The new implementation may deny more than the old one without an exception. Any case where it allows what the old one denied needs a named corpus case and a note in this ADR. The backslash-newline case above is the first such exception and is to be decided explicitly: either refuse it, to match bash, or record it here.

**Not yet covered.** A grammar-based differential test (random command lines, old against new) would find cases the corpus misses. Add it at step 4.

## Proposed AGENTS.md wording

This ADR proposes a change to the dependency rule. It is not applied in this PR.

Current:

> Guards need only bash 4 or newer, `jq`, `git` and GNU coreutils. Do not add a dependency for a guard.

Proposed:

> Guards need bash 4 or newer, `jq`, `git` and GNU coreutils. The command analysis for the coordinator and worker guards may run as one Go binary built from the `guard/` module in this repository, released with checksums and provenance. A guard that needs the binary denies when it is missing. Do not add any other runtime or dependency to a guard without a new ADR that amends this rule.

## Risks

1. **Distribution and trust.** Consumers need a verified binary for their platform. Without it, an active role is denied, which is safe but blocks the agent. Mitigations: checksums, provenance, a Nix package, a clear install message, and no run-time downloads.
2. **Parser drift.** A new `mvdan.cc/sh` version can change how a line is parsed, and the Go toolchain moves quickly (the newest parser release already needs Go 1.26). Mitigations: pin the version, keep the corpus in CI, and update the pin in its own PR with the parity job.
3. **Two implementations during migration.** A policy rule can be ported wrongly. The prototype's first run had 15 such mistakes. Mitigation: the parity job must pass on every PR, and the bash analyzer is deleted only after a clean release.
