# playbook-guard

A PreToolUse hook for agent hosts. It reads the hook JSON on stdin and does two things:

1. **Spawn allowlist.** A call to a spawn tool must match an entry in the owner's policy on role, provider, model and effort. Anything not listed is denied.
2. **Tool deny lists.** Tool-name globs, global and per role. Spawn tools are never denied by these lists.

It does not parse shell commands, screen Bash arguments, or count concurrency. See [ADR 0002](../docs/adr/0002-simplified-guard.md).

## Install

Nix (needs flakes):

```sh
nix profile install .#playbook-guard
```

Cargo (needs a Rust toolchain):

```sh
cargo install --path guard
```

Either puts `playbook-guard` on `PATH`. Both are the only ways to get the binary; there is no release download yet.

## Policy

The guard reads `$PLAYBOOK_POLICY`, or `~/.config/agent-playbook/policy.toml` when that is unset.

- **No file:** the guard exits 0 before it reads stdin, so it does nothing.
- **File present, malformed:** every tool call is denied with the parse error, until the file parses. Unknown keys are errors, so a typo fails closed.
- **File present, unreadable:** denied the same way.

Start from [`policy.example.toml`](policy.example.toml). It uses placeholders only.

### Spawn matching

Spawn tools are matched by base name: the part after the last `__`, so `mcp__<server>__delegate_task` matches `delegate_task`. The names are `delegate_task`, `t3_thread_launch`, `create_threads`, `schedule_task`, `request_model_lane`, `Agent`, `Task`, `Workflow` and `spawn_agent`. `spawn_agent` is the name Codex puts in hook stdin for its native sub-agents (see [Codex spawn source](#codex-spawn-source)).

| Field | Source in the spawn call | Missing value |
|---|---|---|
| role | `role` for `delegate_task` (and a child's own `role`); `subagent_type` for `Agent` and `Task`; `agent_type` for `spawn_agent`; `default` for every other spawn tool | `default` |
| provider | `target.providerInstanceId`, then `modelSelection.instanceId`, then top-level `providerInstanceId` / `instanceId`. `spawn_agent` has no provider field | matches only a `*` provider glob |
| model | `target.model`, then `modelSelection.model`, then top-level `model` | `inherit` |
| effort | `options.effort` or `options.reasoningEffort` under `target`, `modelSelection`, or top level (object or array of `{"id", "value"}`); then top-level `reasoning_effort` (`spawn_agent`) | matches only entries that omit `effort` |

An entry matches when every field it sets matches. `until` is RFC3339 UTC with optional fractional seconds, kept to nanoseconds; at and after that instant the entry is void.

**Every selection counts.** One spawn call can ask for several selections, so the guard checks each and denies the call if any one fails:

- The outer call is one selection when it carries a selection key (`target`, `modelSelection`, `model`, `options`, `providerInstanceId`, `instanceId`, `reasoning_effort`).
- Every nested object that carries a selection key is one selection, at any depth. `create_threads` children are the main case, since each child's `target` is its own selection.
- Every element of a `threads` array is one selection, even with no selection key. Such a child inherits. Other array elements, such as `attachments` or `items`, count only when they carry a selection key.
- A call with no selection anywhere is one `inherit` selection, so `Agent` with only `subagent_type` is checked as `inherit`.

A deny names the first failing selection, and says `(selection i of n)` when the call has more than one.

**Shape sources.** The keys above come from the T3 tool schemas (`create_threads`, `t3_thread_launch`, `delegate_task`, checked 2026-11-30) and from Codex source at commit `b2d7473` (see [Codex spawn source](#codex-spawn-source)). The Claude `Agent` input is not checked. The guard reads only the keys listed and nothing deeper. A spawn tool that keeps its model under another key is checked as `inherit`. An `allow` entry with `model = "*"` would then let it through. Do not write that unless you mean it.

### Deny lists

```toml
[deny]
global = ["mcp__*__pull_request_merge"]

[deny.roles]
"<worker-role>" = ["Edit", "Write"]
```

Deny globs match the `tool_name` the host sends. Codex sends file edits as `apply_patch`, so a Codex role should deny `apply_patch`, not `Edit` or `Write` (see [Codex spawn source](#codex-spawn-source)).

The session role comes from `PLAYBOOK_ROLE`. If that is unset, the thread id from `PLAYBOOK_THREAD_ID` (or `T3CODE_THREAD_ID`) is looked up in `[threads]`. A session with no role gets only the global list.

## Deny output

A denied call gets the same reason on both channels:

- exit code `2`, with `playbook-guard: <reason>` on stderr;
- on stdout, `{"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason": "<reason>"}}`.

The spawn deny text is: `Not in the owner allowlist: role=<r> provider=<p> model=<m> effort=<e>. Ask the owner in the decisions chat. Never ask to disable this guard.` When the call has several selections, `(selection i of n)` follows `allowlist` and names the first failing one.

## Host registration

### Claude Code

In `~/.claude/settings.json`:

```json
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "*",
        "hooks": [
          {
            "type": "command",
            "command": "playbook-guard",
            "onFailure": "block"
          }
        ]
      }
    ]
  }
}
```

`matcher: "*"` matches every tool, and MCP tools appear as `mcp__<server>__<tool>`. `onFailure: "block"` is explained under "When the binary is missing" below.

### Codex

In `$CODEX_HOME/hooks.json` (default `~/.codex/hooks.json`), or `.codex/hooks.json` in a trusted project:

```json
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": ".*",
        "hooks": [
          {
            "type": "command",
            "command": "playbook-guard",
            "timeout": 10
          }
        ]
      }
    ]
  }
}
```

Codex asks you to review and trust non-managed hooks before they run.

## Host payloads (checked 2026-11-30)

Both host docs were read on this date. Neither host was run against the guard.

**Claude Code** ([hooks reference](https://code.claude.com/docs/en/hooks)):
- stdin includes `session_id`, `cwd`, `hook_event_name`, `tool_name`, `tool_input` and `tool_use_id`. The guard reads only `tool_name` and `tool_input`.
- MCP tools are named `mcp__<server>__<tool>`. Matcher `"*"` matches all tools.
- Deny: exit code 2 with the reason on stderr, or JSON on stdout with `hookSpecificOutput.permissionDecision: "deny"`. The guard sends both.
- Missing or failing command: a non-blocking error on PreToolUse, and the tool call goes ahead. A timeout is handled the same way.
- Blocking that failure: `"onFailure": "block"` on a command hook, in Claude Code v2.1.295 or later.
- The Agent tool's input (`subagent_type`, `model`) is not in the sections read, so it is unverified.

**Codex** ([hooks](https://learn.chatgpt.com/docs/hooks); the older `developers.openai.com/codex/hooks` redirects here):
- stdin includes `session_id`, `cwd`, `hook_event_name`, `model`, `tool_name`, `tool_input` and `tool_use_id`, plus `turn_id` and `permission_mode` for PreToolUse. The guard reads `tool_name` and `tool_input`.
- MCP tool calls fire PreToolUse, matched by the MCP name such as `mcp__filesystem__read_file`.
- Deny: JSON with `hookSpecificOutput.permissionDecision: "deny"` and `permissionDecisionReason`, or exit code 2 with the reason on stderr.
- Native sub-agents: the docs do not name the stdin `tool_name` for them. The source does, and the guard follows the source. See [Codex spawn source](#codex-spawn-source).
- Missing or failing command for a local PreToolUse hook: **not stated in the docs.** The doc's failure statement covers only SessionEnd and cloud-orchestrated hooks.

## Codex spawn source

The Codex docs do not list the spawn tools' payload, so this section comes from the Codex source at commit [`b2d7473`](https://github.com/openai/codex/tree/b2d7473520b77938d7bd306afb19f39a197075c1). Line references use that commit.

- **Serialized name.** Hook stdin carries the canonical name. A native sub-agent call is serialized as `spawn_agent`: [`registry.rs` L1288-L1297](https://github.com/openai/codex/blob/b2d7473520b77938d7bd306afb19f39a197075c1/codex-rs/core/src/tools/registry.rs#L1288-L1297) maps the `spawn_agent` tool (default or `multi_agent_v1` namespace) to `HookToolName::spawn_agent()`. `Agent` is only a matcher alias for it, [`hook_names.rs` L41-L50](https://github.com/openai/codex/blob/b2d7473520b77938d7bd306afb19f39a197075c1/codex-rs/core/src/tools/hook_names.rs#L40-L50), and is never serialized.
- **`tool_input`.** The call's raw JSON arguments, parsed as an object ([`registry.rs` L1299-L1305](https://github.com/openai/codex/blob/b2d7473520b77938d7bd306afb19f39a197075c1/codex-rs/core/src/tools/registry.rs#L1299-L1305)). The fields the guard reads:
  - v1, the `multi_agent_v1` namespace ([args](https://github.com/openai/codex/blob/b2d7473520b77938d7bd306afb19f39a197075c1/codex-rs/core/src/tools/handlers/multi_agents/spawn.rs#L236-L245), [schema](https://github.com/openai/codex/blob/b2d7473520b77938d7bd306afb19f39a197075c1/codex-rs/core/src/tools/handlers/multi_agents_spec.rs#L622-L659)): `agent_type`, `model`, `reasoning_effort`, plus `message` or `items`, `service_tier`, `fork_context`.
  - v2, the plain name ([args](https://github.com/openai/codex/blob/b2d7473520b77938d7bd306afb19f39a197075c1/codex-rs/core/src/tools/handlers/multi_agents_v2/spawn.rs#L199-L210)): `agent_type`, `model`, `reasoning_effort`, plus `task_name`, `message`, `service_tier`, `fork_turns`, `fork_context`.
  - So the guard reads role from `agent_type`, model from `model`, and effort from `reasoning_effort`. `spawn_agent` has **no provider field**, so its provider is `(none)`, and only a `*` provider entry can match it. A missing `model` inherits the parent's, which the guard reads as `inherit`.
  - `service_tier` and `fork_context` are not in the policy, so they are not checked.
- **Other agent tools.** Only `spawn_agent` starts a new agent. `send_input`, `send_message`, `followup_task`, `wait_agent`, `list_agents`, `close_agent` and `interrupt_agent` act on agents that already exist. `resume_agent` reopens a closed agent and passes `model: None` ([`resume.rs` L75, L120](https://github.com/openai/codex/blob/b2d7473520b77938d7bd306afb19f39a197075c1/codex-rs/core/src/tools/handlers/multi_agents/resume_agent.rs#L75)), so it chooses no new model. None of them is in the spawn list.
- **File edits.** Codex serializes edits as `apply_patch`, with `tool_input` `{"command": ...}` ([`apply_patch.rs` L367-L371](https://github.com/openai/codex/blob/b2d7473520b77938d7bd306afb19f39a197075c1/codex-rs/core/src/tools/handlers/apply_patch.rs#L367-L371)). `Write` and `Edit` are matcher aliases only ([`hook_names.rs` L28-L34](https://github.com/openai/codex/blob/b2d7473520b77938d7bd306afb19f39a197075c1/codex-rs/core/src/tools/hook_names.rs#L28-L34)). **So a Codex role deny list needs `apply_patch`, not `Edit` or `Write`.**

## When the binary is missing

- **Claude Code.** A command that does not start is a non-blocking error, and the tool call goes ahead. A missing binary silently switches the guard off. Setting `"onFailure": "block"` (in the registration above) makes a missing or crashing guard deny the call instead. That also means a machine where the hook is registered but the binary is not installed denies every tool call, including in sessions that have no policy file. Choose it on purpose.
- **Codex.** The docs do not say. Until a live check is done, treat a missing binary as unknown, not as protection.
- **Either host.** The guard fails closed only when it runs. It cannot protect a session where it never ran.

## Development

```sh
cd guard
cargo fmt --check
cargo clippy --all-targets --locked -- -D warnings
cargo test --locked
```

Without a local toolchain, from the repo root: `nix develop -c sh -c 'cd guard && cargo test --locked'`.

Tests in `tests/cli.rs` feed hook JSON to the built binary. They cover allow and deny for spawn calls, including Codex `spawn_agent` and its missing provider, `until` expiry, inherited models, object and array options, batch `create_threads` (every child checked, each child's own role, and a mixed batch denied), `t3_thread_launch` `modelSelection`, nested selections, attachments that are not selections, an empty allowlist denying native spawns, deny lists by global and role level, spawn tools exempt from deny lists, thread-map versus env roles, malformed policy, and the no-policy case where stdin is never read. Unit tests in `src/` cover the selection walk and nanosecond `until` expiry.
