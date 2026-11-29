# 0001. Implementation language for the guard hooks

- Status: Accepted (owner decision, 2026-11-29)
- Date: 2026-11-29

## Context

The guard hooks are bash: `coordinator-guard.sh` (750 lines), `guard-lib.sh` (874), `playbook-registry.sh` (1259), `worker-guard.sh` (623), `reviewer-guard.sh` (105). The suite `hooks/tests/test-hooks.sh` is 2594 lines with 1129 assertions at origin/main `a586cff`, and it is the behaviour spec.

Most of the review cost is in one place: a hand-written shell tokenizer and screen in `guard-lib.sh` (`parse_command` and `split_cmd`, 196 lines) and `coordinator-guard.sh` (the screens, 183 lines). One PR needed six review rounds (as reported by the maintainer). Each round found another way the shell reads a line differently from the guard: `uniq -`, globs, `$'…'` ANSI-C strings, `$"…"` locale strings, backslash-newline, abbreviated GNU long options, and unquoted expansions. The registry's `status` command needed three failure outcomes, split late. The tokenizer is shared: `coordinator-guard.sh` (10 references), `worker-guard.sh` (3) and `guard-lib.sh` (3) depend on it. `reviewer-guard.sh` does not.

The kit is consumed by other repositories. Hooks are wired into agent hosts such as Claude Code and Codex, so consumer install friction counts as much as code quality. The current rule in `AGENTS.md` is that a guard needs only bash 4 or newer, `jq`, `git` and GNU coreutils.

Question: is bash still the right language for the hooks, and if not, what should replace it and how do we get there without breaking consumers? An earlier revision screened Rust on paper. This ADR measures Go and Rust on the same corpus (Evidence), and the owner then accepted a staged hybrid with Rust (Decision).

## Options

**A. Keep bash and freeze the parser.** No new parser features. A guard fails closed on anything that is not a simple command from a small allowlist: refuse `$'…'`, `$"…"`, line continuations, globs and expansions in any argument, not only in screened tools.
- Correctness: unchanged in kind. Each new edge case is still found by review and fixed by hand, but the freeze removes allowed syntax, so the surface stops growing.
- Maintainability: the tokenizer stays hand-written and only a few people can change it safely.
- Consumers: nothing to install, but the accepted syntax tightens. Some commands that work today would be denied. That is a consumer-visible behaviour change and needs a release note.
- Latency: unchanged (the bash rows in Evidence).
- CI: no change. Migration: none.

**B. Hybrid: a small compiled analyzer, thin bash entrypoints.** Command analysis uses a shell-syntax parser: `mvdan.cc/sh/v3` in Go (prototype) or `brush-parser` in Rust (chosen, see Decision). The registry state machine can move later. The hook files stay as thin `exec` shims, so the paths in consumer settings stay valid. When the binary is missing and a role is active, the shim denies (fail closed) and prints how to install it. Passive sessions still exit 0 before reading input, as now. The install and verification path is specified under Migration plan, step 6.
- Correctness: the parser is a real shell parser. Quoting, expansions and separators come from the AST, not from hand-written rules. Backslash-newline still needs a raw-text check, because the AST drops it from unquoted words (Evidence). Parity on the corpus and on the extra probes is in Evidence.
- Maintainability: the policy is typed code with table tests. Registry work can wait.
- Consumers: needs a verified release binary for each supported platform, installed by the release installer or the Nix flake output (step 6). Source builds are not supported at cutover.
- Latency: a reported prototype observation, see Evidence. Not a production measurement.
- CI: adds a toolchain job and a release job. One-time setup: the release job, the installer and the flake. Recurring per release: four builds, checksums, attestations, verification, Nix builds, and install and upgrade tests on each target.

**C. Full rewrite in one language.** One static binary with a subcommand per guard, no bash in the hooks. Same distribution cost as B.
- Correctness and maintainability: as B, plus the registry.
- Migration: the registry (1259 lines of bash, jq, leases and a mkdir lock) is the largest rewrite and the least evidence-backed. Its review churn is smaller than the parser's. Doing it at the same time as the parser port would multiply the parity work.
- Recommendation: do not start here. C is the end state of B if the registry is still painful after B lands.

