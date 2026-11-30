# 0002. Simplified guard: a JSON-only Rust hook

- Status: Accepted (owner decision, 2026-11-30, issue #45)
- Date: 2026-11-30
- Supersedes: [0001](0001-hook-implementation-language.md)

## Context

ADR 0001 chose Rust for a hook that analyzes shell commands. The guard needed a shell parser, because it had to decide what a Bash line would do before it ran. That parser and the registry state machine together made the guard about 4,600 lines of shell and Rust with about 6,100 lines of tests. Most review rounds went to how the shell reads a line.

The owner's priority is narrower: which model, effort and provider lane an agent may start, and which tools a role may not use. Neither needs a shell parser. Both can be decided from the hook's JSON payload alone.

## Decision

- The guard is a single binary, `playbook-guard`, in the `guard/` crate. It is a PreToolUse hook. It reads the hook JSON on stdin and never parses shell syntax, never screens Bash arguments, and keeps no state.
- Two checks:
  1. **Spawn allowlist (hard).** A call to a spawn tool (`delegate_task`, `t3_thread_launch`, `create_threads`, `schedule_task`, `request_model_lane`, `Agent`, `Task`, `Workflow`, and Codex's `spawn_agent`) must match an entry in the owner's policy on role, provider, model and effort. A call can carry several selections: a `create_threads` batch has one per child. The guard reads selections only from the locations each tool defines (the table in the [README](../../guard/README.md#spawn-matching)), never from a nested object found by walking the call. Each selection must match, or the whole call is denied. An entry may carry an `until` time, kept to nanoseconds, after which it is void. Anything else is denied.
  2. **Tool deny lists (optional).** Tool-name globs apply globally and per role. The session role comes from `PLAYBOOK_ROLE`, or from a thread map keyed by `PLAYBOOK_THREAD_ID` or `T3CODE_THREAD_ID`. Spawn tools are never denied by these lists.
- The policy lives in `PLAYBOOK_POLICY` or `~/.config/agent-playbook/policy.toml`. With no file, the guard exits 0 before it reads stdin. A file that exists but does not parse denies every tool call (fail closed).
- Rules that are not code, such as "at most one Opus", "never ask to disable a guard", and the review and merge rules, live in skill text.
- The Rust crate is built with `rustc` and `cargo`, and it depends only on `serde`, `serde_json` and `toml`. A `flake.nix` exposes `packages.<system>.playbook-guard` and a devShell with the toolchain. CI runs `cargo fmt --check`, `cargo clippy -D warnings` and `cargo test`.

## Consequences

- **Smaller surface.** Without a shell parser, the guard needs no tokenizer. The review churn that 0001 measured is gone with it.
- **No Bash screening.** A guard that cannot see into shell commands does not stop an agent from running a destructive command through Bash. Host-level controls and the owner's review remain the backstop. Any future Bash rule needs its own decision, not an extension of this guard.
- **Install.** Users install with `nix profile install .#playbook-guard`, or `cargo install --path guard` with a Rust toolchain. There is no release binary yet. The guard is not shipped as a shell script any more, so consumers must install it before they register the hook.
- **Missing binary.** On Claude Code, a hook command that cannot start is a non-blocking error, and the tool call proceeds. The guard therefore does not protect a session whose binary is missing. The fix is `"onFailure": "block"` on the hook entry (Claude Code v2.1.295 or later), which the guard's README registration shows. Codex does not document what happens; see the README.
- **Role of non-spawn tools.** Only `delegate_task`, `Agent`, `Task` and Codex `spawn_agent` (its `agent_type`) carry a role in their input. A `create_threads` child's `role` is read when present, although its schema documents none. Every other spawn tool is checked as role `default`, so their policy entries must use `role = "default"` or allow the call explicitly.
- **Undocumented keys are ignored.** A `model` under a key the per-tool table does not name, such as an `outputSchema` property, does not create a selection. The cost is that a spawn tool that keeps its model under such a key is checked as `inherit`. An `allow` entry with `model = "*"` would then let it through. The table is the contract, and a new tool or field needs its own row and test.
- **Codex.** Codex serializes its native sub-agent call as `spawn_agent`, not `Agent`, so the allowlist has to name it. The shape it reads is sourced from the Codex code, not from the docs; the README cites the commit. Codex has no provider field on `spawn_agent`, so only a `*` provider entry can match it. Codex file edits arrive as `apply_patch`, so an `Edit` or `Write` deny does not stop them.
- **0001 is superseded, not deleted.** Its evidence stays as history. Its status line is updated in a separate PR.
