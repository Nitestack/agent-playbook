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
            "allow: thought_level key in array options",
            &[],
            spawn(
                delegate,
                r#"{"role":"review","target":{"providerInstanceId":"rev-lane","model":"model-a","options":[{"id":"thought_level","value":"high"}]}}"#,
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
        (
            "allow: Codex spawn_agent with agent_type and inherited model",
            &[],
            spawn(
                "spawn_agent",
                r#"{"message":"x","task_name":"t","agent_type":"worker-c"}"#,
            ),
            Want::Allow,
        ),
        (
            "allow: Codex spawn_agent with explicit inherit model and any effort",
            &[],
            spawn(
                "spawn_agent",
                r#"{"message":"x","task_name":"t","agent_type":"worker-c","model":"inherit","reasoning_effort":"low"}"#,
            ),
            Want::Allow,
        ),
        (
            "deny: Codex spawn_agent with a model no entry allows",
            &[],
            spawn(
                "spawn_agent",
                r#"{"message":"x","task_name":"t","agent_type":"worker-c","model":"model-z"}"#,
            ),
            Want::Deny("model=model-z"),
        ),
        (
            "deny: Codex spawn_agent has no provider field, so a lane entry never matches",
            &[],
            spawn(
                "spawn_agent",
                r#"{"message":"x","task_name":"t","agent_type":"review","model":"model-a","reasoning_effort":"high"}"#,
            ),
            Want::Deny("provider=(none)"),
        ),
        (
            "deny: Codex spawn_agent with no agent_type is default",
            &[],
            spawn("spawn_agent", r#"{"message":"x","task_name":"t"}"#),
            Want::Deny("role=default"),
        ),
        (
            "deny: spawn_agent under the MCP-style name is also a spawn",
            &[],
            spawn(
                "mcp__codex__spawn_agent",
                r#"{"message":"x","task_name":"t","model":"model-z"}"#,
            ),
            Want::Deny("model=model-z"),
        ),
    ];

    run_cases(POLICY, cases);
}