**D. Another language.** Judged on the same criteria.
TypeScript or Node: consumers would need Node on every machine. Rejected on install friction alone.
Python: consumers need an interpreter on every machine, and packaging is less predictable than one binary. Rejected on install friction alone.
Rust: measured in this revision (Evidence) and chosen by the owner (Decision). It gives a smaller, faster-starting binary. Its shell parsers are weaker for this problem. `brush-parser` drops backslash-newline from unquoted words and gives `$[expr]` and `$((expr))` the same node, so both need raw-text checks, and it rejects a trailing backslash that bash accepts. `tree-sitter-bash` splits `grep -\<newline>i` into two arguments, so its argv differs from bash's. Rust also costs more to build and maintain (53 crates, 75 s cold build).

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

**Status of the numbers.** Every number in this section is a reported prototype observation by the author. It comes from one x86_64 Linux machine with 6 cores, which was under load from other jobs (1-minute load average 23 to 41 during the latency runs). The prototypes are not committed to this repo. They cover the coordinator allowlist and its tool-name rules. They do not implement the registry, broker, worktree or sudo checks. The numbers cannot be reproduced from this repo, and this ADR does not claim they can. They support the direction of the decision. They are not a production result.

**Prototypes.** Two throwaway programs with the same policy, written from `coordinator-guard.sh` at `a586cff`. Each reads the hook JSON on stdin and exits 0 (allow) or 2 (deny, with the same JSON the bash guard writes).
- Go 1.24.13 with `mvdan.cc/sh/v3` v3.12.0. This is the newest release that builds on Go 1.24; v3.14.1 requires Go 1.26.
- Rust 1.100.0 with `brush-parser` 0.5.0 (MSRV 1.88) and `serde_json`, built for musl.

Both were built in containers, because no toolchain is installed on the host, from scratch directories outside the repo.

**Corpus.** A scratch copy of `test-hooks.sh` at `a586cff`, with a wrapper that records every `expect_allow` and `expect_deny`, gives the same `1129 passed, 0 failed` as the original. The corpus is a parity baseline: it measures agreement with the bash guard at `a586cff`. It is not an independent oracle for shell correctness, because the bash guard's own behaviour is what it records.
- 244 records are selected: the fixture coordinator with the fixture registry and no other state. Thirty of them also set a directory fixture. The decisions do not depend on the directory.
- 8 are selected but not executed, because they need the registry, the publish broker, `git worktree add` or sudo. A skipped case is not verified.
- Both prototypes: 244 selected, **236 executed** (236 pass, 0 fail), 8 skipped. The corpus needed no rule changes.

