//! Integration tests: feed hook JSON to the real `playbook-guard` binary.

use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::{Duration, Instant};

const POLICY: &str = r#"
[[allow]]
role = "review"
provider = "rev-lane"
model = "model-a"
effort = ["high"]

[[allow]]
role = "worker-*"
model = "inherit"

[[allow]]
role = "research"
model = "model-b"
until = "2020-01-01T00:00:00Z"

[[allow]]
role = "future"
model = "model-c"
until = "2999-01-01T00:00:00Z"

[deny]
global = ["mcp__*__pull_request_merge", "*delegate_task"]

[deny.roles]
worker-a = ["Edit", "Write"]

[threads]
"thread-1" = "worker-a"
"#;

/// Scratch directory unique to this process and call. Holds the policy file.
fn scratch_dir() -> PathBuf {
    static COUNTER: AtomicUsize = AtomicUsize::new(0);
    let n = COUNTER.fetch_add(1, Ordering::SeqCst);
    let dir = std::env::temp_dir().join(format!("playbook-guard-test-{}-{n}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

fn guard(policy_path: &Path) -> Command {
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_playbook-guard"));
    cmd.env("PLAYBOOK_POLICY", policy_path)
        .env("HOME", policy_path.parent().unwrap())
        .env_remove("PLAYBOOK_ROLE")
        .env_remove("PLAYBOOK_THREAD_ID")
        .env_remove("T3CODE_THREAD_ID");
    cmd
}

struct Output {
    code: i32,
    stdout: String,
    stderr: String,
}

/// Runs the guard with `policy` (or no policy file) and `env`, feeding `stdin`.
fn run(policy: Option<&str>, env: &[(&str, &str)], stdin: &str) -> Output {
    let dir = scratch_dir();
    let path = dir.join("policy.toml");
    if let Some(text) = policy {
        std::fs::write(&path, text).unwrap();
    }
    let mut cmd = guard(&path);
    cmd.envs(env.iter().copied())
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    let mut child = cmd.spawn().unwrap();
    // Dropping the handle after writing closes stdin, so the guard sees EOF.
    child.stdin.take().unwrap().write_all(stdin.as_bytes()).ok();
    let out = child.wait_with_output().unwrap();
    std::fs::remove_dir_all(&dir).ok();
    Output {
        code: out.status.code().unwrap(),
        stdout: String::from_utf8_lossy(&out.stdout).into_owned(),
        stderr: String::from_utf8_lossy(&out.stderr).into_owned(),
    }
}

fn spawn(tool: &str, tool_input: &str) -> String {
    format!(r#"{{"hook_event_name":"PreToolUse","tool_name":"{tool}","tool_input":{tool_input}}}"#)
}

enum Want {
    Allow,
    /// Denied, and the reason contains this text.
    Deny(&'static str),
}

/// One table row: name, session env, hook JSON, expected outcome.
type Case = (
    &'static str,
    &'static [(&'static str, &'static str)],
    String,
    Want,
);

#[test]
fn decisions_table() {
    let delegate = "mcp__t3-code__delegate_task";
    let cases: Vec<Case> = vec![
        (
            "allow: object options with effort",
            &[],
            spawn(
                delegate,
                r#"{"role":"review","target":{"providerInstanceId":"rev-lane","model":"model-a","options":{"effort":"high"}}}"#,
            ),
            Want::Allow,
        ),
        (
            "allow: options as array of id/value",
            &[],
            spawn(
                delegate,
                r#"{"role":"review","target":{"providerInstanceId":"rev-lane","model":"model-a","options":[{"id":"effort","value":"high"}]}}"#,
            ),
            Want::Allow,
        ),
        (
            "allow: reasoningEffort key in object options",
            &[],
            spawn(
                delegate,
                r#"{"role":"review","target":{"providerInstanceId":"rev-lane","model":"model-a","options":{"reasoningEffort":"high"}}}"#,
            ),
            Want::Allow,
        ),
        (
            "deny: effort not in list",
            &[],
            spawn(
                delegate,
                r#"{"role":"review","target":{"providerInstanceId":"rev-lane","model":"model-a","options":{"effort":"low"}}}"#,
            ),
            Want::Deny("effort=low"),
        ),
        (
            "deny: wrong model",
            &[],
            spawn(
                delegate,
                r#"{"role":"review","target":{"providerInstanceId":"rev-lane","model":"model-z","options":{"effort":"high"}}}"#,
            ),
            Want::Deny("model=model-z"),
        ),
        (
            "deny: wrong provider lane",
            &[],
            spawn(
                delegate,
                r#"{"role":"review","target":{"providerInstanceId":"other-lane","model":"model-a","options":{"effort":"high"}}}"#,
            ),
            Want::Deny("provider=other-lane"),
        ),
        (
            "deny: no effort where the entry requires one",
            &[],
            spawn(
                delegate,
                r#"{"role":"review","target":{"providerInstanceId":"rev-lane","model":"model-a"}}"#,
            ),
            Want::Deny("effort=(none)"),
        ),
        (
            "deny: entry expired by until",
            &[],
            spawn(
                delegate,
                r#"{"role":"research","target":{"model":"model-b"}}"#,
            ),
            Want::Deny("role=research"),
        ),
        (
            "allow: entry not yet expired",
            &[],
            spawn(
                delegate,
                r#"{"role":"future","target":{"model":"model-c"}}"#,
            ),
            Want::Allow,
        ),
        (
            "allow: missing model is inherit",
            &[],
            spawn(delegate, r#"{"role":"worker-b"}"#),
            Want::Allow,
        ),
        (
            "deny: explicit model where only inherit is allowed",
            &[],
            spawn(
                delegate,
                r#"{"role":"worker-b","target":{"model":"model-a"}}"#,
            ),
            Want::Deny("model=model-a"),
        ),
        (
            "deny: missing role is checked as default",
            &[],
            spawn(delegate, r#"{"target":{"model":"model-a"}}"#),
            Want::Deny("role=default"),
        ),
        (
            "allow: Agent subagent_type with inherited model",
            &[],
            spawn("Agent", r#"{"subagent_type":"worker-c","prompt":"x"}"#),
            Want::Allow,
        ),
        (
            "deny: Agent with no subagent_type is default",
            &[],
            spawn("Agent", r#"{"prompt":"x"}"#),
            Want::Deny("role=default"),
        ),
        (
            "deny: legacy Task with a model no entry allows",
            &[],
            spawn("Task", r#"{"subagent_type":"research","model":"model-b"}"#),
            Want::Deny("model=model-b"),
        ),
        (
            "deny: Workflow falls back to default role",
            &[],
            spawn("Workflow", r#"{"name":"x"}"#),
            Want::Deny("role=default"),
        ),
        (
            "deny: t3_thread_launch ignores input role, so it is checked as default",
            &[],
            spawn(
                "t3_thread_launch",
                r#"{"role":"worker-d","modelSelection":{"instanceId":"any","model":"inherit"}}"#,
            ),
            Want::Deny("role=default"),
        ),
        (
            "deny: bare spawn name, modelSelection explicit model",
            &[],
            spawn(
                "t3_thread_launch",
                r#"{"modelSelection":{"instanceId":"any","model":"m"}}"#,
            ),
            Want::Deny("model=m"),
        ),
        (
            "allow: spawn tool matching a deny glob is not denied",
            &[],
            spawn(
                delegate,
                r#"{"role":"review","target":{"providerInstanceId":"rev-lane","model":"model-a","options":{"effort":"high"}}}"#,
            ),
            Want::Allow,
        ),
        (
            "deny: global deny of a plain tool",
            &[],
            spawn("mcp__t3-code__pull_request_merge", r#"{"number":1}"#),
            Want::Deny("global pattern"),
        ),
        (
            "allow: plain tool with no deny match and no role",
            &[],
            spawn("Edit", r#"{"file_path":"x"}"#),
            Want::Allow,
        ),
        (
            "deny: role deny via PLAYBOOK_ROLE",
            &[("PLAYBOOK_ROLE", "worker-a")],
            spawn("Edit", r#"{"file_path":"x"}"#),
            Want::Deny("role worker-a"),
        ),
        (
            "deny: role deny via thread map and PLAYBOOK_THREAD_ID",
            &[("PLAYBOOK_THREAD_ID", "thread-1")],
            spawn("Write", r#"{"file_path":"x"}"#),
            Want::Deny("role worker-a"),
        ),
        (
            "deny: role deny via thread map and T3CODE_THREAD_ID",
            &[("T3CODE_THREAD_ID", "thread-1")],
            spawn("Edit", r#"{"file_path":"x"}"#),
            Want::Deny("role worker-a"),
        ),
        (
            "allow: PLAYBOOK_ROLE overrides the thread map",
            &[
                ("PLAYBOOK_ROLE", "other"),
                ("PLAYBOOK_THREAD_ID", "thread-1"),
            ],
            spawn("Edit", r#"{"file_path":"x"}"#),
            Want::Allow,
        ),
        (
            "allow: unmapped thread has no role, so only global deny applies",
            &[("PLAYBOOK_THREAD_ID", "thread-9")],
            spawn("Edit", r#"{"file_path":"x"}"#),
            Want::Allow,
        ),
        (
            "deny: unparseable hook input",
            &[],
            "not json".to_string(),
            Want::Deny("Could not parse the hook input"),
        ),
        (
            "deny: missing tool_name",
            &[],
            r#"{"tool_input":{}}"#.to_string(),
            Want::Deny("Could not parse the hook input"),
        ),
    ];

    for (name, env, stdin, want) in cases {
        let out = run(Some(POLICY), env, &stdin);
        match want {
            Want::Allow => {
                assert_eq!(out.code, 0, "{name}: stderr={}", out.stderr);
                assert!(
                    out.stdout.is_empty(),
                    "{name}: unexpected stdout {}",
                    out.stdout
                );
            }
            Want::Deny(text) => {
                assert_eq!(
                    out.code, 2,
                    "{name}: stdout={} stderr={}",
                    out.stdout, out.stderr
                );
                assert!(out.stderr.contains(text), "{name}: stderr={}", out.stderr);
                assert!(
                    out.stdout.contains(r#""permissionDecision":"deny""#),
                    "{name}: stdout={}",
                    out.stdout
                );
                assert!(
                    out.stdout.contains(text),
                    "{name}: reason missing from stdout"
                );
            }
        }
    }
}

#[test]
fn malformed_policy_denies_every_call() {
    let bad_policies = [
        ("syntax error", "[[allow]\nmodel ="),
        ("unknown key", "[[allow]]\nmodle = \"x\"\n"),
        (
            "bad until",
            "[[allow]]\nmodel = \"x\"\nuntil = \"2030-02-31T00:00:00Z\"\n",
        ),
        (
            "offset not UTC",
            "[[allow]]\nmodel = \"x\"\nuntil = \"2030-01-01T00:00:00+02:00\"\n",
        ),
        ("missing model", "[[allow]]\nrole = \"review\"\n"),
    ];
    for (name, policy) in bad_policies {
        let out = run(Some(policy), &[], &spawn("Read", r#"{"file_path":"x"}"#));
        assert_eq!(out.code, 2, "{name}");
        assert!(
            out.stderr.contains("malformed"),
            "{name}: stderr={}",
            out.stderr
        );
        assert!(
            out.stdout.contains(r#""permissionDecision":"deny""#),
            "{name}"
        );
    }
}

#[test]
fn no_policy_file_exits_zero_without_reading_stdin() {
    let dir = scratch_dir();
    let path = dir.join("absent.toml");
    let mut child = guard(&path)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    // Keep stdin open and send nothing. A guard that read stdin would block here.
    let _stdin = child.stdin.take().unwrap();
    let start = Instant::now();
    let status = loop {
        if let Some(status) = child.try_wait().unwrap() {
            break status;
        }
        if start.elapsed() > Duration::from_secs(10) {
            child.kill().ok();
            panic!("guard waited on stdin although no policy file exists");
        }
        std::thread::sleep(Duration::from_millis(20));
    };
    assert_eq!(status.code(), Some(0));
    std::fs::remove_dir_all(&dir).ok();
}
