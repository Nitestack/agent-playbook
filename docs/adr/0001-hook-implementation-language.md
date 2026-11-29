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
- Consumers: nothing to install, but the accepted syntax tightens. Some commands that work today would be denied. That is a consumer-visible behaviour change and needs a release note.
- Latency: about 46 ms per active Bash call, as a reported prototype observation (see Evidence).
- CI: no change. Migration: none.

**B. Hybrid: a small Go core, thin bash entrypoints.** Command analysis uses the `mvdan.cc/sh/v3/syntax` AST, and the registry state machine can move to Go later. The hook files stay as thin `exec` shims, so the paths in consumer settings stay valid. When the binary is missing and a role is active, the shim denies (fail closed) and prints how to install it. Passive sessions still exit 0 before reading input, as now. The install and verification path is specified under Migration plan, step 6.
- Correctness: the parser is a real shell parser. Quoting, expansions and separators come from the AST, not from hand-written rules. In the reported prototype run (below), the parser probes and the in-scope corpus matched the expected decisions, except one backslash-newline case that is discussed under Evidence.
- Maintainability: the policy is typed Go with table tests. Registry work can wait.
- Consumers: needs a verified release binary per platform (checksums and build provenance). Nix can build it from source. Consumers without Go or Nix use the installer in step 6.
- Latency: reported prototype observation of 3.4 ms per call against 45.8 ms for the bash guard. Not a production measurement.
- CI: adds a Go toolchain job and a release job. Recurring cost: each release needs four builds, checksums, provenance, install and upgrade tests on each target, and an updated Nix package.

**C. Full rewrite in Go.** One static binary with a subcommand per guard, no bash in the hooks. Same distribution cost as B.
- Correctness and maintainability: as B, plus the registry.
- Migration: the registry (1193 lines of jq, leases and a mkdir lock) is the largest rewrite and the least evidence-backed. Its review churn is smaller than the parser's. Doing it at the same time as the parser port would multiply the parity work.
- Recommendation: do not start here. C is the end state of B if the registry is still painful after B lands.

**D. Another language.** Judged on the same criteria; not prototyped. The comparisons below are screening judgments from reading the options, not measurements.
- TypeScript or Node: consumers would need Node on every machine. I did not evaluate shell-parser packages or measure startup here. Rejected on install friction alone.
- Python: consumers need an interpreter on every machine, and packaging is less predictable than one binary. Not evaluated further. Rejected on install friction alone.
- Rust: produces a single binary and tree-sitter has a Bash grammar. A tree-sitter tree is a concrete syntax tree, so the quoting and expansion rules would still be hand-written. It is viable but gives less than mvdan for this problem, and it costs more build time and a harder contributor path. Second choice after Go; the decision would be revisited only if Go's binary or toolchain cannot be accepted.

**Host-native enforcement (applies to every option).** Some rules are simpler to enforce in the host than in a shell parser. Moving them first shrinks what the analyzer has to cover, so the port gets smaller. Host-native controls are complementary to the hooks, not replacements for them: each one stays a backstop until it is verified on each host we support.

| Rule today | Host-native candidate | Keeps a hook? |
|---|---|---|
| Coordinator makes no file edits (Edit, Write, apply_patch, NotebookEdit) | Per-thread tool profile without edit tools (to verify in the host) | Yes, as a backstop until verified |
| Forge tools that merge or write code (`*pull_request_merge`, GitHub merge, push, file create) | Tool profile deny list (to verify) | Yes, as a backstop |
| Protected branches for worker pushes | Server-side branch protection on the remote | Yes, for the local refusal message |
| Read-only shell allowlist | None: the host has no read-only runtime mode and approves calls one at a time | Yes |
| Registry state (draining, candidate, retired), worktree paths, publish broker | None: the host does not know the kit's state | Yes |
| Reviewer confined to a snapshot | Read-only snapshot or OS sandbox, if the host offers one (not verified) | Yes, until verified |

## Evidence

**Status of the numbers.** Everything in this section is a reported prototype observation from a single run by the author. The prototype is not committed to this repo, and it does not implement the full hook path: it covers the coordinator allowlist only, not the registry, broker or worktree checks. The numbers therefore cannot be reproduced from this repository, and this ADR does not claim they can. They support the direction of the decision. They are not a production result, and the production speedup is unmeasured.

**Prototype.** A throwaway Go program in a scratch directory outside the repo (not committed). Go 1.24 ran in Docker; no toolchain was installed on the host. It reads the hook JSON on stdin, parses the command with `mvdan.cc/sh/v3` v3.12.0, and returns allow or deny for the coordinator allowlist. The newest release of that module (v3.14.1) requires Go 1.26, so the prototype pins v3.12.0. Any production build must pin a version its toolchain supports.