**Extra probes.** 184 command lines written for this review: the owner's edge list and more, covering continuations, `$'…'`, `$"…"`, `$[…]`, redirects, separators, compound commands, and the options of git, gh, sort, uniq, diff, sed, date and rg. The bash guard is the parity reference, not an independent oracle.
- First run: Go disagreed on 2 lines and Rust on 3. Both analyzers denied `echo $[1+2]` and `ls &>/dev/null`, which bash allows. Rust also denied `echo \` (a trailing backslash), which bash allows.
- Fixed in both: `$[expr]` is an expansion (flagged like `$name`, not denied), and `&>/dev/null` and `&>>/dev/null` are allowed. Bash reads them as `&` followed by `>/dev/null`.
- After the fixes: Go 0 disagreements; Rust 1. `brush-parser` rejects a trailing backslash in the tokenizer, so Rust fails closed on that line. Not fixed.

**Backslash-newline (decided).** `grep -\<newline>i x f` is denied by the bash guard and by both analyzers, and that denial stays during the migration. Neither AST keeps a continuation inside a word, so each analyzer checks the raw text of the word for a backslash-newline outside single quotes. Any relaxation is a separate reviewed PR with its own regression cases. The owner has not chosen to relax it.

**Crate survey (Rust route).** Checked against each crate's source and crates.io metadata on 2026-11-29.

| Crate | Last release / repo activity | Licence | Bash coverage and word model | Result |
|---|---|---|---|---|
| `brush-parser` 0.5.0 | 2026-11-26 / pushed 2026-11-27 | MIT | Bash. Word pieces for `$'…'`, `$"…"`, parameter, command and arithmetic expansion, here-docs and process substitution. Globs appear as text. Backslash-newline is removed from unquoted word values; token spans stay exact. | Chosen for Rust |
| `yash-syntax` 0.25.0 | 2026-09-06 / pushed 2026-11-28 | GPL-3.0-or-later | POSIX, with a `$'…'` unit. No `$"…"` unit found. | Rejected: a binary that links it would be GPL-3.0 |
| `conch-parser` 0.1.1 | 2019-05-15 / archived 2021-02-22 | MIT/Apache-2.0 | POSIX. No `$'…'` or `$"…"`. | Rejected: unmaintained |
| `tree-sitter` 0.27.2 with `tree-sitter-bash` 0.25.1 | 2026-11-07 / grammar pushed 2026-09-13 | MIT | Concrete syntax tree with bash nodes (ANSI-C, translated strings, process substitution, here-docs). Splits `grep -\<newline>i` into two words. The `$` of `$"x"` sits outside the string node. | Rejected: argv differs from bash's |

**Go and Rust, same policy and corpus.** Same machine, same payloads.

| Measure | Go (`mvdan.cc/sh/v3` v3.12.0) | Rust (`brush-parser` 0.5.0, musl) |
|---|---|---|
| Corpus: 244 selected; executed 236 (pass / fail), skipped 8 | 236 / 0 / 8 | 236 / 0 / 8 |
| Extra probes (184): disagreements with bash, first run to after fixes | 2 to 0 | 3 to 1 |
| Known wrong cases after fixes | none | `echo \` (fails closed) |
| Analyzer size (non-blank source lines) | 666 | 643 |
| Static binary, linux amd64, stripped | 2,273,464 bytes, static | 812,184 bytes, static-pie, no shared libraries |
| Clean build in a container | 11 s (`go build` with empty caches, including the module download) | 75 s (`cargo build --release --locked` with an empty cargo home, `rust:1-alpine`) |
| Direct dependencies | 1 module (`mvdan.cc/sh/v3`) | 2 crates (`brush-parser`, `serde_json`) |
| Total build-graph dependencies | 1 module, no transitive modules | 53 crates |
| Analyzer latency, median of 6 rounds of 200 calls (range) | 7.1 ms per call (4.1 to 8.1) | 2.2 ms per call (0.9 to 2.7) |

Bash rows for reference, same payload (`git log --oneline -20 | head -5` on the allow path), same six rounds: the active coordinator guard takes 103 ms per call (44 to 146), the passthrough path 26 ms (12 to 50), and a bare `bash -c 'exit 0'` 8 ms (4 to 13). The rows are not like-for-like. The bash rows time the whole hook; the analyzer rows time only the analyzer process, without the shim, registry or version check. Under this load the analyzer rows sit close to the process-start floor, so the Go and Rust gap does not decide the language. Rust's binary is smaller (812 KB against 2.27 MB) and its analyzer-only latency is lower in this run. Both are real prototype advantages. Neither demonstrates an end-to-end gain: the latency rows omit the shim, registry and version check, and the benchmark in the gates below has not been run.

**Evidence gates for cutover.** Step 7 (the default switch) requires both of these:
1. The committed parity job (step 4) and the release gate pass in both modes, with no skipped case.
2. A like-for-like end-to-end benchmark, committed with the repo: same machine, same recorded hook payloads, timing the real hook entrypoint in each mode (bash entrypoint with bash analyzer, Rust entrypoint with Rust analyzer), including process start, the shim and the version check. Its script and raw output are committed in the PR that switches the default. Any speedup claim is made from that output only.

If the benchmark does not show a gain, the speed case for Rust falls away, and this ADR is amended before step 7 to record whether the owner still accepts Rust's trade-offs.

**Repo gates on origin/main `a586cff`.** `bash hooks/tests/test-hooks.sh`: 1129 passed, 0 failed.

## Decision

**Accepted (owner decision, 2026-11-29): option B, staged, with Rust in place of Go.** A Rust command analyzer comes first; the registry stays in bash. The hook files remain the public entry points.

The earlier revision recommended Go on parser model, maintainability and build cost. The owner chose Rust and accepted these trade-offs:
- Smaller binary (about 0.8 MB static musl, against 2.27 MB for Go) and lower analyzer-only latency (2.2 ms against 7.1 ms per call). Neither is an end-to-end gain yet (Evidence gates).
- More parser glue. `brush-parser` drops backslash-newline from unquoted words and gives `$[expr]` and `$((expr))` the same node, so the analyzer needs raw-text checks for both. Go needed one raw-text check.
- A larger build graph: 2 direct and 53 total crates, and a clean build of about 75 s (Go: 11 s).
- One known compatibility gap: a trailing `echo \` fails closed, while bash accepts it. The port PR must close the gap or match the bash guard's outcome (allow). Existing case outcomes may not change during migration.

The parser is `brush-parser` 0.5.0 (MIT), pinned exactly in `analyzer/Cargo.lock`, with `serde_json`. Go with `mvdan.cc/sh/v3` (Options B) stays documented as the evaluated alternative and the fallback if the Rust parser proves unfit. Switching needs a new ADR.

Supply chain for the Rust analyzer:
- `Cargo.lock` is committed, and every build and test uses `--locked`.
- CI runs `cargo deny` (licences, advisories, duplicate and unknown sources) and `cargo vet` (an audit entry for each crate).
- Dependency updates are separate PRs, each run through the parity job and the release gate.
- `rust-toolchain.toml` pins the toolchain (1.100.0 in the prototype). The crate sets `rust-version = "1.88"`, the `brush-parser` MSRV.

Analyzer selection: explicit, never silent. `PLAYBOOK_ANALYZER` chooses `bash` or `rust`. If the selected analyzer is missing, fails verification or is the wrong version, and a role is active, the call denies. There is no fallback from one analyzer to the other at run time, because a fallback would hide a broken install and keep two implementations in use at once. The bash analyzer is removed only at step 9 (below), after both guard ports pass the full suite in both modes.

The registry stays in bash because it is a separate parity problem (state, leases, a mkdir lock and jq), and porting it with the parser would mix two parity problems in one review.

Why not C now: the registry is the largest rewrite, and the evidence for it is weaker than for the parser. Porting it with the parser would double the parity work at once. Revisit after B.

## Consequences

- Positive: the quoting and expansion rules come from a published shell parser. Policy changes are typed Rust with table tests. The reported prototype figures are in Evidence; the production speedup is unmeasured and will be reported only from the benchmark gate.
- Negative: consumers must install a verified binary through the installer or the Nix flake output (step 6). Each release needs builds for four targets, checksums, attestations, Nix checks, and install and upgrade tests. A Rust toolchain and the `cargo deny` and `cargo vet` checks join CI. The parser and its 53-crate graph are dependencies to pin and audit. Each active call also runs a version check and a SHA-256 of the binary; that cost is part of the benchmark gate.
- Neutral: `hooks/tests/test-hooks.sh` stays the spec. No case may be deleted, skipped or weakened, and every new rule gets a case there.
- Some rules will move to the host (table above). That work is independent and can land before or after the port.

## Migration plan

Each PR keeps `bash hooks/tests/test-hooks.sh` at `0 failed`, `shellcheck`, `lint-skills` and `actionlint` green. The full hook suite stays green at every step, not only at the end.

1. **This ADR.** Docs only.
2. **Export the corpus from the suite.** `expect_allow` and `expect_deny` in `test-hooks.sh` write `{name, guard, payload, env, expect}` lines to a file when an environment variable names one. The cases do not change. This replaces the scratch instrumentation used here.
3. **Rust analyzer for the coordinator policy, not wired.** A Cargo crate in `analyzer/` at the repository root, with `Cargo.lock` committed, and table tests for every screen and the parser glue. CI runs `cargo fmt --check`, `cargo clippy --locked -- -D warnings`, `cargo test --locked`, `cargo deny check` and `cargo vet`. The corpus runner from step 2 is a Rust test, so the Rust code has a direct test against the same expectations.
4. **Parity job.** Run the corpus through the bash entrypoint and the Rust analyzer; the two must agree on every in-scope case. Out-of-scope state cases stay in bash. Start advisory, then make it required. This is a subset check; the release gate below is the full check.
5. **Switch the coordinator entrypoint** to call the analyzer when `PLAYBOOK_ANALYZER=rust` is set. The default stays `bash`. CI runs the full `test-hooks.sh` in both modes (release gate below).
6. **Release pipeline, install paths and Nix.**
   - Build `linux` on `amd64` and `arm64` as static musl binaries, and `darwin` on `amd64` and `arm64` natively. These four are the supported targets. Anything else is unsupported (see step 7).
   - Each tagged release publishes the binaries, a `SHA256SUMS` file, and a build-provenance attestation for `SHA256SUMS`, made by the release workflow of `<owner>/<repo>` from that tag. The binaries are covered through their entries in `SHA256SUMS`.
   - **Installer path.** The kit ships an installer script. It needs bash, `curl`, `sha256sum` and `gh`. It runs only at install or upgrade time, never from a hook. For the requested release tag, it downloads the artifact and `SHA256SUMS`, then checks, in order, before it changes anything on disk: (1) `gh attestation verify` passes for `SHA256SUMS`, with the signer set to the release workflow of `<owner>/<repo>` and the source ref set to the tag; (2) the artifact's SHA-256 matches its entry in the verified list; (3) the binary's reported kit version equals the requested version. Only then are the hooks, binary and manifest (kit version, analyzer version, binary SHA-256) written to a staging directory and swapped into place together. Any earlier failure leaves the previous install untouched.
   - **Nix path (supported at cutover).** The flake has `packages.<system>.default` for the four systems above. It is the only build-from-source path that is supported, because it meets the same contract:
     1. One source. The flake input is pinned by `flake.lock` (rev and narHash) to a release tag's commit. `rustPlatform.buildRustPackage` (or crane) builds the analyzer from `analyzer/Cargo.lock`, with `cargoHash` pinned in place of a vendor hash, and the release flags. One derivation installs the hooks, the analyzer and `share/<kit>/manifest.json` (kit version, analyzer version, analyzer SHA-256). Nothing is fetched at run time.
     2. Digest source. The derivation hashes the installed analyzer bytes after strip and fixups, writes that digest into the manifest in the same output, and the hooks in that output check against it. The digest is per built output and system; it is not copied from `SHA256SUMS`. This is an integrity and version check, not byte identity with the release binaries and not independent provenance: an output rebuilt with a replaced analyzer and a regenerated manifest passes.
     3. Trust root: the consumer verifies the tag. The maintainer's signing key fingerprint is published in the `<owner>/<repo>` README and pinned in the consumer's config. At install and at each upgrade, before the lock is written, the consumer resolves the target tag to its commit, verifies that tag's signature against the pinned key (an unsigned tag or another signer is refused), and writes `flake.lock` with rev equal to that verified commit. A lock rev that differs from the verified commit refuses the upgrade. A verified signed source pin is the trust model; byte identity is not required. The hooks do not re-check the signature. The Nix path does not use `gh attestation`, because the Nix output is not the release artifact.
     4. Version binding. The hooks check the manifest on every active call, exactly as on the installer path: the analyzer's `--version` must equal the kit version in the hooks, and its SHA-256 must equal the manifest. A missing manifest or a mismatch denies.
   - **Version binding, every path.** The binary reports its kit version (set at build time). Each active call checks that the binary's SHA-256 matches the manifest and that `analyzer --version` matches the version constant in the hook files. A mismatch, a tampered binary or a half-finished upgrade is "incompatible" and denies.
   - **Upgrade** runs the same checks and replaces the hooks, binary and manifest together, from one tag. For Nix, the upgrade moves the flake lock to the new tag.
   - **Source builds** (`cargo build` from a checkout) are not an install path.
   - **Tests before the default changes (step 7).** On all four targets, in CI, through both paths (installer and Nix): a fresh install, an upgrade from the previous tag, a wrong-version binary, a tampered binary (for Nix, a copied output with a replaced analyzer), and a mixed set (hooks from one tag, analyzer from another) each behave as specified. For the installer, a valid `SHA256SUMS` whose binary is from another release (wrong ref) is also tested. For Nix, also an unsigned tag, a tag from another signer, and a lock rev that is not the verified commit must each be refused. The Nix checks are `nix build .#default` and `nix flake check` on each system. Each of these cases must deny or pass as specified; none may be skipped.
