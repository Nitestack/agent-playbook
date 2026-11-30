//! Hook input, spawn-request extraction and the allow/deny decision.

use crate::policy::Policy;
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
const SPAWN_TOOLS: [&str; 8] = [
    "delegate_task",
    "t3_thread_launch",
    "create_threads",
    "schedule_task",
    "request_model_lane",
    "Agent",
    "Task",
    "Workflow",
];

pub enum Verdict {
    Allow,
    Deny(String),
}

pub fn decide(policy: &Policy, input: &HookInput, role: Option<&str>, now: i64) -> Verdict {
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

fn spawn_verdict(policy: &Policy, base: &str, input: &Value, now: i64) -> Verdict {
    let role = role_of(base, input);
    let provider = provider_of(input);
    let model = model_of(input);
    let effort = effort_of(input);
    if policy.allows(role, provider, model, effort.as_deref(), now) {
        return Verdict::Allow;
    }
    Verdict::Deny(format!(
        "Not in the owner allowlist: role={role} provider={} model={model} effort={}. \
         Ask the owner in the decisions chat. Never ask to disable this guard.",
        provider.unwrap_or("(none)"),
        effort.as_deref().unwrap_or("(none)"),
    ))
}

fn base_name(tool: &str) -> &str {
    tool.rsplit("__").next().unwrap_or(tool)
}

/// `role` for `delegate_task`, `subagent_type` for `Agent`/`Task`, else `default`.
fn role_of<'a>(base: &str, input: &'a Value) -> &'a str {
    let key = match base {
        "delegate_task" => "role",
        "Agent" | "Task" => "subagent_type",
        _ => return "default",
    };
    str_at(input, &[key]).unwrap_or("default")
}

/// `target.providerInstanceId`, then `modelSelection.instanceId`, then top-level keys.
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

/// Effort from `target.options`, `modelSelection.options`, then top-level `options`.
fn effort_of(input: &Value) -> Option<String> {
    ["target", "modelSelection"]
        .iter()
        .filter_map(|key| input.get(*key)?.get("options"))
        .chain(input.get("options"))
        .find_map(option_effort)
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
}