**Corpus.** A scratch copy of `test-hooks.sh` recorded every coordinator expectation (name, hook payload, expected outcome, environment) without changing the cases. The copy still ran the real guards and gave `1095 passed, 2 failed`; both failures came from the copy's relative `skills/` path. The original file passes `1097 passed, 0 failed`.

- 404 coordinator records. 244 are in scope: the active fixture coordinator with the fixture registry.
- 160 are out of scope because they depend on state: draining, candidate or retired coordinators, a worktree root, or another registry.
- In scope, as reported: **224 pass, 0 fail, 20 skipped.** The skips are 9 registry, broker, worktree or sudo cases that need the state machine, and 11 cases for MCP tool names that the prototype does not model. A skipped case is not verified; it is not a pass.

**What went wrong first.** The first run had 15 mismatches. All were in the prototype's policy code, not in the parser: `gh api -XPATCH`, `-f`, `-F` and `--input` were allowed; `git branch --merged` and similar listing forms were refused; `2>/dev/null` was refused; `[` was screened for globs (the bash guard exempts the command name); and ANSI-C strings were refused outright. The `tr a b < f` mismatch also came from the policy: the bash guard refuses input redirection. The parser never gave a wrong answer. The policy still has to be written, and that work did not shrink.

**Parser probes.** 20 hand-written probes across the owner's edge-case list: `uniq a b`, `sort --rev`, `sort -o`, unquoted and quoted globs, `$'…'`, `$"…"`, `git -C`, process substitution, `;`, `&&`, `|`, `eval`, background jobs, an unterminated quote, and redirection to a file. As reported, all matched the expected decision. One difference: `grep -\<newline>i x f` is allowed. The shell joins the continuation into `-i`, so the argument is literal. The bash guard refuses it. This is a change in direction (old deny, new allow), so the parity rule below applies.

**Latency.** Reported, not reproduced. Same machine (x86_64 Linux), 200 calls each, the allow path `git log --oneline -20 | head -5`, one run:

| Measurement (reported) | ms per call |
|---|---|
| Bash guard, active coordinator | 45.8 |
| Bash guard, unlisted thread (passthrough) | 16.8 |
| Go prototype, scratch analyzer (same call) | 3.4 |
| Process start floor (`bash -c 'exit 0'`) | 3.9 |

The rows are not like-for-like. The bash rows time the whole hook; the Go row times a scratch analyzer that does none of the surrounding work (shim, registry, process start from bash). The Go figure is also below the bash process-start floor, which shows the measurement is noisy at this scale. The gap between 45.8 and 3.4 ms is therefore not an estimate of the production speedup.

**Size.** Reported: stripped static `linux/amd64` binary of 2,318,520 bytes (2.3 MB). Not measured: darwin and arm64 builds.

**Code size.** The prototype is 488 lines and covers the parser glue, the coordinator screens, the git and gh read-only lists, ANSI-C decoding and redirect rules. The bash it replaces for the same scope is about 196 lines of tokenizer, 183 lines of screens and about 90 lines of segment policy. The Go program is not much smaller. The difference is that the quoting and expansion rules come from the library, not from hand-written code.

**Repo gates on the current main.** `bash hooks/tests/test-hooks.sh`: 1097 passed, 0 failed. `shellcheck -x -P SCRIPTDIR -S warning hooks/*.sh hooks/tests/*.sh`: clean. `bash hooks/tests/lint-skills.sh`: ok. `actionlint` is not installed on the host and this change does not touch workflows, so it was not run.

**Evidence gates for cutover.** Step 7 (the default switch) requires both of these:
1. The committed parity job (step 4) and the release gate (parity rule) pass in both modes, with no skipped case.
2. A like-for-like end-to-end benchmark, committed with the repo: same machine, same recorded hook payloads, timing the real hook entrypoint in each mode (bash entrypoint with bash analyzer, Go entrypoint with Go analyzer), including process start, the shim and the version check. Its script and raw output are committed in the PR that switches the default. Any speedup claim is made from that output only.

If the benchmark does not show a gain, the case for B rests on parser correctness and maintainability alone, and this ADR is amended before step 7.

## Decision

Adopt **option B**, staged: a Go command analyzer first; the registry stays in bash. The hook files remain the public entry points.

The registry stays in bash because it is a separate parity problem (state, leases, a mkdir lock and jq), and porting it with the parser would mix two parity problems in one review.

