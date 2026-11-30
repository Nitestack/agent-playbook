//! `playbook-guard`: a PreToolUse hook for agent hosts.
//!
//! Reads the hook JSON on stdin. Denies spawn calls that are not in the owner
//! allowlist, and tool calls that match a deny list for the session's role.
//! With no policy file it exits 0 before reading stdin. A malformed policy or
//! unreadable input is a deny (fail closed).

#![forbid(unsafe_code)]

mod decide;
mod policy;

use decide::{decide, HookInput, Verdict};
use policy::{Policy, Timestamp};
use std::io::Read;
use std::path::PathBuf;
use std::process::ExitCode;
use std::time::{SystemTime, UNIX_EPOCH};

fn main() -> ExitCode {
    let Some(path) = policy_path() else {
        return ExitCode::SUCCESS;
    };
    let text = match std::fs::read_to_string(&path) {
        Ok(text) => text,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return ExitCode::SUCCESS,
        Err(e) => {
            return deny(&format!(
                "Cannot read the policy file {}: {e}. Tool calls are denied until it can be read.",
                path.display()
            ))
        }
    };
    let policy = match Policy::parse(&text) {
        Ok(policy) => policy,
        Err(e) => {
            return deny(&format!(
                "The policy file {} is malformed: {e}. Tool calls are denied until it is fixed.",
                path.display()
            ))
        }
    };

    let mut raw = String::new();
    if std::io::stdin().read_to_string(&mut raw).is_err() {
        return deny("Could not read the hook input from stdin.");
    }
    let input: HookInput = match serde_json::from_str(&raw) {
        Ok(input) => input,
        Err(e) => return deny(&format!("Could not parse the hook input: {e}.")),
    };
    let Ok(since_epoch) = SystemTime::now().duration_since(UNIX_EPOCH) else {
        return deny("The system clock is before 1970, so allowlist expiry cannot be checked.");
    };
    let now = Timestamp {
        secs: since_epoch.as_secs() as i64,
        nanos: since_epoch.subsec_nanos(),
    };

    let role_env = env_nonempty("PLAYBOOK_ROLE");
    let thread_id = env_nonempty("PLAYBOOK_THREAD_ID").or_else(|| env_nonempty("T3CODE_THREAD_ID"));
    let role = policy.session_role(role_env, thread_id);

    match decide(&policy, &input, role.as_deref(), now) {
        Verdict::Allow => ExitCode::SUCCESS,
        Verdict::Deny(reason) => deny(&reason),
    }
}

/// `PLAYBOOK_POLICY`, else `~/.config/agent-playbook/policy.toml`.
fn policy_path() -> Option<PathBuf> {
    if let Some(path) = env_nonempty("PLAYBOOK_POLICY") {
        return Some(PathBuf::from(path));
    }
    let home = env_nonempty("HOME")?;
    Some(PathBuf::from(home).join(".config/agent-playbook/policy.toml"))
}

fn env_nonempty(name: &str) -> Option<String> {
    std::env::var(name).ok().filter(|v| !v.is_empty())
}

/// Denies the tool call. The reason goes to stderr (exit 2) and as the
/// `permissionDecisionReason` in the JSON on stdout, so either host path shows it.
fn deny(reason: &str) -> ExitCode {
    eprintln!("playbook-guard: {reason}");
    let out = serde_json::json!({
        "hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "permissionDecision": "deny",
            "permissionDecisionReason": reason,
        }
    });
    println!("{out}");
    ExitCode::from(2)
}