7. **Default the coordinator to the analyzer.** Only after step 6's tests pass on all four targets and the evidence gates hold. Then an active coordinator role with a missing, unverified or incompatible analyzer denies, with an install message. Passive sessions are unaffected. Update the README requirements section and the `AGENTS.md` rule (wording below).
   - Unsupported targets (anything outside the four, for example Windows) set `PLAYBOOK_ANALYZER=bash` explicitly and keep the bash analyzer until step 9. This is a consumer-visible change at step 7, and it is listed in the release notes.
8. **Worker guard on the same analyzer.** Port its policy with the same parity rule, corpus export and gates as steps 3 to 7, and select it with the same `PLAYBOOK_ANALYZER` setting. Its tokenizer calls stay in place until step 9.
9. **Retire the bash analyzer.** Only after both the coordinator and worker ports pass the full suite in both modes for a clean release. One PR does all of this:
   - Retire the two-mode release gate. The full `test-hooks.sh` runs in Rust mode only, with every case kept.
   - Delete the bash analyzer: the coordinator and worker screens, `parse_command`, `split_cmd`, and any helper left without a caller, in `coordinator-guard.sh`, `worker-guard.sh` and `guard-lib.sh`. The registry stays in bash and is not touched.
   - Unsupported targets lose active roles at this step: their active calls deny with an install message. This is a breaking consumer change and goes in the release notes.
