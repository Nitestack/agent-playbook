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

Spawn tools are matched by base name: the part after the last `__`, so `mcp__<server>__delegate_task` matches `delegate_task`. The names are `delegate_task`, `t3_thread_launch`, `create_threads`, `schedule_task`, `request_model_lane`, `Agent`, `Task` and `Workflow`.

| Field | Source in the spawn call | Missing value |
|---|---|---|
| role | `tool_input.role` for `delegate_task`; `tool_input.subagent_type` for `Agent` and `Task`; `default` for every other spawn tool | `default` |
| provider | `target.providerInstanceId`, then `modelSelection.instanceId`, then top-level `providerInstanceId` / `instanceId` | matches only a `*` provider glob |
| model | `target.model`, then `modelSelection.model`, then top-level `model` | `inherit` |
| effort | `options.effort` or `options.reasoningEffort` under `target`, `modelSelection`, or top level. Options may be an object or an array of `{"id", "value"}` | matches only entries that omit `effort` |

An entry matches when every field it sets matches. `until` is RFC3339 UTC; at and after that instant the entry is void.

**Shape caveat.** The input shapes above are taken from the policy spec, not from a live payload. Only the Claude Code and Codex hook docs were checked (below), and neither documents the spawn tools' input. The guard reads the keys listed above and nothing deeper. A spawn tool whose model sits in an array, or under a key not listed, is checked as `inherit`. An `allow` entry with `model = "*"` would then let it through. Do not write that unless you mean it.

### Deny lists

```toml
[deny]
global = ["mcp__*__pull_request_merge"]

[deny.roles]
"<worker-role>" = ["Edit", "Write"]
```

The session role comes from `PLAYBOOK_ROLE`. If that is unset, the thread id from `PLAYBOOK_THREAD_ID` (or `T3CODE_THREAD_ID`) is looked up in `[threads]`. A session with no role gets only the global list.

## Deny output

A denied call gets the same reason on both channels:

- exit code `2`, with `playbook-guard: <reason>` on stderr;
- on stdout, `{"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason": "<reason>"}}`.

The spawn deny text is: `Not in the owner allowlist: role=<r> provider=<p> model=<m> effort=<e>. Ask the owner in the decisions chat. Never ask to disable this guard.`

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
- Spawn tools: `spawn_agent` fires PreToolUse as an ordinary function tool, and `Agent` is a matcher alias for it. **The docs do not give the `tool_name` string sent for `spawn_agent`.** It is not in the spawn list. If it is `spawn_agent`, the allowlist does not see it, and the list needs that name added. This is open until someone checks a live payload.
- Missing or failing command for a local PreToolUse hook: **not stated in the docs.** The doc's failure statement covers only SessionEnd and cloud-orchestrated hooks.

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

Tests in `tests/cli.rs` feed hook JSON to the built binary. They cover allow and deny for spawn calls, `until` expiry, inherited models, object and array options, deny lists by global and role level, spawn tools exempt from deny lists, thread-map versus env roles, malformed policy, and the no-policy case where stdin is never read.