fn run_cases(policy: &str, cases: Vec<Case>) {
    for (name, env, stdin, want) in cases {
        let out = run(Some(policy), env, &stdin);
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
fn allow_class_does_not_change_spawn_matching() {
    let marked = r#"
[[allow]]
role = "implementation"
model = "model-a"
class = "standard"

[[allow]]
role = "implementation"
model = "model-b"
class = "hard"

[[allow]]
role = "implementation"
model = "model-c"
class = "hard"
until = "1970-01-01T00:00:00Z"
"#;
    let unmarked = marked
        .replace("class = \"standard\"\n", "")
        .replace("class = \"hard\"\n", "");
    for policy in [marked, &unmarked] {
        let cases = [
            ("model-a", Want::Allow),
            ("model-b", Want::Allow),
            ("model-c", Want::Deny("Not in the owner allowlist")),
            ("model-z", Want::Deny("Not in the owner allowlist")),
        ];
        run_cases(
            policy,
            cases
                .into_iter()
                .map(|(model, want)| {
                    let input =
                        format!(r#"{{"role":"implementation","target":{{"model":"{model}"}}}}"#);
                    (model, &[][..], spawn("delegate_task", &input), want)
                })
                .collect(),
        );
    }
}

#[test]
fn invalid_allow_class_denies_with_entry_number() {
    let input = spawn("delegate_task", r#"{"target":{"model":"model-a"}}"#);
    for (value, expected) in [
        (r#""Hard""#, "expected \"standard\" or \"hard\""),
        (r#""expert""#, "expected \"standard\" or \"hard\""),
        ("1", "expected a string"),
        (r#"["hard"]"#, "expected a string"),
    ] {
        let policy = format!(
            "[[allow]]\nmodel = \"model-a\"\n\n[[allow]]\nmodel = \"model-b\"\nclass = {value}\n"
        );
        let out = run(Some(&policy), &[], &input);
        assert_eq!(out.code, 2, "class = {value}: stderr={}", out.stderr);
        for reason in ["malformed", "allow entry 2:", "class", expected] {
            assert!(
                out.stderr.contains(reason),
                "class = {value}: missing {reason:?} in {}",
                out.stderr
            );
        }
        assert!(out.stdout.contains(r#""permissionDecision":"deny""#));
        assert!(out.stdout.contains("allow entry 2:"));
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

/// Policy for batch and nested-selection cases. Only the listed selections are allowed.
const BATCH_POLICY: &str = r#"
[[allow]]
role = "default"
provider = "rev-lane"
model = "model-a"
effort = ["high"]

[[allow]]
role = "review"
provider = "rev-lane"
model = "model-b"
"#;

const OK_CHILD: &str = r#"{"title":"a","prompt":"x","target":{"providerInstanceId":"rev-lane","model":"model-a","options":{"effort":"high"}}}"#;
const BAD_MODEL_CHILD: &str = r#"{"title":"b","prompt":"y","target":{"providerInstanceId":"rev-lane","model":"model-z","options":{"effort":"high"}}}"#;
const BAD_EFFORT_CHILD: &str = r#"{"title":"c","prompt":"z","target":{"providerInstanceId":"rev-lane","model":"model-a","options":{"effort":"low"}}}"#;
const NO_TARGET_CHILD: &str = r#"{"title":"d","prompt":"w"}"#;
const REVIEW_CHILD_OK: &str = r#"{"role":"review","title":"e","prompt":"v","target":{"providerInstanceId":"rev-lane","model":"model-b"}}"#;
const REVIEW_CHILD_WRONG_MODEL: &str = r#"{"role":"review","title":"f","prompt":"u","target":{"providerInstanceId":"rev-lane","model":"model-a","options":{"effort":"high"}}}"#;

fn create_threads(children: &[&str]) -> String {
    format!(r#"{{"threads":[{}]}}"#, children.join(","))
}

#[test]
fn batch_and_location_table() {
    let create = "mcp__t3-code__create_threads";
    let delegate = "mcp__t3-code__delegate_task";
    let launch = "mcp__t3-code__t3_thread_launch";
    let cases: Vec<Case> = vec![
        (
            "create_threads: every child allowed",
            &[],
            spawn(create, &create_threads(&[OK_CHILD, OK_CHILD])),
            Want::Allow,
        ),
        (
            "create_threads: child roles are checked per child",
            &[],
            spawn(create, &create_threads(&[OK_CHILD, REVIEW_CHILD_OK])),
            Want::Allow,
        ),
        (
            "create_threads: one unlisted model denies the whole batch",
            &[],
            spawn(create, &create_threads(&[OK_CHILD, BAD_MODEL_CHILD])),
            Want::Deny("model=model-z"),
        ),
        (
            "create_threads: unlisted child first also denies, and names its position",
            &[],
            spawn(create, &create_threads(&[BAD_MODEL_CHILD, OK_CHILD])),
            Want::Deny("selection 1 of 2"),
        ),
        (
            "create_threads: one child with the wrong effort denies",
            &[],
            spawn(create, &create_threads(&[OK_CHILD, BAD_EFFORT_CHILD])),
            Want::Deny("effort=low"),
        ),
        (
            "create_threads: a child with no target inherits, and inherit is not allowed",
            &[],
            spawn(create, &create_threads(&[OK_CHILD, NO_TARGET_CHILD])),
            Want::Deny("model=inherit"),
        ),
        (
            "create_threads: a child's own role is checked, not the outer default",
            &[],
            spawn(create, &create_threads(&[REVIEW_CHILD_WRONG_MODEL])),
            Want::Deny("role=review"),
        ),
        (
            "t3_thread_launch: allowed modelSelection",
            &[],
            spawn(
                launch,
                r#"{"message":"x","modelSelection":{"instanceId":"rev-lane","model":"model-a","options":{"effort":"high"}}}"#,
            ),
            Want::Allow,
        ),
        (
            "t3_thread_launch: unlisted modelSelection model",
            &[],
            spawn(
                launch,
                r#"{"message":"x","modelSelection":{"instanceId":"rev-lane","model":"model-z","options":{"effort":"high"}}}"#,
            ),
            Want::Deny("model=model-z"),
        ),
        (
            "t3_thread_launch: modelSelection without the required effort",
            &[],
            spawn(
                launch,
                r#"{"message":"x","modelSelection":{"instanceId":"rev-lane","model":"model-a"}}"#,
            ),
            Want::Deny("effort=(none)"),
        ),
        (
            "allow: t3_thread_launch attachments are not selections",
            &[],
            spawn(
                launch,
                r#"{"message":"x","modelSelection":{"instanceId":"rev-lane","model":"model-a","options":{"effort":"high"}},"attachments":[{"type":"file","id":"f1","name":"n.txt","mimeType":"text/plain","sizeBytes":1}]}"#,
            ),
            Want::Allow,
        ),
        (
            "allow: a model under an undocumented key is not a selection",
            &[],
            spawn(
                "delegate_task",
                r#"{"role":"default","target":{"providerInstanceId":"rev-lane","model":"model-a","options":{"effort":"high"}},"fallback":{"model":"model-z"}}"#,
            ),
            Want::Allow,
        ),
        (
            "allow: outputSchema with a model property is not a selection",
            &[],
            spawn(
                launch,
                r#"{"message":"x","modelSelection":{"instanceId":"rev-lane","model":"model-a","options":{"effort":"high"}},"outputSchema":{"type":"object","properties":{"model":{"type":"string"},"effort":{"type":"string"}}}}"#,
            ),
            Want::Allow,
        ),
        (
            "allow: delegate_task outputSchema with a model property is not a selection",
            &[],
            spawn(
                delegate,
                r#"{"role":"default","target":{"providerInstanceId":"rev-lane","model":"model-a","options":{"effort":"high"}},"outputSchema":{"type":"object","properties":{"model":{"type":"object"}}}}"#,
            ),
            Want::Allow,
        ),
        (
            "deny: top-level model on delegate_task is not read, so it is inherit",
            &[],
            spawn(delegate, r#"{"role":"default","model":"model-a"}"#),
            Want::Deny("model=inherit"),
        ),
        (
            "deny: request_model_lane checks its lane with inherit",
            &[],
            spawn(
                "mcp__t3-code__request_model_lane",
                r#"{"providerInstanceId":"rev-lane","reason":"x","for":"task"}"#,
            ),
            Want::Deny("model=inherit"),
        ),
        (
            "deny: Workflow has no model field, so a model key is ignored and it is inherit",
            &[],
            spawn("Workflow", r#"{"model":"model-z","script":"x"}"#),
            Want::Deny("model=inherit"),
        ),
    ];
    run_cases(BATCH_POLICY, cases);
}

#[test]
fn empty_allowlist_denies_native_spawns() {
    for tool in [
        "spawn_agent",
        "Agent",
        "mcp__t3-code__delegate_task",
        "mcp__t3-code__create_threads",
    ] {
        let out = run(
            Some(""),
            &[],
            &spawn(tool, r#"{"message":"x","task_name":"t","threads":[{}]}"#),
        );
        assert_eq!(out.code, 2, "{tool}: stderr={}", out.stderr);
        assert!(
            out.stderr.contains("Not in the owner allowlist"),
            "{tool}: stderr={}",
            out.stderr
        );
    }
}

#[test]
fn spawn_deny_names_what_is_allowed() {
    let policy = r#"
[[allow]]
role = "implementation"
provider = "lane"
model = "model-a"
effort = ["high", "max"]
class = "standard"

[[allow]]
role = "research"
model = "model-b"

[[allow]]
role = "old"
model = "model-c"
until = "2020-01-01T00:00:00Z"
"#;
    let reason = |policy: &str, role: &str| {
        let input = format!(
            r#"{{"role":"{role}","target":{{"providerInstanceId":"lane","model":"model-a"}}}}"#
        );
        let out = run(
            Some(policy),
            &[],
            &spawn("mcp__t3-code__delegate_task", &input),
        );
        assert_eq!(out.code, 2, "stdout: {}", out.stdout);
        out.stderr
    };

    // A missing effort: the entry for the role shows what to add.
    let text = reason(policy, "implementation");
    assert!(
        text.contains(
            "Allowed for this role: role=implementation provider=lane model=model-a \
             effort=high|max (for standard tickets)."
        ),
        "{text}"
    );
    assert!(!text.contains("model-b"), "{text}");
    assert!(
        text.contains("An entry with a value this tool cannot set needs another spawn tool."),
        "{text}"
    );
    assert!(text.contains("if none fits"), "{text}");

    // A role without a live entry: every live entry is named, an expired one is not.
    for role in ["general", "old"] {
        let text = reason(policy, role);
        assert!(text.contains("No entry covers this role."), "{text}");
        assert!(text.contains("role=implementation"), "{text}");
        assert!(
            text.contains("role=research provider=* model=model-b effort=any."),
            "{text}"
        );
        assert!(!text.contains("model-c"), "{text}");
    }

    // Nothing to retry with: only the owner can help.
    let text = reason("", "implementation");
    assert!(
        text.contains("The allowlist has no valid entry. Ask the owner in the decisions chat."),
        "{text}"
    );
    assert!(!text.contains("Retry"), "{text}");

    // Several selections: the list follows the first one that fails, here through a glob role.
    let policy = r#"
[[allow]]
role = "impl*"
provider = "lane"
model = "model-a"

[[allow]]
role = "research"
model = "model-b"
"#;
    let children = r#"{"threads":[
        {"role":"research","target":{"providerInstanceId":"lane","model":"model-b"}},
        {"role":"implementation","target":{"providerInstanceId":"lane","model":"model-z"}}
    ]}"#;
    let out = run(
        Some(policy),
        &[],
        &spawn("mcp__t3-code__create_threads", children),
    );
    assert_eq!(out.code, 2, "stdout: {}", out.stdout);
    assert!(
        out.stderr.contains(
            "Allowed for this role: role=impl* provider=lane model=model-a effort=any. Retry"
        ),
        "{}",
        out.stderr
    );
    assert!(!out.stderr.contains("model-b"), "{}", out.stderr);
}
