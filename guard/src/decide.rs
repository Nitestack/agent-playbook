//! Hook input, spawn-request extraction and the allow/deny decision.

use crate::policy::{Policy, Timestamp};
use serde::Deserialize;
use serde_json::Value;

/// The part of the PreToolUse payload the guard reads. Other fields are ignored.
#[derive(Deserialize)]
pub struct HookInput {
    pub tool_name: String,
    #[serde(default)]
    pub tool_input: Value,
}

/// Tools that start work, matched by base name (the part after the last `__`).
/// `spawn_agent` is the name Codex serializes into hook stdin for native
/// sub-agents, so it is listed even though Claude Code never sends it.
const SPAWN_TOOLS: [&str; 9] = [
    "delegate_task",
    "t3_thread_launch",
    "create_threads",
    "schedule_task",
    "request_model_lane",
    "Agent",
    "Task",
    "Workflow",
    "spawn_agent",
];

pub enum Verdict {
    Allow,
    Deny(String),
}

pub fn decide(policy: &Policy, input: &HookInput, role: Option<&str>, now: Timestamp) -> Verdict {
    let base = base_name(&input.tool_name);
    if SPAWN_TOOLS.contains(&base) {
        // Spawn tools are never checked against the deny lists.
        return spawn_verdict(policy, base, &input.tool_input, now);
    }
    match policy.denied_by(&input.tool_name, role) {
        Some(why) => Verdict::Deny(format!(
            "Denied by tool policy: {} matched {why}.",
            input.tool_name
        )),
        None => Verdict::Allow,
    }
}

/// One spawn request: the role, provider lane, model and effort it asks for.
#[derive(Debug, PartialEq)]
struct Selection<'a> {
    role: &'a str,
    provider: Option<&'a str>,
    model: &'a str,
    effort: Option<String>,
}

/// The call is allowed only if every selection in it is allowed. The reason
/// names the first selection that is not.
fn spawn_verdict(policy: &Policy, base: &str, input: &Value, now: Timestamp) -> Verdict {
    let selections = selections(base, input);
    let count = selections.len();
    for (i, s) in selections.iter().enumerate() {
        if policy.allows(s.role, s.provider, s.model, s.effort.as_deref(), now) {
            continue;
        }
        let at = if count > 1 {
            format!(" (selection {} of {count})", i + 1)
        } else {
            String::new()
        };
        // Without a live entry there is nothing to retry with.
        let (hint, when) = match policy.alternatives(s.role, now) {
            Some(entries) => (
                format!(
                    "{entries} Retry with an entry that fits the task, under its true role. An \
                     entry whose role or provider this tool cannot set needs another spawn tool."
                ),
                " if none fits",
            ),
            None => ("The allowlist has no valid entry.".to_string(), ""),
        };
        return Verdict::Deny(format!(
            "Not in the owner allowlist{at}: role={} provider={} model={} effort={}. {} \
             Ask the owner in the decisions chat{}. Never ask to disable this guard.",
            s.role,
            s.provider.unwrap_or("(none)"),
            s.model,
            s.effort.as_deref().unwrap_or("(none)"),
            hint,
            when,
        ));
    }
    Verdict::Allow
}

/// Every selection a spawn call makes, read only from the locations the tool
/// defines. Everything else in the call is ignored: `outputSchema`,
/// `attachments`, prompts, and a `model` under any key the table does not name.
///
/// | Tool | Role | Selections |
/// |---|---|---|
/// | `delegate_task` | `role` | `target` |
/// | `t3_thread_launch` | `default` | `modelSelection` |
/// | `create_threads` | child `role`, else `default` | each `threads[]` element's `target` and `modelSelection` |
/// | `spawn_agent` | `agent_type` | top-level `model` and `reasoning_effort` |
/// | `Agent`, `Task` | `subagent_type` | top-level `model` |
/// | `request_model_lane` | `default` | top-level `providerInstanceId`, model `inherit` |
/// | `schedule_task`, `Workflow` | `default` | none, so one `inherit` |
///
/// Inside a holder object (`target`, `modelSelection`, or a `threads[]`
/// element) only its documented provider key, `model` and `options` are read.
/// A location with no selection in it is one `inherit` selection, so a spawn
/// call is never left unchecked.
fn selections<'a>(tool: &str, input: &'a Value) -> Vec<Selection<'a>> {
    match tool {
        "delegate_task" => vec![from_holder(
            role_of(tool, input),
            input.get("target"),
            "providerInstanceId",
        )],
        "t3_thread_launch" => vec![from_holder(
            "default",
            input.get("modelSelection"),
            "instanceId",
        )],
        "create_threads" => thread_selections(input),
        "spawn_agent" => vec![Selection {
            role: role_of(tool, input),
            provider: None,
            model: model_field(input),
            effort: input.get("reasoning_effort").and_then(scalar),
        }],
        "Agent" | "Task" => vec![Selection {
            role: role_of(tool, input),
            provider: None,
            model: model_field(input),
            effort: None,
        }],
        "request_model_lane" => vec![Selection {
            role: "default",
            provider: str_at(input, &["providerInstanceId"]),
            model: "inherit",
            effort: None,
        }],
        // schedule_task and Workflow document no selection field.
        _ => vec![inherit("default")],
    }
}