10. **Registry.** A separate decision after step 9. It is not part of this ADR.
11. **Host-native moves**, each as its own PR after the host behaviour is verified. Each one shrinks the analyzer's scope.

**Parity rule.** During the port, every existing case in `hooks/tests/test-hooks.sh` keeps exactly the same expected outcome under both the bash entrypoint and the Rust entrypoint. No case is deleted, skipped, or edited to match new behaviour. The trailing-backslash gap (`echo \`) is closed in the port PR, by matching the bash outcome. An intentional behaviour change is not part of the port. It goes in its own reviewed PR, with named regression cases and an explicit comparison baseline: the corpus exported at step 2 from the commit before the change. The backslash-newline case (`grep -\<newline>i x f`) keeps its denial in both analyzers; any relaxation is a separate reviewed PR (see Evidence).

**Release gate.** The full `test-hooks.sh` suite runs through both entrypoint modes (`PLAYBOOK_ANALYZER=bash` and `PLAYBOOK_ANALYZER=rust`), with no case skipped. The bash-owned state paths (registry, broker and worktree checks, which stay in bash) are therefore verified in hybrid mode too. The corpus parity job (step 4) does not replace this gate. The gate stays two-mode until step 9 retires it.

**Not yet covered.** A grammar-based differential test (random command lines, old against new) would find cases the corpus and the hand-written probes miss. The 184 probes found 3 disagreements in the first run, so the hand-written set is not enough on its own. Add the differential test at step 4.

## Proposed AGENTS.md wording

This ADR is accepted, but it does not change the dependency rule in this PR. The current rule stands until step 7. The sentence about the worker guard takes effect at step 8.

Current:

> Guards need only bash 4 or newer, `jq`, `git` and GNU coreutils. Do not add a dependency for a guard.

Proposed:

> Guards may depend on bash 4 or newer, `jq`, `git`, GNU coreutils and the kit's verified Rust analyzer binary. The binary is built from the `analyzer/` crate in this repository and installed by the kit's installer, which verifies the build-provenance attestation of the checksum list against the requested release tag, the binary checksum and the binary's version, or by the kit's Nix flake output, pinned to a release tag whose signature the consumer verifies. An active guard that needs the binary denies when it is missing, unverified or of another version. Passive sessions are unchanged. The analyzer source stays in its own top-level directory and never goes under `skills/`. Do not add any other runtime or dependency to a guard without a new ADR that amends this rule.

## Risks

1. **Distribution and trust.** Consumers need a verified binary for their platform. Without a verified install, an active role is denied: safe, but it blocks the agent. Mitigations: the signer, tag, checksum and version checks in the installer; the flake lock pinned to a signed tag for Nix; the version binding (a wrong or tampered binary denies); a clear install message; and no run-time downloads. Unsupported targets keep the bash analyzer until step 9, then lose active roles.
2. **Parser maturity and drift.** `brush-parser` is young (0.5.0) and has a single upstream. A new version can change how a line is parsed, and the reported parity results depend on the pinned version. Mitigations: pin the exact version in `Cargo.lock`; review the crate source on every update (vendor review); keep the corpus in CI; update the pin in its own PR with the parity job and the release gate. Fallback: the Go design in Options B stays documented as the evaluated alternative, and switching needs a new ADR.
3. **Two implementations during migration.** A policy rule can be ported wrongly. An earlier prototype run had 15 such mistakes. In this revision the first run of the probes disagreed with bash on 2 lines (Go) and 3 lines (Rust). Mitigations: the parity job on every PR, the release gate in both modes, and the bash analyzer deleted only at step 9, after both ports pass the full suite in both modes.
4. **Unmeasured performance.** The latency gain is a reported prototype figure, not a production result. If the end-to-end benchmark (Evidence gates) shows a smaller gain, the decision rests on correctness and maintainability, and this ADR is amended before step 7.
5. **Build and dependency cost.** The Rust route builds 53 crates in about 75 s, and each crate is supply-chain surface. Mitigations: `Cargo.lock` with `--locked` builds, `cargo deny` and `cargo vet` in CI, and dependency updates in their own PRs.

## Open questions for the owner

1. Who signs off `cargo vet` audits for new or updated crates? Proposed: the maintainer, the same person who signs release tags.
