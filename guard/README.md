# playbook-guard

A PreToolUse hook for agent hosts. It reads the hook JSON on stdin and does two things:

1. **Spawn allowlist.** A call to a spawn tool must match an entry in the owner's policy on role, provider, model and effort. Anything not listed is denied.
2. **Tool deny lists.** Tool-name globs, global and per role. Spawn tools are never denied by these lists.

It does not parse shell commands, screen Bash arguments, or count concurrency. See [ADR 0002](../docs/adr/0002-simplified-guard.md).

## Install

To install the guard and register its hooks declaratively, use the [Home Manager module](../README.md#home-manager).

Nix (needs flakes):

```sh
nix profile install .#playbook-guard
```

Cargo (needs a Rust toolchain):

```sh
cargo install --path guard
```

Either puts `playbook-guard` on `PATH`. There is no release download yet.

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
| role | `role` for `delegate_task`; `subagent_type` for `Agent` and `Task`; `agent_type` for `spawn_agent`; a `create_threads` child's own `role` when it has one; `default` for every other spawn tool | `default` |
| provider | `target.providerInstanceId` (`delegate_task`); `modelSelection.instanceId` (`t3_thread_launch`); the same two keys on each `create_threads` child; top-level `providerInstanceId` (`request_model_lane`). The other spawn tools have no provider field | matches only a `*` provider glob |
| model | `target.model` or `modelSelection.model`; top-level `model` for `spawn_agent`, `Agent` and `Task` | `inherit` |
| effort | `options` inside `target` or `modelSelection`, as an object or an array of `{"id", "value"}`, under the key `effort`, `reasoningEffort` or `thought_level`; top-level `reasoning_effort` (`spawn_agent`) | matches only entries that omit `effort` |

**Where each tool keeps its selections.** The guard reads a spawn call only at the locations its tool defines. It does not walk the whole call.

| Tool | Role | Selections read |
|---|---|---|
| `delegate_task` | `role` | `target` |
| `t3_thread_launch` | `default` | `modelSelection` |
| `create_threads` | the child's `role`, else `default` | each `threads[]` element's `target` and `modelSelection` |
| `spawn_agent` | `agent_type` | top-level `model` and `reasoning_effort` |
| `Agent`, `Task` | `subagent_type` | top-level `model` |
| `request_model_lane` | `default` | top-level `providerInstanceId`, model `inherit` |
| `schedule_task`, `Workflow` | `default` | none, so one `inherit` selection |

Nothing else is read. `outputSchema`, `attachments`, `items`, prompts, and a `model` under any other key are ignored. A `model` property inside an output schema does not create a selection.

An entry matches when its role, provider, model, and effort constraints all match. `until` is RFC3339 UTC with optional fractional seconds, kept to nanoseconds; at and after that instant the entry is void.

An `[[allow]]` entry can set `class` to `"standard"` or `"hard"`; the orchestrator reads it to choose the implementer for hard tickets, but the guard ignores it for matching. Upgrade the guard before adding `class`: older versions reject it as an unknown key and deny every tool call.

**Every selection counts.** One spawn call can ask for several selections, so the guard checks each and denies the call if any one fails:

- `delegate_task`, `t3_thread_launch` and `spawn_agent` each make one selection from their location.
- `create_threads` makes one selection for each `target` and each `modelSelection` that a `threads[]` element holds. An element with neither inherits, so it is still one selection.
- `request_model_lane` makes one selection: its `providerInstanceId`, with model `inherit`.
- `schedule_task` and `Workflow` make one `inherit` selection with role `default`, since neither documents a model field.
- A location with no selection in it is one `inherit` selection, so `Agent` with only `subagent_type` is checked as `inherit`.

A deny names the first failing selection, and says `(selection i of n)` when the call has more than one.

**Shape sources.** The locations and keys come from the T3 tool schemas (`delegate_task`, `t3_thread_launch`, `create_threads`, `request_model_lane`, `schedule_task`, checked 2026-11-30) and from Codex source at commit `b2d7473` (see [Codex spawn source](#codex-spawn-source)). `create_threads` has no documented per-child `role`, so a child's `role` is read only when present. The Claude `Agent` input is not checked against a schema. A spawn tool that keeps its model under a key the table does not name is checked as `inherit`. An `allow` entry with `model = "*"` would then let it through. Do not write that unless you mean it.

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

The spawn deny text is: `Not in the owner allowlist: role=<r> provider=<p> model=<m> effort=<e>. Allowed for this role: <entries>. Retry with an entry that fits the task, under its true role. An entry whose role or provider this tool cannot set needs another spawn tool. Ask the owner in the decisions chat if none fits. Never ask to disable this guard.`

It lists the unexpired `[[allow]]` entries for the role, so that an agent can correct a wrong role or a missing effort by itself. When none covers the role, it says `No entry covers this role. Allowed: <all entries>.` When there is no unexpired entry at all, it says `The allowlist has no valid entry.` and leaves out the retry. `effort=any` marks an entry without `effort`, and `(for <class> tickets)` comes from `class`. The list never changes a decision. When the call has several selections, `(selection i of n)` follows `allowlist` and names the first failing one.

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
- **Other agent tools.** Only `spawn_agent` starts a new agent. `send_input`, `send_message`, `followup_task`, `wait_agent`, `list_agents`, `close_agent` and `interrupt_agent` act on agents that already exist. `resume_agent` is not a new spawn request, and the guard does not check it. Its input is only the agent `id` ([handler](https://github.com/openai/codex/blob/b2d7473520b77938d7bd306afb19f39a197075c1/codex-rs/core/src/tools/handlers/multi_agents/resume_agent.rs)). It runs with the configuration that `build_agent_resume_config(&turn)` builds from the calling turn. This README does not claim that a resumed agent keeps its original model. None of these tools is in the spawn list.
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

Tests in `tests/cli.rs` feed hook JSON to the built binary. They cover allow and deny for spawn calls, including Codex `spawn_agent` and its missing provider, `until` expiry, inherited models, object and array options, batch `create_threads` (every child checked, each child's own role, and a mixed batch denied), `t3_thread_launch` `modelSelection`, `request_model_lane`, a `model` under an undocumented key and an `outputSchema` with a `model` property (neither is a selection), attachments that are not selections, an empty allowlist denying native spawns, deny lists by global and role level, spawn tools exempt from deny lists, thread-map versus env roles, malformed policy, and the no-policy case where stdin is never read. Unit tests in `src/` cover the per-tool selection table and nanosecond `until` expiry.