/// One selection per `target` and per `modelSelection` in each `threads[]`
/// element. An element with neither inherits. The element's own `role` wins
/// over the call's role, which is `default`. A call with no threads is one
/// `inherit` selection.
fn thread_selections(input: &Value) -> Vec<Selection<'_>> {
    let outer = role_of("create_threads", input);
    let mut out = Vec::new();
    let children = input.get("threads").and_then(Value::as_array);
    for child in children.into_iter().flatten() {
        let role = str_at(child, &["role"]).unwrap_or(outer);
        let before = out.len();
        if let Some(target) = child.get("target") {
            out.push(from_holder(role, Some(target), "providerInstanceId"));
        }
        if let Some(selection) = child.get("modelSelection") {
            out.push(from_holder(role, Some(selection), "instanceId"));
        }
        if out.len() == before {
            out.push(inherit(role));
        }
    }
    if out.is_empty() {
        out.push(inherit(outer));
    }
    out
}

/// One selection from a holder object: its provider under `provider_key`, its
/// `model`, and the effort in its `options`. A missing or non-object holder is
/// `inherit` with no provider.
fn from_holder<'a>(role: &'a str, holder: Option<&'a Value>, provider_key: &str) -> Selection<'a> {
    let Some(holder) = holder.filter(|h| h.is_object()) else {
        return inherit(role);
    };
    Selection {
        role,
        provider: str_at(holder, &[provider_key]),
        model: model_field(holder),
        effort: holder.get("options").and_then(option_effort),
    }
}

/// A selection that asks for the parent's model, with no provider and no effort.
fn inherit(role: &str) -> Selection<'_> {
    Selection {
        role,
        provider: None,
        model: "inherit",
        effort: None,
    }
}

/// A top-level `model` string, or `inherit` when there is none.
fn model_field(input: &Value) -> &str {
    str_at(input, &["model"]).unwrap_or("inherit")
}

fn base_name(tool: &str) -> &str {
    tool.rsplit("__").next().unwrap_or(tool)
}

/// `role` for `delegate_task`, `subagent_type` for `Agent`/`Task`, `agent_type`
/// for Codex `spawn_agent`, else `default`.
fn role_of<'a>(base: &str, input: &'a Value) -> &'a str {
    let key = match base {
        "delegate_task" => "role",
        "Agent" | "Task" => "subagent_type",
        "spawn_agent" => "agent_type",
        _ => return "default",
    };
    str_at(input, &[key]).unwrap_or("default")
}

/// Options may be an object (`{"effort": "high"}`) or an array of `{"id", "value"}`.
/// The key is `effort`, `reasoningEffort` or `thought_level` (Antigravity).
fn option_effort(options: &Value) -> Option<String> {
    const KEYS: [&str; 3] = ["effort", "reasoningEffort", "thought_level"];
    match options {
        Value::Object(map) => KEYS.iter().find_map(|k| map.get(*k).and_then(scalar)),
        Value::Array(items) => items.iter().find_map(|item| {
            let id = item.get("id")?.as_str()?;
            if KEYS.contains(&id) {
                item.get("value").and_then(scalar)
            } else {
                None
            }
        }),
        _ => None,
    }
}

fn scalar(v: &Value) -> Option<String> {
    match v {
        Value::String(s) if !s.is_empty() => Some(s.clone()),
        Value::Number(_) | Value::Bool(_) => Some(v.to_string()),
        _ => None,
    }
}