Why B over A: A stops the growth of the parser surface but keeps the hand-written tokenizer, which is where the review cost comes from. B removes the tokenizer and gives typed policy code, at the cost of a release artifact. The cost is one-time and visible; the review churn recurs. A also changes what consumers can run, so it is not free either.

Why not C now: the registry is the largest rewrite, and the evidence for it is weaker than for the parser. Porting it with the parser would double the parity work at once. Revisit after B.

Why not D: Node and Python add a runtime to every consumer. Rust is viable, but a tree-sitter tree is not a shell model, so it saves little on the hard part.

Analyzer selection: explicit, never silent. `PLAYBOOK_ANALYZER` chooses `bash` or `go`. If the selected analyzer is missing, fails verification or is the wrong version, and a role is active, the call denies. There is no fallback from one analyzer to the other at run time, because a fallback would hide a broken install and keep two implementations in use at once. The bash analyzer is removed only at step 8 (below).

## Consequences

- Positive: the quoting and expansion rules come from a maintained parser. Policy changes are typed code with table tests. The reported prototype latency for an active Bash call was 45.8 ms against 3.4 ms. The production speedup is unmeasured and will be reported only from the benchmark gate in Evidence.
- Negative: consumers without Go or Nix must install a verified binary (step 6). Each release needs builds for four targets, checksums, provenance, install and upgrade tests, and the Nix package. A Go toolchain joins CI. The parser version is a dependency to pin and update. Each active call also runs a version check and a SHA-256 of the binary; that cost is part of the benchmark gate.
- Neutral: `hooks/tests/test-hooks.sh` stays the spec. No case may be deleted, skipped or weakened, and every new rule gets a case there.
- Some rules will move to the host (table above). That work is independent and can land before or after the port.

## Migration plan

Each PR keeps `bash hooks/tests/test-hooks.sh` at `0 failed`, `shellcheck`, `lint-skills` and `actionlint` green. The full hook suite stays green at every step, not only at the end.

1. **This ADR.** Docs only.
2. **Export the corpus from the suite.** `expect_allow` and `expect_deny` in `test-hooks.sh` write `{name, guard, payload, env, expect}` lines to a file when an environment variable names one. The cases do not change. This replaces the scratch instrumentation used here.
3. **Go analyzer for the coordinator policy, not wired.** A Go module in `guard/` at the repository root, with table tests for every screen and the parser glue. CI runs `go vet`, `gofmt` and `go test`. The corpus runner from step 2 is written in Go, so the Go code has a direct test against the same expectations.
4. **Parity job.** Run the corpus through the bash entrypoint and the Go analyzer; the two must agree on every in-scope case. Out-of-scope state cases stay in bash. Start advisory, then make it required. This is a subset check; the release gate below is the full check.
5. **Switch the coordinator entrypoint** to call the analyzer when `PLAYBOOK_ANALYZER=go` is set. The default stays `bash`. CI runs the full `test-hooks.sh` in both modes (release gate below).
6. **Release pipeline and install path.**
   - Build `linux` and `darwin` on `amd64` and `arm64` with `CGO_ENABLED=0`. These four are the supported targets. Anything else is unsupported (see step 7).
   - Each tagged release publishes the binaries, `SHA256SUMS`, and a build-provenance attestation for the release workflow of `<owner>/<repo>`.
   - The kit ships an installer script. It needs bash, `curl` and `sha256sum`, and `gh` for the attestation check. It runs only at install or upgrade time, never from a hook. It takes the artifact for the consumer's platform from the GitHub Release at the tag that matches the kit version. It trusts the artifact only if all of these hold: the `SHA256SUMS` entry matches the downloaded file's SHA-256, and `SHA256SUMS` itself verifies with `gh attestation verify` against the release workflow of `<owner>/<repo>`. Without `gh`, the install stops with a message; the trust root is the signing workflow, not the download host.
   - Version binding: the binary reports its kit version (set at build time). The installer writes the binary and a manifest (kit version, analyzer version, binary SHA-256) next to the installed hooks. Each active call checks that the binary's SHA-256 matches the manifest and that `analyzer --version` matches the version constant in the hook files. A mismatch, a tampered binary or a half-finished upgrade is "incompatible" and denies.
   - Upgrade replaces the hooks, binary and manifest together, from one tag, so a partial upgrade is caught by the version check and denies.
   - Add a Nix package built from the module.
   - Test before the default changes (step 7): on all four supported targets, a fresh install, an upgrade from the previous tag, a wrong-version binary and a tampered binary each behave as specified. These run in CI.
