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

/// Keys that make a JSON object one spawn selection.
const SELECTION_KEYS: [&str; 8] = [
    "target",
    "modelSelection",
    "model",
    "options",
    "providerInstanceId",
    "instanceId",
    "reasoning_effort",
    "reasoningEffort",
];

/// Keys whose content belongs to the selection object that holds them.
/// They are read by `selection_of` and never walked as separate selections.
const CONSUMED_KEYS: [&str; 3] = ["target", "modelSelection", "options"];

/// Array keys whose object elements are spawned children even when they carry
/// no selection key. Such a child inherits the outer selection.
const CHILD_KEYS: [&str; 1] = ["threads"];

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
        return Verdict::Deny(format!(
            "Not in the owner allowlist{at}: role={} provider={} model={} effort={}. \
             Ask the owner in the decisions chat. Never ask to disable this guard.",
            s.role,
            s.provider.unwrap_or("(none)"),
            s.model,
            s.effort.as_deref().unwrap_or("(none)"),
        ));
    }
    Verdict::Allow
}

/// Every selection a spawn call makes.
///
/// - The outer call is one selection when it carries selection keys itself.
/// - Each nested object that carries selection keys is one selection, at any depth.
/// - Each element of a `CHILD_KEYS` array is one selection, even with no keys
///   (it inherits). Other array elements count only when they carry keys, so
///   attachments and user items do not add selections.
/// - A call with no selection anywhere is one `inherit` selection.
///
/// A child's `role` wins over the role of the call that contains it.
fn selections<'a>(tool: &str, input: &'a Value) -> Vec<Selection<'a>> {
    let role = role_of(tool, input);
    let mut out = Vec::new();
    if is_holder(input) {
        out.push(selection_of(input, role));
    }
    collect_children(input, role, &mut out);
    if out.is_empty() {
        out.push(selection_of(input, role));
    }
    out
}

fn collect_children<'a>(node: &'a Value, role: &'a str, out: &mut Vec<Selection<'a>>) {
    let Some(map) = node.as_object() else {
        return;
    };
    for (key, value) in map {
        if !CONSUMED_KEYS.contains(&key.as_str()) {
            visit(key, value, role, out);
        }
    }
}

fn visit<'a>(key: &str, value: &'a Value, role: &'a str, out: &mut Vec<Selection<'a>>) {
    match value {
        Value::Object(_) => {
            let own_role = str_at(value, &["role"]).unwrap_or(role);
            if is_holder(value) {
                out.push(selection_of(value, own_role));
            }
            collect_children(value, own_role, out);
        }
        Value::Array(items) => {
            for item in items {
                if item.is_object() && CHILD_KEYS.contains(&key) && !is_holder(item) {
                    let own_role = str_at(item, &["role"]).unwrap_or(role);
                    out.push(selection_of(item, own_role));
                }
                visit(key, item, role, out);
            }
        }
        _ => {}
    }
}

fn is_holder(v: &Value) -> bool {
    v.as_object()
        .is_some_and(|map| SELECTION_KEYS.iter().any(|k| map.contains_key(*k)))
}

fn selection_of<'a>(v: &'a Value, role: &'a str) -> Selection<'a> {
    Selection {
        role,
        provider: provider_of(v),
        model: model_of(v),
        effort: effort_of(v),
    }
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

/// `target.providerInstanceId`, then `modelSelection.instanceId`, then top-level keys.
/// Codex `spawn_agent` has no provider field, so its provider is `None`.
fn provider_of(input: &Value) -> Option<&str> {
    str_at(input, &["target", "providerInstanceId"])
        .or_else(|| str_at(input, &["modelSelection", "instanceId"]))
        .or_else(|| str_at(input, &["providerInstanceId"]))
        .or_else(|| str_at(input, &["instanceId"]))
}

/// `target.model`, then `modelSelection.model`, then top-level `model`. Missing means inherit.
fn model_of(input: &Value) -> &str {
    str_at(input, &["target", "model"])
        .or_else(|| str_at(input, &["modelSelection", "model"]))
        .or_else(|| str_at(input, &["model"]))
        .unwrap_or("inherit")
}

/// Effort from `target.options`, `modelSelection.options`, top-level `options`,
/// then top-level `reasoning_effort` (Codex `spawn_agent`).
fn effort_of(input: &Value) -> Option<String> {
    ["target", "modelSelection"]
        .iter()
        .filter_map(|key| input.get(*key)?.get("options"))
        .chain(input.get("options"))
        .find_map(option_effort)
        .or_else(|| {
            ["reasoning_effort", "reasoningEffort"]
                .iter()
                .find_map(|k| input.get(*k).and_then(scalar))
        })
}

/// Options may be an object (`{"effort": "high"}`) or an array of `{"id", "value"}`.
fn option_effort(options: &Value) -> Option<String> {
    const KEYS: [&str; 2] = ["effort", "reasoningEffort"];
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
        assert_eq!(effort_of(&object).as_deref(), Some("low"));
        assert_eq!(effort_of(&array).as_deref(), Some("high"));
        assert_eq!(effort_of(&none), None);
    }

    #[test]
    fn effort_reads_codex_top_level_reasoning_effort() {
        let input = json!({"agent_type": "worker", "reasoning_effort": "high"});
        assert_eq!(effort_of(&input).as_deref(), Some("high"));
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