/// A non-empty string at a nested object path, or `None`.
fn str_at<'a>(v: &'a Value, path: &[&str]) -> Option<&'a str> {
    let mut cur = v;
    for key in path {
        cur = cur.get(*key)?;
    }
    cur.as_str().filter(|s| !s.is_empty())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    /// The effort of each selection a call makes, in order.
    fn efforts(tool: &str, input: &Value) -> Vec<Option<String>> {
        selections(tool, input)
            .into_iter()
            .map(|s| s.effort)
            .collect()
    }

    #[test]
    fn spawn_names_match_by_base_name() {
        for name in [
            "delegate_task",
            "mcp__t3-code__delegate_task",
            "Agent",
            "Task",
            "mcp__t3-code__create_threads",
            "spawn_agent",
        ] {
            assert!(SPAWN_TOOLS.contains(&base_name(name)), "{name}");
        }
        for name in ["Edit", "mcp__t3-code__task_status", "xdelegate_task"] {
            assert!(!SPAWN_TOOLS.contains(&base_name(name)), "{name}");
        }
    }

    #[test]
    fn effort_reads_object_and_array_options() {
        let object = json!({"target": {"options": {"reasoningEffort": "low"}}});
        let array = json!({"target": {"options": [{"id": "effort", "value": "high"}]}});
        let none = json!({"target": {"model": "m"}});
        assert_eq!(efforts("delegate_task", &object), vec![Some("low".into())]);
        assert_eq!(efforts("delegate_task", &array), vec![Some("high".into())]);
        assert_eq!(efforts("delegate_task", &none), vec![None]);
    }

    #[test]
    fn effort_reads_thought_level_options() {
        let object = json!({"target": {"options": {"thought_level": "medium"}}});
        let array = json!({"target": {"options": [{"id": "thought_level", "value": "low"}]}});
        assert_eq!(
            efforts("delegate_task", &object),
            vec![Some("medium".into())]
        );
        assert_eq!(efforts("delegate_task", &array), vec![Some("low".into())]);
    }

    #[test]
    fn options_outside_the_holder_are_not_read() {
        let input = json!({"role": "review", "model": "m", "options": {"effort": "high"}});
        assert_eq!(
            selections("delegate_task", &input),
            vec![Selection {
                role: "review",
                provider: None,
                model: "inherit",
                effort: None,
            }]
        );
    }

    #[test]
    fn effort_reads_codex_top_level_reasoning_effort() {
        let input = json!({"agent_type": "worker", "reasoning_effort": "high"});
        assert_eq!(efforts("spawn_agent", &input), vec![Some("high".into())]);
    }

    #[test]
    fn create_threads_yields_one_selection_per_child() {
        let input = json!({"threads": [
            {"target": {"providerInstanceId": "a", "model": "m1"}},
            {"title": "no selection"},
            {"role": "review", "target": {"model": "m2"}},
        ]});
        let got = selections("create_threads", &input);
        assert_eq!(got.len(), 3);
        assert_eq!((got[0].model, got[0].provider), ("m1", Some("a")));
        assert_eq!((got[1].model, got[1].role), ("inherit", "default"));
        assert_eq!((got[2].model, got[2].role), ("m2", "review"));
    }

    #[test]
    fn create_threads_child_with_both_holders_is_two_selections() {
        let input = json!({"threads": [{
            "target": {"providerInstanceId": "a", "model": "m1"},
            "modelSelection": {"instanceId": "b", "model": "m2"},
        }]});
        let got = selections("create_threads", &input);
        assert_eq!(got.len(), 2);
        assert_eq!((got[0].provider, got[1].provider), (Some("a"), Some("b")));
    }

    #[test]
    fn create_threads_without_threads_is_one_inherit() {
        let input = json!({"message": "x"});
        let got = selections("create_threads", &input);
        assert_eq!(
            got,
            vec![Selection {
                role: "default",
                provider: None,
                model: "inherit",
                effort: None,
            }]
        );
    }

    #[test]
    fn attachments_and_items_are_not_selections() {
        let input = json!({
            "message": "x",
            "modelSelection": {"instanceId": "a", "model": "m"},
            "attachments": [{"type": "file", "id": "f", "name": "n"}],
        });
        assert_eq!(selections("t3_thread_launch", &input).len(), 1);
        let items = json!({"message": "x", "items": [{"type": "text", "text": "hi"}]});
        assert_eq!(selections("spawn_agent", &items).len(), 1);
    }

    #[test]
    fn a_model_under_an_undocumented_key_is_not_a_selection() {
        let input = json!({
            "role": "review",
            "fallback": {"model": "m-z", "options": {"effort": "low"}},
            "outputSchema": {"type": "object", "properties": {"model": {"type": "string"}}},
        });
        assert_eq!(
            selections("delegate_task", &input),
            vec![Selection {
                role: "review",
                provider: None,
                model: "inherit",
                effort: None,
            }]
        );
    }

    #[test]
    fn output_schema_with_a_model_property_is_not_a_selection() {
        let input = json!({
            "modelSelection": {"instanceId": "lane", "model": "m", "options": {"effort": "high"}},
            "outputSchema": {"type": "object", "properties": {"model": {"type": "string"}}},
        });
        assert_eq!(
            selections("t3_thread_launch", &input),
            vec![Selection {
                role: "default",
                provider: Some("lane"),
                model: "m",
                effort: Some("high".into()),
            }]
        );
    }

    #[test]
    fn request_model_lane_checks_its_lane_with_inherit() {
        let input = json!({"providerInstanceId": "lane", "reason": "x", "for": "task"});
        assert_eq!(
            selections("request_model_lane", &input),
            vec![Selection {
                role: "default",
                provider: Some("lane"),
                model: "inherit",
                effort: None,
            }]
        );
    }

    #[test]
    fn schedule_task_and_workflow_are_one_inherit_even_with_a_model_key() {
        for tool in ["schedule_task", "Workflow"] {
            let input = json!({"model": "m", "prompt": "x"});
            assert_eq!(
                selections(tool, &input),
                vec![Selection {
                    role: "default",
                    provider: None,
                    model: "inherit",
                    effort: None,
                }],
                "{tool}"
            );
        }
    }

    #[test]
    fn a_call_with_no_selection_is_one_inherit() {
        let input = json!({"subagent_type": "worker", "prompt": "x"});
        let got = selections("Agent", &input);
        assert_eq!(
            got,
            vec![Selection {
                role: "worker",
                provider: None,
                model: "inherit",
                effort: None,
            }]
        );
    }
}