7. **Default to the analyzer.** Only after step 6's tests pass on all four targets and the evidence gates hold. Then an active role with a missing, unverified or incompatible analyzer denies, with an install message. Passive sessions are unaffected. Update the README requirements section and the `AGENTS.md` rule (wording below).
   - Unsupported targets (anything outside the four, for example Windows): they set `PLAYBOOK_ANALYZER=bash` explicitly and keep the bash analyzer until step 8. This is a consumer-visible change at step 7, and it is listed in the release notes.
8. **Delete the coordinator-only bash screens.** Once step 7 has run clean for a release, delete only the coordinator screens in `coordinator-guard.sh` and any helper that has no remaining caller. Keep `parse_command` and `split_cmd` in `guard-lib.sh`: `worker-guard.sh` and `guard-lib.sh` still call them until step 9. Keep every test case. `test-hooks.sh` stays green.
9. **Worker guard on the same analyzer.** Port its policy with the same parity rule and gates as steps 3–7. The bash tokenizer (`parse_command`, `split_cmd`) is deleted only when no caller remains, including the worker's and `guard-lib.sh`'s references. That deletion is its own PR. A separate decision then covers the registry.
10. **Host-native moves**, each as its own PR after the host behaviour is verified. Each one shrinks the analyzer's scope.

**Parity rule.** During the port, every existing case in `hooks/tests/test-hooks.sh` keeps exactly the same expected outcome under both the bash entrypoint and the Go entrypoint. No case is deleted, skipped, or edited to match new behaviour. An intentional behaviour change is not part of the port. It goes in its own reviewed PR, with named regression cases and an explicit comparison baseline: the corpus exported at step 2 from the commit before the change. The backslash-newline case (`grep -\<newline>i x f`) is the first such change. During migration the Go analyzer keeps the existing denial; any relaxation is a separate PR (open question 2).

**Release gate.** The full `test-hooks.sh` suite runs through both entrypoint modes (`PLAYBOOK_ANALYZER=bash` and `PLAYBOOK_ANALYZER=go`), with no case skipped. The bash-owned state paths (registry, broker and worktree checks, which stay in bash) are therefore verified in hybrid mode too. The corpus parity job (step 4) does not replace this gate.

**Not yet covered.** A grammar-based differential test (random command lines, old against new) would find cases the corpus misses. Add it at step 4.

## Proposed AGENTS.md wording

This ADR proposes a change to the dependency rule. It is not applied in this PR, and the current rule stands until step 7.

Current:

> Guards need only bash 4 or newer, `jq`, `git` and GNU coreutils. Do not add a dependency for a guard.

Proposed:

> Guards need bash 4 or newer, `jq`, `git` and GNU coreutils. The command analysis for the coordinator and worker guards runs as one Go binary built from the `guard/` module in this repository. Consumers install it at the version matching their hooks, through the kit's installer, which verifies the release checksum and build provenance. An active guard that needs the binary denies when the binary is missing, unverified or of another version. Passive sessions are unchanged. Do not add any other runtime or dependency to a guard without a new ADR that amends this rule.

## Risks

1. **Distribution and trust.** Consumers need a verified binary for their platform. Without a verified install, an active role is denied: safe, but it blocks the agent. Mitigations: the checksum and attestation check in the installer, the version binding (a wrong or tampered binary denies), a Nix package, a clear install message, and no run-time downloads. Unsupported targets stay on bash until step 8, then build from source or lose active roles.
2. **Parser drift.** A new `mvdan.cc/sh` version can change how a line is parsed, and the Go toolchain moves quickly (the newest parser release already needs Go 1.26). The reported parity results depend on the pinned version. Mitigations: pin the version, keep the corpus in CI, and update the pin in its own PR with the parity job and the release gate.
3. **Two implementations during migration.** A policy rule can be ported wrongly. The prototype's first run had 15 such mistakes. Mitigations: the parity job on every PR, the release gate in both modes, and the bash analyzer's coordinator screens deleted only at step 8, after a clean release.
4. **Unmeasured performance.** The latency gain is a reported prototype figure, not a production result. If the end-to-end benchmark (Evidence gates) shows a smaller gain, the decision rests on correctness and maintainability, and this ADR is amended before step 7.

## Open questions for the owner

1. Which consumer platforms and install methods must work before Go becomes the default (step 7)? The current proposal is linux and darwin on amd64 and arm64, installed by the kit's installer with a `gh` attestation check, or through Nix. Do you need Windows, or an install path that does not require `gh`?
2. Should the backslash-newline-in-option case (`grep -\<newline>i x f`) keep the existing denial during migration, with any relaxation reviewed separately? Recommendation: keep the denial.
