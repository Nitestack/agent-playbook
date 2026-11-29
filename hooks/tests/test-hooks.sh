#!/usr/bin/env bash
# Automated tests for the PreToolUse guards: coordinator, worker and reviewer.
#
# Every case runs a guard with a hook JSON on stdin inside `env -i`, so the
# caller's T3CODE_THREAD_ID or PLAYBOOK_* variables cannot leak in. Fixtures live in
# one mktemp directory that is removed on exit; git runs with no global or system
# config. Exit 0 when every case passes, 1 otherwise.
#
# Usage: bash hooks/tests/test-hooks.sh

set -uo pipefail
here=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")
hooks=$(cd "$here/.." && pwd)

for tool in jq realpath git mktemp; do
  command -v "$tool" >/dev/null || {
    echo "test-hooks: missing required tool: $tool" >&2
    exit 1
  }
done

tmp=$(mktemp -d)
# The fixtures include read-only snapshot trees, so the cleanup restores owner write first.
trap 'chmod -R u+w -- "$tmp" 2>/dev/null; rm -rf -- "$tmp"' EXIT

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

# ── Fixtures ───────────────────────────────────────────────────────────
home=$tmp/home
out=$tmp/outside
mkdir -p "$home" "$out"
echo secret >"$out/secret.txt"

# Glob fixtures: two harmless files, so an unquoted *.txt expands to two operands in this directory.
glob=$tmp/glob
mkdir -p "$glob"
echo one >"$glob/a.txt"
echo two >"$glob/b.txt"

# Coordinator registry: one live, one draining with a handoff marker. Both are pinned to o/r, so a
# shell comment on their shift issue is the only comment they may post (issue_comment_allowed).
# coord-1 and coord-drain are pinned to github.com/o/r (record_host set by the operator's confirmation;
# a pin with no record_host is a legacy pin and posts nothing). coord-ghe is pinned to
# ghe.example.com/o/r#3: the same owner, repo and issue number on another host.
cat >"$tmp/coordinators.json" <<'JSON'
{
  "coord-1": { "draining": false, "record_host": "github.com", "record_repo": "o/r", "shift_issue": 3, "slice": "M1" },
  "coord-drain": { "draining": true, "handoff_marker": "HANDOFF-42", "record_host": "github.com", "record_repo": "o/r", "shift_issue": 10, "slice": "M1" },
  "coord-ghe": { "draining": false, "record_host": "ghe.example.com", "record_repo": "o/r", "shift_issue": 3, "slice": "M1" }
}
JSON

# Worker worktrees: a feature branch and a worktree on main.
wt=$tmp/wt
wt_main=$tmp/wt-main
mkdir -p "$wt/src" "$wt_main"
git -C "$wt" init -q -b feature/x
git -C "$wt_main" init -q -b main
ln -s "$out" "$wt/escape"

# Reviewer snapshot: .md files, a symlink that escapes, and three registry shapes.
snap=$tmp/snap
mkdir -p "$snap/sub"
echo '# a' >"$snap/a.md"
echo '# b' >"$snap/sub/b.md"
ln -s "$out" "$snap/leak"
cat >"$tmp/reviewers.json" <<JSON
{
  "rev-1": { "snapshot_root": "$snap" },
  "rev-nosnap": {},
  "rev-missing": { "snapshot_root": "$tmp/does-not-exist" }
}
JSON
cat >"$tmp/reviewers-array.json" <<JSON
[ { "thread_id": "rev-arr", "snapshot_root": "$snap" } ]
JSON

# ── Harness ────────────────────────────────────────────────────────────
pass=0
fail=0
RC=0
OUT=""
ERR=""

# GUARD_DIR, when set, is the directory the guard process runs in (the session
# directory that path registrations match). GUARD_GONE=1 runs it from a directory
# that was removed while the shell stood in it, so bash leaves $PWD empty.

# run_guard <guard> <json> [VAR=value ...]: sets RC, OUT and ERR.
run_guard() {
  local guard=$1 json=$2 d
  shift 2
  RC=0
  if [ "${GUARD_GONE:-0}" = 1 ]; then
    d=$(mktemp -d -p "$tmp" gone.XXXXXX)
    OUT=$(cd "$d" && rmdir "$d" && env -i PATH="$PATH" HOME="$home" "$@" bash "$hooks/$guard" <<<"$json" 2>"$tmp/stderr") || RC=$?
  else
    OUT=$(cd "${GUARD_DIR:-.}" && env -i PATH="$PATH" HOME="$home" "$@" bash "$hooks/$guard" <<<"$json" 2>"$tmp/stderr") || RC=$?
  fi
  ERR=$(cat "$tmp/stderr")
}

# expect_allow <name> <guard> <json> [VAR=value ...]
expect_allow() {
  local name=$1 guard=$2 json=$3
  shift 3
  run_guard "$guard" "$json" "$@"
  if [ "$RC" -eq 0 ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    echo "FAIL (expected allow, exit $RC): $name -- $ERR"
  fi
}

# expect_deny <name> <guard> <json> [VAR=value ...]
expect_deny() {
  local name=$1 guard=$2 json=$3
  shift 3
  run_guard "$guard" "$json" "$@"
  if [ "$RC" -eq 2 ] && jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$OUT" >/dev/null 2>&1; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    echo "FAIL (expected deny, exit $RC): $name -- stdout: $OUT stderr: $ERR"
  fi
}

bash_call() {
  jq -cn --arg c "$1" '{tool_name: "Bash", tool_input: {command: $c}}'
}

tool_call() {
  jq -cn --arg t "$1" --argjson i "$2" '{tool_name: $t, tool_input: $i}'
}

patch_call() {
  jq -cn --arg p "$1" '{tool_name: "apply_patch", tool_input: {input: $p}}'
}

# cwd_call <tool> <input-json> <cwd>: a tool call whose hook input names the session cwd.
cwd_call() {
  jq -cn --arg t "$1" --argjson i "$2" --arg d "$3" '{tool_name: $t, tool_input: $i, cwd: $d}'
}

# codex_call <cmd-json-array> <workdir>: a Codex exec_command call.
codex_call() {
  jq -cn --argjson c "$1" --arg d "$2" '{tool_name: "exec_command", tool_input: {cmd: $c, workdir: $d}}'
}

COORD=coordinator-guard.sh
WORKER=worker-guard.sh
REVIEWER=reviewer-guard.sh
COORD_ENV=(PLAYBOOK_COORDINATOR_REGISTRY="$tmp/coordinators.json" T3CODE_THREAD_ID=coord-1)
WORKER_ENV=(PLAYBOOK_WORKER_WORKTREE="$wt")
WORKER_MAIN_ENV=(PLAYBOOK_WORKER_WORKTREE="$wt_main")
REVIEW_ENV=(PLAYBOOK_REVIEW_REGISTRY="$tmp/reviewers.json" T3CODE_THREAD_ID=rev-1)

# ── Syntax ─────────────────────────────────────────────────────────────
for script in guard-lib.sh "$COORD" "$WORKER" "$REVIEWER" playbook-registry.sh tests/test-hooks.sh; do
  if bash -n "$hooks/$script" 2>"$tmp/syntax"; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    echo "FAIL syntax: $script -- $(cat "$tmp/syntax")"
  fi
done

# ── Coordinator ────────────────────────────────────────────────────────
# Passthrough: inactive for unlisted, unset and unregistered sessions.
expect_allow "coord: unlisted thread edits pass through" "$COORD" \
  "$(tool_call Edit '{"file_path":"/x"}')" PLAYBOOK_COORDINATOR_REGISTRY="$tmp/coordinators.json" T3CODE_THREAD_ID=someone-else
expect_allow "coord: unset thread id passes through" "$COORD" \
  "$(tool_call Edit '{"file_path":"/x"}')" PLAYBOOK_COORDINATOR_REGISTRY="$tmp/coordinators.json"
expect_allow "coord: missing registry passes through" "$COORD" \
  "$(tool_call Edit '{"file_path":"/x"}')" PLAYBOOK_COORDINATOR_REGISTRY="$tmp/absent.json" T3CODE_THREAD_ID=coord-1

# File edits are blocked for a registered coordinator.
for t in Edit Write MultiEdit NotebookEdit; do
  expect_deny "coord: $t is blocked" "$COORD" "$(tool_call "$t" '{"file_path":"/repo/a"}')" "${COORD_ENV[@]}"
done
expect_deny "coord: apply_patch is blocked" "$COORD" \
  "$(patch_call '*** Begin Patch
*** Update File: a.rs
*** End Patch')" "${COORD_ENV[@]}"
expect_allow "coord: Read is allowed" "$COORD" "$(tool_call Read '{"file_path":"/repo/a"}')" "${COORD_ENV[@]}"

# Read-only shell and gh are allowed.
for c in 'ls -la' 'git status --short' 'git log --oneline -n 3' 'git diff HEAD~1' 'git worktree list' \
  'git branch --list' 'rg TODO' 'gh pr view 12' 'gh pr list --state open' \
  'gh issue create -R github.com/o/r --title t --body b' 'gh issue comment 3 -R github.com/o/r --body x' 'gh api repos/o/r/pulls' \
  'gh api -X GET repos/o/r' 'echo "cargo test"' 'publish-broker status' \
  'sudo -n -u publisher publish-broker --dry-run' 'cd /tmp && ls'; do
  expect_allow "coord: read-only allowed: $c" "$COORD" "$(bash_call "$c")" "${COORD_ENV[@]}"
done

# Builds, writes, mutating git and gh, and non-GET gh api are denied.
for c in 'cargo test' 'pnpm install' 'npm run build' 'git commit -m x' 'git push origin x' \
  'git checkout -b foo' 'git reset --hard' 'git stash' 'gh pr merge 1' 'gh pr close 1' \
  'gh api -X POST repos/o/r/issues' 'gh api -XPATCH repos/o/r' 'gh api repos/o/r -f title=x' \
  'gh api repos/o/r -F x=1' 'gh api --input body.json repos/x' 'gh api --method DELETE repos/x' \
  'echo hi > out.txt' 'echo $(whoami)' 'FOO=1 ls' '/usr/bin/git status' 'sudo rm -rf /' \
  'git -c core.hooksPath=/x status' 'ls ; cargo build' 'cat x | sh' \
  'gh issue comment 3 --body x' 'gh issue comment 3 -R github.com/o/other --body x'; do
  expect_deny "coord: denied: $c" "$COORD" "$(bash_call "$c")" "${COORD_ENV[@]}"
done

# Draining: new dispatches are frozen except the handoff successor.
drain_env=(PLAYBOOK_COORDINATOR_REGISTRY="$tmp/coordinators.json" T3CODE_THREAD_ID=coord-drain)
expect_deny "coord: draining blocks delegate_task" "$COORD" \
  "$(tool_call mcp__t3-code__delegate_task '{"prompt":"fix it"}')" "${drain_env[@]}"
expect_deny "coord: draining blocks Agent" "$COORD" "$(tool_call Agent '{"prompt":"x"}')" "${drain_env[@]}"
expect_deny "coord: draining blocks a launch without the marker" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_launch '{"prompt":"new work"}')" "${drain_env[@]}"
expect_allow "coord: draining allows the marked handoff launch" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_launch '{"prompt":"successor HANDOFF-42"}')" "${drain_env[@]}"
expect_allow "coord: draining still allows read-only Bash" "$COORD" "$(bash_call 'ls')" "${drain_env[@]}"
expect_allow "coord: live coordinator may dispatch" "$COORD" \
  "$(tool_call mcp__t3-code__delegate_task '{"prompt":"fix it"}')" "${COORD_ENV[@]}"

# ── Worker ─────────────────────────────────────────────────────────────
expect_allow "worker: unset worktree passes through" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/x\"}")"

# Edit tools: inside the worktree only, symlinks resolved.
expect_allow "worker: Edit inside worktree" "$WORKER" "$(tool_call Edit "{\"file_path\":\"$wt/src/a.rs\"}")" "${WORKER_ENV[@]}"
expect_allow "worker: Write with a relative path" "$WORKER" "$(tool_call Write '{"file_path":"src/b.rs"}')" "${WORKER_ENV[@]}"
expect_allow "worker: NotebookEdit inside worktree" "$WORKER" \
  "$(tool_call NotebookEdit "{\"notebook_path\":\"$wt/n.ipynb\"}")" "${WORKER_ENV[@]}"
expect_deny "worker: Edit outside worktree" "$WORKER" "$(tool_call Edit "{\"file_path\":\"$out/x\"}")" "${WORKER_ENV[@]}"
expect_deny "worker: Edit via dot-dot escape" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$wt/../outside/x\"}")" "${WORKER_ENV[@]}"
expect_deny "worker: Edit via symlink escape" "$WORKER" \
  "$(tool_call Write "{\"file_path\":\"$wt/escape/x\"}")" "${WORKER_ENV[@]}"
expect_deny "worker: MultiEdit outside worktree" "$WORKER" \
  "$(tool_call MultiEdit "{\"file_path\":\"/etc/hosts\"}")" "${WORKER_ENV[@]}"
expect_deny "worker: Edit without a path" "$WORKER" "$(tool_call Edit '{}')" "${WORKER_ENV[@]}"
expect_allow "worker: apply_patch inside worktree" "$WORKER" \
  "$(patch_call '*** Begin Patch
*** Update File: src/a.rs
*** End Patch')" "${WORKER_ENV[@]}"
expect_deny "worker: apply_patch adding outside file" "$WORKER" \
  "$(patch_call "*** Begin Patch
*** Add File: $out/x
*** End Patch")" "${WORKER_ENV[@]}"
expect_deny "worker: apply_patch with a move out" "$WORKER" \
  "$(patch_call '*** Begin Patch
*** Update File: src/a.rs
*** Move to: ../../x
*** End Patch')" "${WORKER_ENV[@]}"

# Reads and unrelated tools are not restricted.
expect_allow "worker: Read outside worktree" "$WORKER" "$(tool_call Read '{"file_path":"/etc/hostname"}')" "${WORKER_ENV[@]}"
expect_allow "worker: unrelated tool passes" "$WORKER" "$(tool_call WebFetch '{"url":"https://example.org"}')" "${WORKER_ENV[@]}"

# Git: mutations name the worktree; pushes never reach a protected branch.
expect_allow "worker: read-only git anywhere" "$WORKER" \
  "$(bash_call "git -C $out status")" "${WORKER_ENV[@]}"
expect_allow "worker: git status in worktree" "$WORKER" \
  "$(bash_call 'git -C $PLAYBOOK_WORKER_WORKTREE status --short')" "${WORKER_ENV[@]}"
expect_allow "worker: git commit naming the worktree" "$WORKER" \
  "$(bash_call 'git -C $PLAYBOOK_WORKER_WORKTREE commit -m x')" "${WORKER_ENV[@]}"
expect_allow "worker: braced variable names the worktree" "$WORKER" \
  "$(bash_call 'git -C ${PLAYBOOK_WORKER_WORKTREE}/src status')" "${WORKER_ENV[@]}"
expect_deny "worker: mutating git without -C" "$WORKER" "$(bash_call 'git commit -m x')" "${WORKER_ENV[@]}"
expect_deny "worker: mutating git on an outside directory" "$WORKER" \
  "$(bash_call "git -C $out commit -m x")" "${WORKER_ENV[@]}"
expect_deny "worker: second -C outside the worktree" "$WORKER" \
  "$(bash_call "git -C \$PLAYBOOK_WORKER_WORKTREE -C $out commit -m x")" "${WORKER_ENV[@]}"
expect_allow "worker: push of the feature branch" "$WORKER" \
  "$(bash_call 'git -C $PLAYBOOK_WORKER_WORKTREE push origin feature/x')" "${WORKER_ENV[@]}"
expect_allow "worker: plain push from a feature branch" "$WORKER" \
  "$(bash_call 'git -C $PLAYBOOK_WORKER_WORKTREE push')" "${WORKER_ENV[@]}"
for c in 'git -C $PLAYBOOK_WORKER_WORKTREE push origin main' \
  'git -C $PLAYBOOK_WORKER_WORKTREE push origin HEAD:main' \
  'git -C $PLAYBOOK_WORKER_WORKTREE push origin +refs/heads/develop' \
  'git -C $PLAYBOOK_WORKER_WORKTREE push origin origin/main' \
  'git -C $PLAYBOOK_WORKER_WORKTREE push --force-with-lease=main:abc origin feature/x' \
  'git -C $PLAYBOOK_WORKER_WORKTREE push --all origin' \
  'git -C $PLAYBOOK_WORKER_WORKTREE push --mirror origin'; do
  expect_deny "worker: push to protected branch: $c" "$WORKER" "$(bash_call "$c")" "${WORKER_ENV[@]}"
done
expect_allow "worker: HEAD names the feature branch of this worktree" "$WORKER" \
  "$(bash_call 'git -C $PLAYBOOK_WORKER_WORKTREE push origin HEAD')" "${WORKER_ENV[@]}"
expect_deny "worker: plain push while the worktree is on main" "$WORKER" \
  "$(bash_call 'git -C $PLAYBOOK_WORKER_WORKTREE push')" "${WORKER_MAIN_ENV[@]}"
expect_deny "worker: push from main with a named remote only" "$WORKER" \
  "$(bash_call 'git -C $PLAYBOOK_WORKER_WORKTREE push origin')" "${WORKER_MAIN_ENV[@]}"
expect_deny "worker: HEAD while the worktree is on main" "$WORKER" \
  "$(bash_call 'git -C $PLAYBOOK_WORKER_WORKTREE push origin HEAD')" "${WORKER_MAIN_ENV[@]}"

# Shell writes: only inside the worktree.
for c in 'rm -rf target' 'rm -rf $PLAYBOOK_WORKER_WORKTREE/target' 'touch $PLAYBOOK_WORKER_WORKTREE/new' \
  'tee -a log.txt' 'sed -i s/a/b/ src/main.rs' 'sed s/a/b/ '"$out"'/x' 'cargo test 2>&1 | tail -5' \
  'echo hi > /dev/null' 'echo "rm -rf /etc"' 'cd src' 'cd $PLAYBOOK_WORKER_WORKTREE && cargo test' \
  'FOO=1 cargo build'; do
  expect_allow "worker: allowed: $c" "$WORKER" "$(bash_call "$c")" "${WORKER_ENV[@]}"
done
for c in "rm -rf $out/secret.txt" 'rm -rf /etc/passwd' 'rm -rf ../x' 'rm -rf $HOME/x' \
  "mkdir -p $out/new" "cp src/a $out/b" "sed -i s/a/b/ $out/x" "sed -ni s/a/b/ $out/x" 'echo hi > notes.txt' \
  'echo $(whoami)' "cd $out && ls" 'cd' 'cat <<EOF' 'mv a ~/x' 'ln -s /etc/passwd link'; do
  expect_deny "worker: denied: $c" "$WORKER" "$(bash_call "$c")" "${WORKER_ENV[@]}"
done

# ── Reviewer ───────────────────────────────────────────────────────────
expect_allow "reviewer: unlisted thread passes through" "$REVIEWER" \
  "$(bash_call 'rm -rf /')" PLAYBOOK_REVIEW_REGISTRY="$tmp/reviewers.json" T3CODE_THREAD_ID=someone-else
expect_allow "reviewer: unset thread id passes through" "$REVIEWER" \
  "$(bash_call 'rm -rf /')" PLAYBOOK_REVIEW_REGISTRY="$tmp/reviewers.json"
expect_allow "reviewer: missing registry passes through" "$REVIEWER" \
  "$(bash_call 'rm -rf /')" PLAYBOOK_REVIEW_REGISTRY="$tmp/absent.json" T3CODE_THREAD_ID=rev-1

expect_allow "reviewer: Read of a snapshot file" "$REVIEWER" \
  "$(tool_call Read "{\"file_path\":\"$snap/a.md\"}")" "${REVIEW_ENV[@]}"
expect_allow "reviewer: relative Read from a cwd inside the snapshot" "$REVIEWER" \
  "$(cwd_call Read '{"file_path":"sub/b.md"}' "$snap")" "${REVIEW_ENV[@]}"
expect_allow "reviewer: Grep inside snapshot" "$REVIEWER" \
  "$(tool_call Grep "{\"pattern\":\"x\",\"path\":\"$snap\"}")" "${REVIEW_ENV[@]}"
expect_allow "reviewer: Glob inside snapshot" "$REVIEWER" \
  "$(tool_call Glob "{\"pattern\":\"**/*.md\",\"path\":\"$snap\"}")" "${REVIEW_ENV[@]}"
expect_deny "reviewer: Read outside snapshot" "$REVIEWER" \
  "$(tool_call Read "{\"file_path\":\"$out/secret.txt\"}")" "${REVIEW_ENV[@]}"
expect_deny "reviewer: Read with dot-dot" "$REVIEWER" \
  "$(tool_call Read '{"file_path":"../outside/secret.txt"}')" "${REVIEW_ENV[@]}"
expect_deny "reviewer: Read with dot-dot after the root" "$REVIEWER" \
  "$(tool_call Read "{\"file_path\":\"$snap/../outside/secret.txt\"}")" "${REVIEW_ENV[@]}"
expect_deny "reviewer: Read through an escaping symlink" "$REVIEWER" \
  "$(tool_call Read "{\"file_path\":\"$snap/leak/secret.txt\"}")" "${REVIEW_ENV[@]}"
expect_deny "reviewer: relative path through an escaping symlink" "$REVIEWER" \
  "$(cwd_call Read '{"file_path":"leak/secret.txt"}' "$snap")" "${REVIEW_ENV[@]}"
expect_deny "reviewer: Read of the symlink itself" "$REVIEWER" \
  "$(tool_call Read "{\"file_path\":\"$snap/leak\"}")" "${REVIEW_ENV[@]}"
expect_deny "reviewer: Read without a path" "$REVIEWER" "$(tool_call Read '{}')" "${REVIEW_ENV[@]}"
expect_deny "reviewer: Grep without a path" "$REVIEWER" \
  "$(tool_call Grep '{"pattern":"x"}')" "${REVIEW_ENV[@]}"
expect_deny "reviewer: Grep outside snapshot" "$REVIEWER" \
  "$(tool_call Grep "{\"pattern\":\"x\",\"path\":\"$out\"}")" "${REVIEW_ENV[@]}"
expect_deny "reviewer: Glob with an absolute pattern" "$REVIEWER" \
  "$(tool_call Glob "{\"pattern\":\"/etc/*\",\"path\":\"$snap\"}")" "${REVIEW_ENV[@]}"
expect_deny "reviewer: Glob with dot-dot in the pattern" "$REVIEWER" \
  "$(tool_call Glob "{\"pattern\":\"../*\",\"path\":\"$snap\"}")" "${REVIEW_ENV[@]}"
expect_deny "reviewer: Glob without a path" "$REVIEWER" \
  "$(tool_call Glob '{"pattern":"*.md"}')" "${REVIEW_ENV[@]}"
expect_deny "reviewer: Glob outside snapshot" "$REVIEWER" \
  "$(tool_call Glob "{\"pattern\":\"*\",\"path\":\"$out\"}")" "${REVIEW_ENV[@]}"
for t in Bash Edit Write MultiEdit NotebookEdit WebFetch WebSearch Agent mcp__t3-code__t3_thread_read; do
  expect_deny "reviewer: $t is denied" "$REVIEWER" "$(tool_call "$t" '{"command":"ls","file_path":"'"$snap"'/a.md"}')" "${REVIEW_ENV[@]}"
done
expect_deny "reviewer: apply_patch is denied" "$REVIEWER" \
  "$(patch_call '*** Begin Patch
*** End Patch')" "${REVIEW_ENV[@]}"

# Registry shapes and broken entries.
expect_allow "reviewer: array-shaped registry is read" "$REVIEWER" \
  "$(tool_call Read "{\"file_path\":\"$snap/a.md\"}")" PLAYBOOK_REVIEW_REGISTRY="$tmp/reviewers-array.json" T3CODE_THREAD_ID=rev-arr
expect_deny "reviewer: array-shaped registry still denies Bash" "$REVIEWER" \
  "$(bash_call 'ls')" PLAYBOOK_REVIEW_REGISTRY="$tmp/reviewers-array.json" T3CODE_THREAD_ID=rev-arr
expect_deny "reviewer: entry without snapshot_root refuses every tool" "$REVIEWER" \
  "$(tool_call Read "{\"file_path\":\"$snap/a.md\"}")" PLAYBOOK_REVIEW_REGISTRY="$tmp/reviewers.json" T3CODE_THREAD_ID=rev-nosnap
expect_deny "reviewer: snapshot_root that does not exist refuses every tool" "$REVIEWER" \
  "$(tool_call Read "{\"file_path\":\"$snap/a.md\"}")" PLAYBOOK_REVIEW_REGISTRY="$tmp/reviewers.json" T3CODE_THREAD_ID=rev-missing

# ── Council fixes ──────────────────────────────────────────────────────
# Thread identity: PLAYBOOK_THREAD_ID activates the guards outside T3 Code.
expect_deny "coord: PLAYBOOK_THREAD_ID activates the guard" "$COORD" \
  "$(tool_call Edit '{"file_path":"/x"}')" PLAYBOOK_COORDINATOR_REGISTRY="$tmp/coordinators.json" PLAYBOOK_THREAD_ID=coord-1
expect_deny "reviewer: PLAYBOOK_THREAD_ID activates the guard" "$REVIEWER" \
  "$(bash_call 'ls')" PLAYBOOK_REVIEW_REGISTRY="$tmp/reviewers.json" PLAYBOOK_THREAD_ID=rev-1
expect_allow "coord: PLAYBOOK_THREAD_ID wins over T3CODE_THREAD_ID" "$COORD" \
  "$(tool_call Edit '{"file_path":"/x"}')" PLAYBOOK_COORDINATOR_REGISTRY="$tmp/coordinators.json" \
  PLAYBOOK_THREAD_ID=someone-else T3CODE_THREAD_ID=coord-1

# Coordinator: forge merges, wait loops and program-running git options.
for t in mcp__t3-code__pull_request_merge mcp__github__merge_pull_request mcp__github__push_files \
  mcp__github__create_or_update_file mcp__github__update_pull_request_branch; do
  expect_deny "coord: forge tool $t is denied" "$COORD" "$(tool_call "$t" '{"number":1}')" "${COORD_ENV[@]}"
done
expect_allow "coord: forge read tools pass" "$COORD" \
  "$(tool_call mcp__t3-code__pull_request_read '{"number":1}')" "${COORD_ENV[@]}"
for c in 'gh pr checks 12 --watch' 'git ls-remote --upload-pack=touch origin' 'git ls-remote --exec=x origin' \
  'git diff --ext-diff'; do
  expect_deny "coord: denied: $c" "$COORD" "$(bash_call "$c")" "${COORD_ENV[@]}"
done
for c in 'gh pr checks 12' 'git branch --merged main' 'git branch --contains abc123' 'git branch -r --no-merged origin/main' \
  'git branch --points-at HEAD'; do
  expect_allow "coord: allowed: $c" "$COORD" "$(bash_call "$c")" "${COORD_ENV[@]}"
done
expect_deny "coord: git branch creating a branch" "$COORD" "$(bash_call 'git branch newbranch')" "${COORD_ENV[@]}"

# Coordinator: playbook-registry, and the drain flow end to end.
reg=$tmp/drain-registry.json
reviews_reg=$tmp/drain-reviews.json
regenv=(PLAYBOOK_COORDINATOR_REGISTRY="$reg" PLAYBOOK_REVIEW_REGISTRY="$reviews_reg")
check() {
  local name=$1
  shift
  if "$@" >/dev/null 2>"$tmp/check-err"; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    echo "FAIL: $name -- $(cat "$tmp/check-err")"
  fi
}
registry() {
  env -i PATH="$PATH" HOME="$home" "${regenv[@]}" "$@"
}
check "registry: operator registers a coordinator" registry bash "$hooks/playbook-registry.sh" coordinator add shift-1
for c in 'playbook-registry.sh drain HANDOFF-7' "$hooks/playbook-registry.sh review add rev-9 $snap" \
  'playbook-registry.sh review remove rev-9' 'playbook-registry.sh coordinator add shift-2' \
  'playbook-registry.sh coordinator remove shift-0' 'playbook-registry.sh show coordinator'; do
  expect_allow "coord: registry command allowed: $c" "$COORD" "$(bash_call "$c")" "${regenv[@]}" T3CODE_THREAD_ID=shift-1
done
for c in 'playbook-registry.sh coordinator remove shift-1' 'playbook-registry.sh wipe' \
  "$hooks/playbook-registry.sh coordinator remove shift-1"; do
  expect_deny "coord: registry command denied: $c" "$COORD" "$(bash_call "$c")" "${regenv[@]}" T3CODE_THREAD_ID=shift-1
done
expect_allow "drain: a live coordinator may dispatch" "$COORD" \
  "$(tool_call mcp__t3-code__delegate_task '{"prompt":"x"}')" "${regenv[@]}" T3CODE_THREAD_ID=shift-1
check "drain: the coordinator drains itself" registry T3CODE_THREAD_ID=shift-1 bash "$hooks/playbook-registry.sh" drain HANDOFF-7
check "drain: the registry records the marker" jq -e '.["shift-1"] | .draining == true and .handoff_marker == "HANDOFF-7"' "$reg"
expect_deny "drain: a dispatch is now frozen" "$COORD" \
  "$(tool_call mcp__t3-code__delegate_task '{"prompt":"x"}')" "${regenv[@]}" T3CODE_THREAD_ID=shift-1
expect_deny "drain: a launch without the marker is frozen" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_launch '{"prompt":"new work"}')" "${regenv[@]}" T3CODE_THREAD_ID=shift-1
expect_allow "drain: the successor launch with the marker passes" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_launch '{"prompt":"take over, HANDOFF-7"}')" "${regenv[@]}" T3CODE_THREAD_ID=shift-1
check "drain: the successor with the marker is bound as the candidate" registry bash "$hooks/playbook-registry.sh" coordinator add shift-2 --marker HANDOFF-7
check "drain: the candidate records its predecessor, marker, and the predecessor's candidate" \
  jq -e '.["shift-2"].state == "candidate" and .["shift-2"].predecessor == "shift-1" and .["shift-2"].handoff_marker == "HANDOFF-7" and .["shift-1"].candidate == "shift-2"' "$reg"
if registry bash "$hooks/playbook-registry.sh" coordinator remove shift-1 >/dev/null 2>&1; then
  fail=$((fail + 1))
  echo "FAIL: drain: a predecessor with a pending candidate cannot be removed"
else
  pass=$((pass + 1))
fi
check "drain: the refused removal leaves the predecessor and the candidate as they were" \
  jq -e '.["shift-1"].state == "draining" and .["shift-2"].state == "candidate"' "$reg"
check "drain: the successor takes over at the marker" registry T3CODE_THREAD_ID=shift-2 bash "$hooks/playbook-registry.sh" takeover shift-1 HANDOFF-7
check "drain: the successor removes its predecessor" registry bash "$hooks/playbook-registry.sh" coordinator remove shift-1
check "drain: only the successor is left, and it is active" jq -e 'keys == ["shift-2"] and .["shift-2"].state == "active"' "$reg"
if registry bash "$hooks/playbook-registry.sh" drain X >/dev/null 2>&1; then
  fail=$((fail + 1))
  echo "FAIL: registry: drain without a thread id must fail"
else
  pass=$((pass + 1))
fi
check "registry: a review entry stores the resolved snapshot" registry bash "$hooks/playbook-registry.sh" review add rev-9 "$snap"
check "registry: review entry content" jq -e --arg s "$snap" '.["rev-9"].snapshot_root == $s' "$reviews_reg"
expect_deny "registry: the registered reviewer is confined" "$REVIEWER" "$(bash_call 'ls')" "${regenv[@]}" T3CODE_THREAD_ID=rev-9

# Worker: the working directory of the call decides relative paths.
expect_deny "worker: Codex workdir outside the worktree" "$WORKER" \
  "$(codex_call '["bash","-lc","rm -rf x"]' "$out")" "${WORKER_ENV[@]}"
expect_allow "worker: Codex workdir inside the worktree" "$WORKER" \
  "$(codex_call '["bash","-lc","rm -rf target"]' "$wt")" "${WORKER_ENV[@]}"
expect_allow "worker: Codex array command without a shell" "$WORKER" \
  "$(codex_call '["rm","-rf","target"]' "$wt")" "${WORKER_ENV[@]}"
expect_deny "worker: Claude session cwd outside the worktree" "$WORKER" \
  "$(jq -cn --arg d "$out" '{tool_name: "Bash", tool_input: {command: "touch x"}, cwd: $d}')" "${WORKER_ENV[@]}"
expect_deny "worker: relative Write from a cwd outside the worktree" "$WORKER" \
  "$(cwd_call Write '{"file_path":"x"}' "$out")" "${WORKER_ENV[@]}"
expect_allow "worker: cd inside the worktree moves the base" "$WORKER" \
  "$(bash_call 'cd src && touch a.rs')" "${WORKER_ENV[@]}"

# Worker: sed scripts are not paths; only in-place targets are checked.
for c in "sed -i '/^#/d' src/main.rs" "sed --silent '/foo/p' $out/x" "sed -n '/foo/p' $out/x" \
  "sed -e 's/a/b/' -i src/main.rs" "sed -i.bak s/a/b/ src/main.rs" "sed -E -i 's/a+/b/' src/a.rs"; do
  expect_allow "worker: sed allowed: $c" "$WORKER" "$(bash_call "$c")" "${WORKER_ENV[@]}"
done
for c in "sed -i '/^#/d' $out/x" "sed -e 's/a/b/' -i $out/x" "sed --in-place s/a/b/ $out/x" "sed -Ei s/a/b/ $out/x"; do
  expect_deny "worker: sed denied: $c" "$WORKER" "$(bash_call "$c")" "${WORKER_ENV[@]}"
done

# Worker: wrappers, find and nested shells.
for c in "env rm -rf $out/x" "env FOO=1 rm $out/x" "command rm $out/x" "timeout 5 rm $out/x" "nice -n 5 rm $out/x" \
  "find $out -delete" "find $out -name x -exec rm {} ;" "find . -exec cp {} $out ;" "bash -c 'rm -rf $out'" \
  "sh -c true" "eval rm x" "xargs rm" "nohup mv a $out/b"; do
  expect_deny "worker: denied: $c" "$WORKER" "$(bash_call "$c")" "${WORKER_ENV[@]}"
done
for c in 'env FOO=1 cargo test' 'timeout 600 cargo test' 'find . -name "*.rs"' 'find src -name x -delete' \
  'find . -exec rm {} +' "find $out -name x" 'bash scripts/check.sh' 'xargs grep foo'; do
  expect_allow "worker: allowed: $c" "$WORKER" "$(bash_call "$c")" "${WORKER_ENV[@]}"
done

# Worker: push bound to its branch, configurable protected branches.
bound=(PLAYBOOK_WORKER_WORKTREE="$wt" PLAYBOOK_WORKER_BRANCH=feature/x)
for c in 'push origin feature/x' 'push origin HEAD:feature/x' 'push origin HEAD' \
  'push --force-with-lease=feature/x:abc origin feature/x'; do
  expect_allow "worker (bound): allowed: git $c" "$WORKER" "$(bash_call "git -C \$PLAYBOOK_WORKER_WORKTREE $c")" "${bound[@]}"
done
for c in 'push' 'push origin' 'push origin feat:trunk' 'push origin feature/x:v2/core' 'push origin feature/y' \
  'push origin feature/x other' 'push --force-with-lease=trunk:abc origin feature/x' 'push --tags origin'; do
  expect_deny "worker (bound): denied: git $c" "$WORKER" "$(bash_call "git -C \$PLAYBOOK_WORKER_WORKTREE $c")" "${bound[@]}"
done
expect_deny "worker: custom protected branch" "$WORKER" \
  "$(bash_call 'git -C $PLAYBOOK_WORKER_WORKTREE push origin feat:trunk')" "${WORKER_ENV[@]}" PLAYBOOK_PROTECTED_BRANCHES="main trunk"
expect_allow "worker: feature push with custom protected branches" "$WORKER" \
  "$(bash_call 'git -C $PLAYBOOK_WORKER_WORKTREE push origin feature/x')" "${WORKER_ENV[@]}" PLAYBOOK_PROTECTED_BRANCHES="main trunk"

# Reviewer: relative paths are bound to the tool cwd.
expect_deny "reviewer: relative Read without a cwd" "$REVIEWER" \
  "$(tool_call Read '{"file_path":"sub/b.md"}')" "${REVIEW_ENV[@]}"
expect_deny "reviewer: relative Grep from a cwd outside the snapshot" "$REVIEWER" \
  "$(cwd_call Grep '{"pattern":"x","path":"src"}' "$out")" "${REVIEW_ENV[@]}"
expect_deny "reviewer: Codex shell is denied" "$REVIEWER" \
  "$(codex_call '["bash","-lc","cat a.md"]' "$snap")" "${REVIEW_ENV[@]}"

# Review snapshots: exact, export attributes ignored, patch beside the tree, torn down.
src=$tmp/src
mkdir -p "$src"
git -C "$src" init -q -b main
git -C "$src" config user.name fixture
git -C "$src" config user.email fixture@example.invalid
git -C "$src" config commit.gpgsign false
git -C "$src" config core.hooksPath ''
echo one >"$src/a.txt"
git -C "$src" add -A
git -C "$src" commit -qm base
snap_base=$(git -C "$src" rev-parse HEAD)
printf 'hidden.txt export-ignore\n' >"$src/.gitattributes"
echo hidden >"$src/hidden.txt"
echo tracked >"$src/REVIEW.patch"
echo two >"$src/a.txt"
git -C "$src" add -A
git -C "$src" commit -qm head
snap_head=$(git -C "$src" rev-parse HEAD)
root=$(registry bash "$hooks/playbook-registry.sh" review snapshot rev-snap "$src" "$snap_base" "$snap_head" 2>"$tmp/check-err") || root=""
check "snapshot: built and registered" test -n "$root"
check "snapshot: export-ignore files are present" test -f "$root/tree/hidden.txt"
check "snapshot: a tracked REVIEW.patch keeps its content" grep -qx tracked "$root/tree/REVIEW.patch"
check "snapshot: the diff sits beside the tree" grep -q '^+two' "$root/REVIEW.patch"
check "snapshot: no .git inside" test ! -e "$root/tree/.git"
check "snapshot: read-only" test ! -w "$root/tree/a.txt"
check "snapshot: registry points at it" jq -e --arg r "$root" '.["rev-snap"].snapshot_root == $r' "$reviews_reg"
expect_allow "snapshot: the reviewer reads the tree" "$REVIEWER" \
  "$(tool_call Read "{\"file_path\":\"$root/tree/a.txt\"}")" "${regenv[@]}" T3CODE_THREAD_ID=rev-snap
# shift-2 enrolled while shift-1 drained, so it is a candidate now, not active. This
# case checks that a live coordinator may build a snapshot, so it uses an active one.
check "drain: a coordinator that enrolls after the drain is active" registry bash "$hooks/playbook-registry.sh" coordinator add shift-3
expect_allow "coord: may build a snapshot" "$COORD" \
  "$(bash_call "playbook-registry.sh review snapshot rev-x $src $snap_base $snap_head")" "${regenv[@]}" T3CODE_THREAD_ID=shift-3
if registry bash "$hooks/playbook-registry.sh" review snapshot rev-bad "$src" HEAD "$snap_head" >/dev/null 2>&1; then
  fail=$((fail + 1))
  echo "FAIL: snapshot: a mutable ref must be refused"
else
  pass=$((pass + 1))
fi
check "snapshot: remove unregisters" registry bash "$hooks/playbook-registry.sh" review remove rev-snap
check "snapshot: remove deletes the snapshot" test ! -e "$root"
check "snapshot: the entry is gone" jq -e 'has("rev-snap") | not' "$reviews_reg"

# ── Coordinator lifecycle: renew, status, drain, candidate, takeover, abort ──
# as_thread <registry> <thread-id> <registry args...>: run the registry as a thread.
as_thread() {
  local reg=$1 thread=$2
  shift 2
  env -i PATH="$PATH" HOME="$home" PLAYBOOK_COORDINATOR_REGISTRY="$reg" \
    PLAYBOOK_REVIEW_REGISTRY="$reviews_reg" T3CODE_THREAD_ID="$thread" \
    bash "$hooks/playbook-registry.sh" "$@"
}

# refuses <name> <command...>: the command must fail.
refuses() {
  local name=$1
  shift
  if "$@" >/dev/null 2>"$tmp/refuse-err"; then
    fail=$((fail + 1))
    echo "FAIL: $name -- the command succeeded"
  else
    pass=$((pass + 1))
  fi
}

# open_stdin_guard <guard> [VAR=value ...]: run a guard whose stdin pipe never closes.
# RC 0 means it returned without reading stdin; 124 means timeout killed it.
open_stdin_guard() {
  local guard=$1 hold fifo=$tmp/stdin-$1.fifo rc=0
  shift
  rm -f -- "$fifo"
  mkfifo "$fifo"
  (exec sleep 30 >"$fifo") &
  hold=$!
  (cd "${GUARD_DIR:-.}" && env -i PATH="$PATH" HOME="$home" "$@" timeout 2 bash "$hooks/$guard" <"$fifo" >/dev/null 2>&1) || rc=$?
  kill "$hold" 2>/dev/null
  wait "$hold" 2>/dev/null
  RC=$rc
}

# Renew, status, the drain escalation and abort on one coordinator.
ren=$tmp/renew.json
cat >"$ren" <<'JSON'
{
  "L-1": { "state": "active", "draining": false, "generation": 3,
           "started_at": "2020-01-01T00:00:00Z", "cancel_count": 2, "slice": "wave-9" }
}
JSON
as_thread "$ren" L-1 status >"$tmp/status-1"
check "status: prints the state" grep -qx 'state: active' "$tmp/status-1"
check "status: prints the cancel count" grep -qx 'cancel_count: 2' "$tmp/status-1"
check "status: prints the age" grep -q '^age_seconds: [0-9]' "$tmp/status-1"
check "status: an old shift is due for rotation" grep -qx 'ROTATE_DUE: age>=6h' "$tmp/status-1"
refuses "status: an unregistered thread is refused" as_thread "$ren" nobody status
as_thread "$ren" L-1 renew >"$tmp/packet" 2>&1
check "renew: prints a recovery packet for the thread" grep -qE 'thread: +L-1' "$tmp/packet"
check "renew: the recovery packet is at most 10 lines" test "$(wc -l <"$tmp/packet")" -le 10
check "renew: bumps the generation" jq -e '.["L-1"].generation == 4' "$ren"
check "renew: keeps started_at, the shift start" jq -e '.["L-1"].started_at == "2020-01-01T00:00:00Z"' "$ren"
check "renew: keeps cancel_count and slice" jq -e '.["L-1"].cancel_count == 2 and .["L-1"].slice == "wave-9"' "$ren"
check "renew: keeps the coordinator active" jq -e '.["L-1"].state == "active" and .["L-1"].draining == false' "$ren"
as_thread "$ren" L-1 status >"$tmp/status-2"
check "status: a renew does not hide an overdue shift" grep -qx 'ROTATE_DUE: age>=6h' "$tmp/status-2"
check "coordinator add: re-registering an enrolled thread succeeds" as_thread "$ren" L-1 coordinator add L-1
check "coordinator add: re-registering keeps started_at" jq -e '.["L-1"].started_at == "2020-01-01T00:00:00Z"' "$ren"
# A genuinely fresh registration is a new shift start, so it is not due for rotation.
fresh=$tmp/fresh-registration.json
printf '{}\n' >"$fresh"
check "coordinator add: a fresh registration succeeds" as_thread "$fresh" F-1 coordinator add F-1
as_thread "$fresh" F-1 status >"$tmp/status-fresh"
check "status: a fresh registration is not due for rotation" grep -qx 'ROTATE_DUE: no' "$tmp/status-fresh"
# status_fails <name> <stderr pattern> <registry>: status must exit 1 with that message.
status_fails() {
  local name=$1 pat=$2 reg=$3 rc=0
  as_thread "$reg" T-9 status >/dev/null 2>"$tmp/status-err" || rc=$?
  if [ "$rc" -eq 1 ] && grep -q -- "$pat" "$tmp/status-err"; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    echo "FAIL: $name -- exit $rc: $(cat "$tmp/status-err")"
  fi
}
# A confirmed absent registry, an unusable one and a valid one without the thread are
# three different answers. Only the first and third mean "unregistered".
status_fails "status: an absent registry is reported as absent" "no coordinator registry at" "$tmp/absent-registry.json"
printf '{"T-9": ' >"$tmp/broken-registry.json"
status_fails "status: a registry that does not parse is reported as unreadable" \
  "cannot read or parse the coordinator registry" "$tmp/broken-registry.json"
mkdir "$tmp/dir-registry.json"
status_fails "status: a registry that is a directory is reported as unreadable" \
  "cannot read or parse the coordinator registry" "$tmp/dir-registry.json"
status_fails "status: a valid registry without the thread says not registered" \
  "thread T-9 is not registered" "$ren"
printf '{"T-9": {"state": "retired", "draining": true, "retired_at": "2020-01-01T00:00:00Z"}}\n' \
  >"$tmp/retired-registry.json"
as_thread "$tmp/retired-registry.json" T-9 status >"$tmp/status-retired" 2>&1
check "status: a retired thread exits 0" as_thread "$tmp/retired-registry.json" T-9 status
check "status: a retired thread prints its state" grep -qx 'state: retired' "$tmp/status-retired"
as_thread "$ren" L-1 drain M-ESC --cancelled >"$tmp/drain-esc" 2>&1
check "drain: prints the drain deadline" grep -q '^drain_deadline: ' "$tmp/drain-esc"
check "drain: escalates an owner whose shifts keep getting cancelled" grep -q '^ESCALATE_OWNER' "$tmp/drain-esc"
check "drain: counts the cancellation" jq -e '.["L-1"].cancel_count == 3' "$ren"
check "drain: records the marker and the draining state" jq -e '.["L-1"].handoff_marker == "M-ESC" and .["L-1"].state == "draining"' "$ren"
refuses "renew: refused while draining" as_thread "$ren" L-1 renew
as_thread "$ren" L-1 abort M-ESC >/dev/null 2>&1
check "abort: the escalated owner resumes as active" jq -e '.["L-1"].state == "active" and (.["L-1"] | has("handoff_marker") | not)' "$ren"
check "lock: no lock directory is left behind" test ! -e "$ren.lock"

# Retire: the active coordinator ends its shift itself. It is refused unless the id is its
# own thread, both confirmation flags are given, and no worker or review entry is registered.
# retire_as <coordinator-registry> <worker-registry> <review-registry> <thread-id> <args...>
retire_as() {
  local coord=$1 wk=$2 rv=$3 thread=$4
  shift 4
  env -i PATH="$PATH" HOME="$home" PLAYBOOK_COORDINATOR_REGISTRY="$coord" \
    PLAYBOOK_WORKER_REGISTRY="$wk" PLAYBOOK_REVIEW_REGISTRY="$rv" T3CODE_THREAD_ID="$thread" \
    bash "$hooks/playbook-registry.sh" "$@"
}
rt=$tmp/retire-coord.json
rw=$tmp/retire-workers.json
rr=$tmp/retire-reviews.json
cat >"$rt" <<'JSON'
{
  "T-1": { "state": "active", "draining": false, "generation": 2,
           "started_at": "2020-01-01T00:00:00Z", "cancel_count": 0, "slice": "wave-r" },
  "T-2": { "state": "active", "draining": false, "generation": 1,
           "started_at": "2020-01-01T00:00:00Z", "cancel_count": 0, "slice": "wave-x" }
}
JSON
echo '{}' >"$rw"
echo '{}' >"$rr"
refuses "retire: refused without the confirmation flags" \
  retire_as "$rt" "$rw" "$rr" T-1 coordinator retire T-1
refuses "retire: refused with only one of the two flags" \
  retire_as "$rt" "$rw" "$rr" T-1 coordinator retire T-1 --confirm-no-children
refuses "retire: refused for another coordinator's thread" \
  retire_as "$rt" "$rw" "$rr" T-1 coordinator retire T-2 --confirm-no-children --confirm-no-publishes
refuses "retire: refused for an unknown option" \
  retire_as "$rt" "$rw" "$rr" T-1 coordinator retire T-1 --force
echo '{"branch:feat/live":{"branch":"feat/live"}}' >"$rw"
refuses "retire: refused while a worker child is registered" \
  retire_as "$rt" "$rw" "$rr" T-1 coordinator retire T-1 --confirm-no-children --confirm-no-publishes
echo '{}' >"$rw"
echo '{"review/9-abc1234":{"snapshot_root":"/nowhere"}}' >"$rr"
refuses "retire: refused while a reviewer child is registered" \
  retire_as "$rt" "$rw" "$rr" T-1 coordinator retire T-1 --confirm-no-children --confirm-no-publishes
echo '{}' >"$rr"
# retire_exit <args...>: retire_as must exit 1 (refused), not 0.
retire_exit() {
  local rc=0
  retire_as "$@" >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 1 ]
}
# An empty or non-object child registry is unknown state, never "no children": retire exits 1
# and the coordinator stays registered and active.
: >"$rw"
check "retire: a zero-byte worker registry exits 1" \
  retire_exit "$rt" "$rw" "$rr" T-1 coordinator retire T-1 --confirm-no-children --confirm-no-publishes
echo '[]' >"$rw"
check "retire: a JSON array worker registry exits 1" \
  retire_exit "$rt" "$rw" "$rr" T-1 coordinator retire T-1 --confirm-no-children --confirm-no-publishes
echo '{}' >"$rw"
: >"$rr"
check "retire: a zero-byte review registry exits 1" \
  retire_exit "$rt" "$rw" "$rr" T-1 coordinator retire T-1 --confirm-no-children --confirm-no-publishes
echo '[]' >"$rr"
check "retire: a JSON array review registry exits 1" \
  retire_exit "$rt" "$rw" "$rr" T-1 coordinator retire T-1 --confirm-no-children --confirm-no-publishes
check "retire: the refused retires leave the coordinator registered and active" \
  jq -e '.["T-1"].state == "active"' "$rt"
echo '{}' >"$rr"
check "retire: an active coordinator with no registered children retires" \
  retire_as "$rt" "$rw" "$rr" T-1 coordinator retire T-1 --confirm-no-children --confirm-no-publishes
check "retire: the entry is retired and timestamped" \
  jq -e '.["T-1"].state == "retired" and (.["T-1"] | has("retired_at"))' "$rt"
check "retire: keeps the other coordinator active" jq -e '.["T-2"].state == "active"' "$rt"
check "retire: a second retire is a no-op" \
  retire_as "$rt" "$rw" "$rr" T-1 coordinator retire T-1 --confirm-no-children --confirm-no-publishes
check "retire: no lock directory is left behind" test ! -e "$rt.lock"

# Guard: a coordinator may retire only its own thread. A retired one runs nothing but reads.
rg=$tmp/retire-guard.json
cp "$rt" "$rg"
jq '.["T-1"] = {state: "active", draining: false, generation: 2, started_at: "2020-01-01T00:00:00Z", cancel_count: 0, record_host: "github.com", record_repo: "o/r", shift_issue: 7, slice: "S-7"}
    | .["T-2"] = {state: "active", draining: false, generation: 1, started_at: "2020-01-01T00:00:00Z", cancel_count: 0}' \
  "$rg" >"$tmp/retire-guard.tmp" && mv "$tmp/retire-guard.tmp" "$rg"
rg_t1=(PLAYBOOK_COORDINATOR_REGISTRY="$rg" T3CODE_THREAD_ID=T-1)
rg_ret=$tmp/retire-guard-retired.json
jq '.["T-1"].state = "retired"' "$rg" >"$rg_ret"
expect_allow "retire guard: an active coordinator may retire its own thread" "$COORD" \
  "$(bash_call 'playbook-registry.sh coordinator retire T-1 --confirm-no-children --confirm-no-publishes')" "${rg_t1[@]}"
expect_deny "retire guard: an active coordinator may not retire another thread" "$COORD" \
  "$(bash_call 'playbook-registry.sh coordinator retire T-2 --confirm-no-children --confirm-no-publishes')" "${rg_t1[@]}"
expect_deny "retire guard: a retired coordinator may not retire again" "$COORD" \
  "$(bash_call 'playbook-registry.sh coordinator retire T-1 --confirm-no-children --confirm-no-publishes')" \
  PLAYBOOK_COORDINATOR_REGISTRY="$rg_ret" T3CODE_THREAD_ID=T-1

# Shift end (rotation.md, step 3): the final record is posted while the coordinator is still
# active, retire is the terminal step, and a retired coordinator then runs teardown and reads only.
rend=$tmp/retire-end.json
rend_env=(PLAYBOOK_COORDINATOR_REGISTRY="$rend" T3CODE_THREAD_ID=T-1)
cp "$rg" "$rend"
expect_allow "shift end: the final record is posted while the coordinator is active" "$COORD" \
  "$(bash_call 'gh issue comment 7 -R github.com/o/r --body "Shift ended: 2020-01-01T00:00:00+00:00"')" "${rend_env[@]}"
# The final record through the registry, the path the guard allows for a record (body on stdin).
expect_allow "shift end: the final record goes through record shift-comment while the coordinator is active" "$COORD" \
  "$(bash_call 'playbook-registry.sh record shift-comment o/r#7')" "${rend_env[@]}"
check "shift end: the retire is accepted after the record" \
  retire_as "$rend" "$rw" "$rr" T-1 coordinator retire T-1 --confirm-no-children --confirm-no-publishes
check "shift end: the entry is retired" jq -e '.["T-1"].state == "retired"' "$rend"
expect_allow "shift end: the retired coordinator may unwatch a PR" "$COORD" \
  "$(tool_call mcp__t3-code__unwatch_pull_request '{"number":7}')" "${rend_env[@]}"
expect_allow "shift end: the retired coordinator may delete its heartbeat" "$COORD" \
  "$(tool_call mcp__t3-code__delete_scheduled_task '{"id":"hb-1"}')" "${rend_env[@]}"
expect_allow "shift end: the retired coordinator may read its status" "$COORD" \
  "$(bash_call 'playbook-registry.sh status T-1')" "${rend_env[@]}"
expect_deny "shift end: a retired coordinator may not post the record after retire" "$COORD" \
  "$(bash_call 'gh issue comment 7 --body x')" "${rend_env[@]}"
expect_deny "shift end: a retired coordinator runs no ordinary shell" "$COORD" \
  "$(bash_call 'gh pr merge 7')" "${rend_env[@]}"
expect_deny "shift end: a retired coordinator may not dispatch work" "$COORD" \
  "$(tool_call mcp__t3-code__delegate_task '{"message":"x"}')" "${rend_env[@]}"

# Shift end, refused: a registered worker blocks the retire, so the coordinator stays active and
# the pass posts a correcting record without Shift ended (rotation.md, step 3).
rwk=$tmp/retire-end-workers.json
echo '{"branch:feat/live":{"branch":"feat/live"}}' >"$rwk"
rrefuse=$tmp/retire-end-refused.json
cp "$rg" "$rrefuse"
refuses "shift end: a retire is refused while a worker is registered" \
  retire_as "$rrefuse" "$rwk" "$rr" T-1 coordinator retire T-1 --confirm-no-children --confirm-no-publishes
check "shift end: the refused coordinator stays active" jq -e '.["T-1"].state == "active"' "$rrefuse"
expect_allow "shift end: the active coordinator may post the correcting record" "$COORD" \
  "$(bash_call 'gh issue comment 7 -R github.com/o/r --body "Shift record for the slice, without an end"')" \
  PLAYBOOK_COORDINATOR_REGISTRY="$rrefuse" T3CODE_THREAD_ID=T-1
# The correcting record through the registry, while the coordinator stays active.
expect_allow "shift end: the correcting record goes through record shift-comment while the coordinator is active" "$COORD" \
  "$(bash_call 'playbook-registry.sh record shift-comment o/r#7')" \
  PLAYBOOK_COORDINATOR_REGISTRY="$rrefuse" T3CODE_THREAD_ID=T-1

# Expansion (segment_allowed runs expansion_free first for gh, the registry, the publish broker,
# sudo, git, rg and the screened tools). A word the shell expands is a different argv from the one
# the guard reads, so an active coordinator's shell refuses it. Quoted text stays allowed.
expect_deny "expansion: an issue comment body from an unquoted variable is refused" "$COORD" \
  "$(bash_call 'gh issue comment 7 -R github.com/o/r --body $X')" "${rg_t1[@]}"
expect_deny "expansion: an issue comment body from a double-quoted variable is refused" "$COORD" \
  "$(bash_call 'gh issue comment 7 -R github.com/o/r --body "$X"')" "${rg_t1[@]}"
expect_deny "expansion: an issue comment body from a command substitution is refused" "$COORD" \
  "$(bash_call 'gh issue comment 7 -R github.com/o/r --body "$(printf "Shift record | x")"')" "${rg_t1[@]}"
expect_deny "expansion: an issue comment body in backticks is refused" "$COORD" \
  "$(bash_call 'gh issue comment 7 -R github.com/o/r --body "`printf "Shift record | x"`"')" "${rg_t1[@]}"
expect_deny "expansion: an issue comment body in double quotes with an ANSI-C look-alike is refused" "$COORD" \
  "$(bash_call "gh issue comment 7 -R github.com/o/r --body \"\$'Shift record | x'\"")" "${rg_t1[@]}"
expect_deny "expansion: an issue comment body with a glob is refused" "$COORD" \
  "$(bash_call 'gh issue comment 7 -R github.com/o/r --body Shift*')" "${rg_t1[@]}"
expect_deny "expansion: an issue comment body with a brace list is refused" "$COORD" \
  "$(bash_call 'gh issue comment 7 -R github.com/o/r --body {Shift,x}')" "${rg_t1[@]}"
expect_deny "expansion: an issue number from a variable is refused" "$COORD" \
  "$(bash_call 'gh issue comment $N -R github.com/o/r --body x')" "${rg_t1[@]}"
expect_deny "expansion: a repository from a variable is refused" "$COORD" \
  "$(bash_call 'gh issue comment 7 -R $R --body x')" "${rg_t1[@]}"
expect_deny "a quoted record prefix is still refused by the prefix check" "$COORD" \
  "$(bash_call "gh issue comment 7 -R github.com/o/r --body 'Shift record | x'")" "${rg_t1[@]}"
expect_deny "expansion: a record target with a glob is refused" "$COORD" \
  "$(bash_call 'playbook-registry.sh record shift-comment o/r#*')" "${rg_t1[@]}"
expect_deny "expansion: a record target with a brace list is refused" "$COORD" \
  "$(bash_call 'playbook-registry.sh record shift-comment o/r#{7,8}')" "${rg_t1[@]}"
expect_deny "expansion: a record target from a variable is refused" "$COORD" \
  "$(bash_call 'playbook-registry.sh record shift-comment o/r#$N')" "${rg_t1[@]}"
expect_deny "expansion: a gh pr view with a variable number is refused" "$COORD" \
  "$(bash_call 'gh pr view $N')" "${rg_t1[@]}"
expect_deny "expansion: a gh api path with a brace is refused" "$COORD" \
  "$(bash_call 'gh api repos/o/r/issues/{7}')" "${rg_t1[@]}"
expect_deny "expansion: an rg option from a variable is refused" "$COORD" \
  "$(bash_call 'rg --pre$E x .')" "${rg_t1[@]}"
expect_deny "expansion: a read-only git option from a variable is refused" "$COORD" \
  "$(bash_call 'git log --output$X')" "${rg_t1[@]}"
expect_deny "expansion: a worktree path from a variable is refused" "$COORD" \
  "$(bash_call 'git -c core.hooksPath=/dev/null worktree add --detach $P 0123456789012345678901234567890123456789')" "${rg_t1[@]}"
expect_deny "expansion: a publish broker argument from a variable is refused" "$COORD" \
  "$(bash_call 'publish-broker status $X')" "${rg_t1[@]}"
expect_deny "expansion: a sudo broker from a variable is refused" "$COORD" \
  "$(bash_call 'sudo -n -u publisher "$B" status')" "${rg_t1[@]}"
expect_deny "expansion: a tilde at the start of a git path is refused, since the shell expands it" "$COORD" \
  "$(bash_call 'git log ~/x')" "${rg_t1[@]}"
expect_deny "expansion: a coordinator remove with a variable thread is refused" "$COORD" \
  "$(bash_call 'playbook-registry.sh coordinator remove $X')" "${rg_t1[@]}"
expect_allow "expansion: a quoted literal dollar in a record body is allowed" "$COORD" \
  "$(bash_call "gh issue comment 7 -R github.com/o/r --body 'Notice | literal \$X'")" "${rg_t1[@]}"
expect_allow "expansion: a dollar followed by a space in a double-quoted body is allowed" "$COORD" \
  "$(bash_call 'gh issue comment 7 -R github.com/o/r --body "Notice | ok $ 5"')" "${rg_t1[@]}"
expect_allow "expansion: a read-only git status with the hooks path off is allowed" "$COORD" \
  "$(bash_call 'git -c core.hooksPath=/dev/null status --short')" "${rg_t1[@]}"

# t3_thread_wait is closed for a coordinator (the wakeup path replaces a wait loop). The deny reason
# names the wakeup or notification path, so the coordinator knows what to do instead.
run_guard "$COORD" "$(tool_call mcp__t3-code__t3_thread_wait '{"threadId":"T-2"}')" "${rg_t1[@]}"
check "wait: t3_thread_wait is refused for a coordinator" test "$RC" -eq 2
check "wait: the deny reason says to end the turn" bash -c 'jq -r ".hookSpecificOutput.permissionDecisionReason" <<<"$1" | grep -q -F -- "End the turn instead"' _ "$OUT"
check "wait: the deny reason names the wakeup or notification path" bash -c 'jq -r ".hookSpecificOutput.permissionDecisionReason" <<<"$1" | grep -q -F -- "arrives as a wakeup or notification"' _ "$OUT"

# Full flow: drain -> bind-candidate -> candidate -> takeover -> retired.
flow=$tmp/flow.json
flow_p=(PLAYBOOK_COORDINATOR_REGISTRY="$flow" T3CODE_THREAD_ID=P)
flow_c=(PLAYBOOK_COORDINATOR_REGISTRY="$flow" T3CODE_THREAD_ID=C)
check "flow: the operator registers the predecessor P" as_thread "$flow" operator coordinator add P wave-f
check "flow: P drains under marker M-FLOW" as_thread "$flow" P drain M-FLOW
expect_deny "flow: draining P cannot message an unbound candidate" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_send '{"threadId":"C","prompt":"go"}')" "${flow_p[@]}"
expect_deny "flow: draining P cannot send its own renewal packet, so a rotation never resends while draining" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_send '{"threadId":"P","message":"Renewal P"}')" "${flow_p[@]}"
expect_deny "flow: draining P cannot run a recurring schedule" "$COORD" \
  "$(tool_call mcp__t3-code__schedule_task '{"schedule":{"type":"cron","expr":"0 * * * *"},"prompt":"M-FLOW"}')" "${flow_p[@]}"
expect_deny "flow: draining P cannot run a one-shot schedule without the marker" "$COORD" \
  "$(tool_call mcp__t3-code__schedule_task '{"schedule":{"type":"once","at":"2030-01-01T00:00:00Z"},"prompt":"check"}')" "${flow_p[@]}"
expect_allow "flow: draining P may schedule a one-shot that carries the marker" "$COORD" \
  "$(tool_call mcp__t3-code__schedule_task '{"schedule":{"type":"once","at":"2030-01-01T00:00:00Z"},"prompt":"resume M-FLOW"}')" "${flow_p[@]}"
expect_deny "flow: draining P cannot run a scheduled task now" "$COORD" \
  "$(tool_call mcp__t3-code__run_scheduled_task_now '{"id":"t1"}')" "${flow_p[@]}"
expect_deny "flow: draining P cannot queue work" "$COORD" \
  "$(tool_call mcp__t3-code__t3_queue '{"prompt":"x"}')" "${flow_p[@]}"
expect_deny "flow: draining P cannot publish" "$COORD" \
  "$(bash_call 'publish-broker publish --branch feature/x')" "${flow_p[@]}"
expect_allow "flow: draining P may check broker status" "$COORD" \
  "$(bash_call 'publish-broker status')" "${flow_p[@]}"
expect_deny "flow: draining P cannot renew" "$COORD" "$(bash_call 'playbook-registry.sh renew')" "${flow_p[@]}"
expect_allow "flow: draining P may read its status" "$COORD" \
  "$(bash_call 'playbook-registry.sh status')" "${flow_p[@]}"
check "flow: P binds C as its candidate" as_thread "$flow" P bind-candidate C
expect_allow "flow: draining P may message the bound candidate" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_send '{"threadId":"C","prompt":"take over M-FLOW"}')" "${flow_p[@]}"
expect_deny "flow: draining P still cannot message anyone else" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_send '{"threadId":"X","prompt":"hi"}')" "${flow_p[@]}"
expect_deny "flow: candidate C cannot dispatch delegate_task" "$COORD" \
  "$(tool_call mcp__t3-code__delegate_task '{"prompt":"x"}')" "${flow_c[@]}"
expect_deny "flow: candidate C cannot spawn an Agent" "$COORD" "$(tool_call Agent '{"prompt":"x"}')" "${flow_c[@]}"
expect_deny "flow: candidate C cannot launch threads" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_launch '{"prompt":"HANDOFF"}')" "${flow_c[@]}"
expect_deny "flow: candidate C cannot send messages" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_send '{"threadId":"P","prompt":"x"}')" "${flow_c[@]}"
expect_deny "flow: candidate C cannot run a scheduled task now" "$COORD" \
  "$(tool_call mcp__t3-code__run_scheduled_task_now '{"id":"t1"}')" "${flow_c[@]}"
expect_deny "flow: candidate C cannot queue work" "$COORD" "$(tool_call mcp__t3-code__t3_queue '{}')" "${flow_c[@]}"
expect_deny "flow: candidate C cannot publish" "$COORD" "$(bash_call 'publish-broker publish x')" "${flow_c[@]}"
expect_deny "flow: candidate C cannot drain" "$COORD" "$(bash_call 'playbook-registry.sh drain M-X')" "${flow_c[@]}"
expect_deny "flow: candidate C cannot bind a candidate" "$COORD" \
  "$(bash_call 'playbook-registry.sh bind-candidate Z')" "${flow_c[@]}"
expect_deny "flow: candidate C cannot abort" "$COORD" "$(bash_call 'playbook-registry.sh abort M-FLOW')" "${flow_c[@]}"
expect_deny "flow: candidate C cannot renew" "$COORD" "$(bash_call 'playbook-registry.sh renew')" "${flow_c[@]}"
expect_deny "flow: candidate C cannot add coordinators" "$COORD" \
  "$(bash_call 'playbook-registry.sh coordinator add Z')" "${flow_c[@]}"
expect_deny "flow: candidate C cannot write review entries" "$COORD" \
  "$(bash_call 'playbook-registry.sh review add r /tmp')" "${flow_c[@]}"
expect_deny "flow: candidate C cannot write worker entries" "$COORD" \
  "$(bash_call 'playbook-registry.sh worker add w /tmp')" "${flow_c[@]}"
expect_allow "flow: candidate C may take over" "$COORD" \
  "$(bash_call 'playbook-registry.sh takeover P M-FLOW')" "${flow_c[@]}"
expect_allow "flow: candidate C may read the registry" "$COORD" \
  "$(bash_call 'playbook-registry.sh show coordinator')" "${flow_c[@]}"
expect_allow "flow: candidate C may read files" "$COORD" "$(tool_call Read '{"file_path":"/repo/a"}')" "${flow_c[@]}"
expect_allow "flow: candidate C may watch a PR" "$COORD" \
  "$(tool_call mcp__t3-code__watch_pull_request '{"number":1}')" "${flow_c[@]}"
expect_allow "flow: candidate C may read a thread" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_read '{"threadId":"P"}')" "${flow_c[@]}"
check "flow: C takes over from P atomically" as_thread "$flow" C takeover P M-FLOW
check "flow: C is active at generation 2 with P as predecessor" \
  jq -e '.C.state == "active" and .C.generation == 2 and .C.predecessor == "P"' "$flow"
check "flow: P is retired and names C as successor" \
  jq -e '.P.state == "retired" and .P.draining == true and .P.successor == "C"' "$flow"
check "flow: replaying the takeover succeeds" as_thread "$flow" C takeover P M-FLOW
check "flow: the replay keeps the generation" jq -e '.C.generation == 2' "$flow"
refuses "flow: the retired P cannot abort after takeover" as_thread "$flow" P abort M-FLOW
expect_deny "flow: retired P cannot dispatch" "$COORD" \
  "$(tool_call mcp__t3-code__delegate_task '{"prompt":"x"}')" "${flow_p[@]}"
expect_deny "flow: retired P cannot send messages" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_send '{"threadId":"C","prompt":"x"}')" "${flow_p[@]}"
expect_deny "flow: retired P cannot organize threads" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_organize '{"threadId":"C"}')" "${flow_p[@]}"
expect_deny "flow: retired P cannot launch threads" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_launch '{"prompt":"M-FLOW"}')" "${flow_p[@]}"
expect_deny "flow: retired P cannot schedule" "$COORD" \
  "$(tool_call mcp__t3-code__schedule_task '{"schedule":{"type":"once"},"prompt":"M-FLOW"}')" "${flow_p[@]}"
expect_deny "flow: retired P cannot publish" "$COORD" "$(bash_call 'publish-broker publish x')" "${flow_p[@]}"
expect_deny "flow: retired P cannot run ordinary shell" "$COORD" "$(bash_call 'ls')" "${flow_p[@]}"
expect_deny "flow: retired P cannot drain again" "$COORD" \
  "$(bash_call 'playbook-registry.sh drain M-X')" "${flow_p[@]}"
expect_deny "flow: retired P cannot take over again" "$COORD" \
  "$(bash_call 'playbook-registry.sh takeover C M-FLOW')" "${flow_p[@]}"
expect_allow "flow: retired P may unwatch a PR" "$COORD" \
  "$(tool_call mcp__t3-code__unwatch_pull_request '{"number":1}')" "${flow_p[@]}"
expect_allow "flow: retired P may delete a scheduled task" "$COORD" \
  "$(tool_call mcp__t3-code__delete_scheduled_task '{"id":"t1"}')" "${flow_p[@]}"
expect_allow "flow: retired P may read its status" "$COORD" \
  "$(bash_call 'playbook-registry.sh status P')" "${flow_p[@]}"
expect_allow "flow: retired P may show the registry" "$COORD" \
  "$(bash_call 'playbook-registry.sh show coordinator')" "${flow_p[@]}"
expect_allow "flow: the new active C may dispatch" "$COORD" \
  "$(tool_call mcp__t3-code__delegate_task '{"prompt":"x"}')" "${flow_c[@]}"
expect_deny "flow: active C cannot remove the retired P" "$COORD" \
  "$(bash_call 'playbook-registry.sh coordinator remove P')" "${flow_c[@]}"
expect_allow "flow: active C may remove an entry that is not retired" "$COORD" \
  "$(bash_call 'playbook-registry.sh coordinator remove Z')" "${flow_c[@]}"
check "lock: no lock directory is left after the flow" test ! -e "$flow.lock"

# Abort: the draining coordinator resumes, the candidate is retired and kept.
ab=$tmp/abort.json
check "abort: the operator registers Q" as_thread "$ab" operator coordinator add Q wave-q
check "abort: Q drains under M-AB" as_thread "$ab" Q drain M-AB
expect_allow "draining: coordinator may record --cancelled while draining" "$COORD" \
  "$(bash_call 'playbook-registry.sh drain M-AB --cancelled')" PLAYBOOK_COORDINATOR_REGISTRY="$ab" T3CODE_THREAD_ID=Q
check "abort: Q binds R as candidate" as_thread "$ab" Q bind-candidate R
refuses "abort: a wrong marker is refused" as_thread "$ab" Q abort M-WRONG
check "abort: the right marker restores Q" as_thread "$ab" Q abort M-AB
check "abort: Q is active with no marker or candidate left" \
  jq -e '.Q.state == "active" and .Q.draining == false and (.Q | has("handoff_marker") | not) and (.Q | has("candidate") | not)' "$ab"
check "abort: the bound candidate is retired, not deleted" jq -e '.R.state == "retired" and .R.draining == true' "$ab"
refuses "abort: the retired candidate cannot take over" as_thread "$ab" R takeover Q M-AB
expect_allow "abort: Q dispatches again" "$COORD" "$(tool_call mcp__t3-code__delegate_task '{"prompt":"x"}')" \
  PLAYBOOK_COORDINATOR_REGISTRY="$ab" T3CODE_THREAD_ID=Q
expect_deny "abort: the retired candidate R is inert" "$COORD" \
  "$(tool_call mcp__t3-code__delegate_task '{"prompt":"x"}')" PLAYBOOK_COORDINATOR_REGISTRY="$ab" T3CODE_THREAD_ID=R

# One owner per slice: a takeover is refused while another coordinator owns the slice.
sl=$tmp/slice.json
# Two active owners of one slice cannot be enrolled any more (see the slice check below),
# so this state is written directly: the takeover guard must still refuse it.
cat >"$sl" <<'JSON'
{ "S-live": { "state": "active", "draining": false, "generation": 1, "started_at": "2020-01-01T00:00:00Z", "cancel_count": 0, "slice": "wave-s" },
  "S-old": { "state": "active", "draining": false, "generation": 1, "started_at": "2020-01-01T00:00:00Z", "cancel_count": 0, "slice": "wave-s" } }
JSON
as_thread "$sl" S-old drain M-SL
as_thread "$sl" S-old bind-candidate S-new
refuses "takeover: refused while another coordinator owns the slice" as_thread "$sl" S-new takeover S-old M-SL
check "takeover: the refused candidate stays a candidate" jq -e '.["S-new"].state == "candidate"' "$sl"

# ── Worker registry, bound pushes and the inactive guards ─────────────
wreg=$tmp/workers.json
check "worker: add records the realpath and branch" \
  env -i PATH="$PATH" HOME="$home" PLAYBOOK_WORKER_REGISTRY="$wreg" \
  bash "$hooks/playbook-registry.sh" worker add w-1 "$wt" feature/x
check "worker: the entry holds the worktree and branch" \
  jq -e --arg wt "$(realpath "$wt")" '.["w-1"].worktree == $wt and .["w-1"].branch == "feature/x"' "$wreg"
wreg_env=(PLAYBOOK_WORKER_REGISTRY="$wreg" T3CODE_THREAD_ID=w-1)
expect_allow "worker (registry): edit inside the registered worktree" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$wt/src/a.rs\"}")" "${wreg_env[@]}"
expect_deny "worker (registry): edit outside the registered worktree" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/x\"}")" "${wreg_env[@]}"
expect_deny "worker (registry): the entry branch cannot push main" "$WORKER" \
  "$(bash_call "git -C $wt push origin main")" "${wreg_env[@]}"
expect_allow "worker (registry): the entry branch can be pushed" "$WORKER" \
  "$(bash_call "git -C $wt push origin feature/x")" "${wreg_env[@]}"
expect_deny "worker: the environment worktree wins over the registry entry" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$wt/src/a.rs\"}")" "${wreg_env[@]}" PLAYBOOK_WORKER_WORKTREE="$wt_main"
expect_deny "worker (bound main): pushing main is refused" "$WORKER" \
  "$(bash_call 'git -C $PLAYBOOK_WORKER_WORKTREE push origin main')" \
  PLAYBOOK_WORKER_WORKTREE="$wt_main" PLAYBOOK_WORKER_BRANCH=main
expect_deny "worker (bound main): HEAD on main is refused" "$WORKER" \
  "$(bash_call 'git -C $PLAYBOOK_WORKER_WORKTREE push origin HEAD')" \
  PLAYBOOK_WORKER_WORKTREE="$wt_main" PLAYBOOK_WORKER_BRANCH=main
expect_deny "worker (bound feature): a protected branch is refused even when it is the bound one" "$WORKER" \
  "$(bash_call 'git -C $PLAYBOOK_WORKER_WORKTREE push origin feature/x')" \
  PLAYBOOK_WORKER_WORKTREE="$wt" PLAYBOOK_WORKER_BRANCH=feature/x PLAYBOOK_PROTECTED_BRANCHES="feature/x main"
open_stdin_guard "$WORKER" PLAYBOOK_WORKER_REGISTRY="$wreg" T3CODE_THREAD_ID=unlisted
if [ "$RC" -eq 0 ]; then
  pass=$((pass + 1))
else
  fail=$((fail + 1))
  echo "FAIL: worker: an inactive guard must exit before reading stdin (rc $RC)"
fi
open_stdin_guard "$COORD" PLAYBOOK_COORDINATOR_REGISTRY="$tmp/coordinators.json" T3CODE_THREAD_ID=someone-else
if [ "$RC" -eq 0 ]; then
  pass=$((pass + 1))
else
  fail=$((fail + 1))
  echo "FAIL: coord: an unlisted thread must exit before reading stdin (rc $RC)"
fi

# ── Review snapshots: base/, removal and cleanup ───────────────────────
root_b=$(registry bash "$hooks/playbook-registry.sh" review snapshot --with-base rev-base "$src" "$snap_base" "$snap_head" 2>"$tmp/check-err") || root_b=""
check "snapshot --with-base: built and registered" test -n "$root_b"
check "snapshot --with-base: tree/ holds the head commit" grep -qx two "$root_b/tree/a.txt"
check "snapshot --with-base: base/ holds the base commit" grep -qx one "$root_b/base/a.txt"
check "snapshot --with-base: the registry names the one root" \
  jq -e --arg r "$root_b" '.["rev-base"].snapshot_root == $r and (.["rev-base"].package_id | length > 0)' "$reviews_reg"
expect_allow "reviewer: reads tree/ under the same root" "$REVIEWER" \
  "$(tool_call Read "{\"file_path\":\"$root_b/tree/a.txt\"}")" "${regenv[@]}" T3CODE_THREAD_ID=rev-base
expect_allow "reviewer: reads base/ under the same root" "$REVIEWER" \
  "$(tool_call Read "{\"file_path\":\"$root_b/base/a.txt\"}")" "${regenv[@]}" T3CODE_THREAD_ID=rev-base
expect_deny "reviewer: base/ does not widen the root" "$REVIEWER" \
  "$(tool_call Read "{\"file_path\":\"$root_b/../outside/x\"}")" "${regenv[@]}" T3CODE_THREAD_ID=rev-base

git clone -q --bare "$src" "$tmp/remote.git"
root_f=$(registry bash "$hooks/playbook-registry.sh" review snapshot --fetch "$tmp/remote.git" main rev-fetch "$src" "$snap_base" "$snap_head" 2>"$tmp/check-err") || root_f=""
check "snapshot --fetch: fetches the ref, then builds the snapshot" test -f "$root_f/tree/a.txt"
check "review remove: unregisters the --fetch snapshot" registry bash "$hooks/playbook-registry.sh" review remove rev-fetch
check "review remove: deletes the --fetch snapshot files" test ! -e "$root_f"

mkdir -p "$tmp/keep"
check "review add: a plain directory is registered" registry bash "$hooks/playbook-registry.sh" review add rev-keep "$tmp/keep"
check "review remove: a plain directory is left alone" registry bash "$hooks/playbook-registry.sh" review remove rev-keep
check "review remove: the plain directory still exists" test -d "$tmp/keep"

mkdir -p "$tmp/mismatch"
echo 'package_id=someone-else' >"$tmp/mismatch/.playbook-snapshot"
jq --arg r "$tmp/mismatch" '. + {"rev-mm": {snapshot_root: $r, package_id: "expected"}}' "$reviews_reg" >"$tmp/rv.json" \
  && mv -f -- "$tmp/rv.json" "$reviews_reg"
check "review remove: a snapshot with another package id is left alone" \
  registry bash "$hooks/playbook-registry.sh" review remove rev-mm
check "review remove: the mismatched snapshot still exists" test -f "$tmp/mismatch/.playbook-snapshot"

check "review remove: unregisters the --with-base snapshot" registry bash "$hooks/playbook-registry.sh" review remove rev-base
check "review remove: deletes the --with-base snapshot" test ! -e "$root_b"

gl=$tmp/gitlink-src
mkdir -p "$gl"
git -C "$gl" init -q -b main
git -C "$gl" config user.name fixture
git -C "$gl" config user.email fixture@example.invalid
git -C "$gl" config commit.gpgsign false
echo one >"$gl/a.txt"
git -C "$gl" add -A
git -C "$gl" commit -qm base
gl_base=$(git -C "$gl" rev-parse HEAD)
git -C "$gl" update-index --add --cacheinfo "160000,$(printf 'a%.0s' {1..40}),vendor"
git -C "$gl" commit -qm 'add submodule'
gl_head=$(git -C "$gl" rev-parse HEAD)
mkdir -p "$tmp/snaptmp"
refuses "snapshot: a submodule is refused" registry TMPDIR="$tmp/snaptmp" bash "$hooks/playbook-registry.sh" \
  review snapshot rev-gl "$gl" "$gl_base" "$gl_head"
check "snapshot: the refusal names the submodule" grep -q submodule "$tmp/refuse-err"
check "snapshot: a refused snapshot leaves nothing behind" test -z "$(ls -A "$tmp/snaptmp")"
check "snapshot: a refused snapshot is not registered" jq -e 'has("rev-gl") | not' "$reviews_reg"

# ── Coordinator self-enrollment ────────────────────────────────────────
# A thread that starts /orchestrate enrolls itself with `coordinator add`. The
# command adds restrictions only: an unregistered thread is unguarded before it
# runs, and an existing entry is left as it is, so enrolling never resets a
# candidate, draining or retired entry.
enroll=$tmp/enroll.json
echo '{}' >"$enroll"
expect_allow "self-enroll: an unlisted thread runs the enrollment unguarded" "$COORD" \
  "$(bash_call 'playbook-registry.sh coordinator add E-1 wave-e')" PLAYBOOK_COORDINATOR_REGISTRY="$enroll" T3CODE_THREAD_ID=E-1
expect_allow "self-enroll: before enrolling, Edit is not blocked" "$COORD" \
  "$(tool_call Edit '{"file_path":"/x"}')" PLAYBOOK_COORDINATOR_REGISTRY="$enroll" T3CODE_THREAD_ID=E-1
check "self-enroll: the thread registers as an active coordinator" as_thread "$enroll" E-1 coordinator add E-1 wave-e
check "self-enroll: the entry is active at generation 1 with its slice" \
  jq -e '.["E-1"].state == "active" and .["E-1"].generation == 1 and .["E-1"].slice == "wave-e"' "$enroll"
expect_deny "self-enroll: the enrolled thread is guarded on its next call" "$COORD" \
  "$(tool_call Edit '{"file_path":"/x"}')" PLAYBOOK_COORDINATOR_REGISTRY="$enroll" T3CODE_THREAD_ID=E-1
check "self-enroll: enrolling again changes nothing" as_thread "$enroll" E-1 coordinator add E-1 other
check "self-enroll: a repeat keeps the original slice" jq -e '.["E-1"].slice == "wave-e"' "$enroll"
expect_allow "self-enroll: the skill's startup line passes the active guard" "$COORD" \
  "$(bash_call 'playbook-registry.sh coordinator add "${PLAYBOOK_THREAD_ID:-$T3CODE_THREAD_ID}"')" \
  PLAYBOOK_COORDINATOR_REGISTRY="$enroll" T3CODE_THREAD_ID=E-1

states=$tmp/enroll-states.json
cat >"$tmp/enroll-states.src.json" <<'JSON'
{
  "E-cand": { "state": "candidate", "draining": false, "predecessor": "E-pred", "handoff_marker": "M-E", "slice": "wave-e", "generation": 2 },
  "E-drain": { "state": "draining", "draining": true, "handoff_marker": "M-D", "slice": "wave-d" },
  "E-ret": { "state": "retired", "draining": true, "successor": "E-new" }
}
JSON
cp "$tmp/enroll-states.src.json" "$states"
check "self-enroll: a candidate enrolling itself keeps its candidate state" \
  as_thread "$states" E-cand coordinator add E-cand wave-e
check "self-enroll: the candidate keeps its predecessor and marker" \
  jq -e '.["E-cand"].state == "candidate" and .["E-cand"].predecessor == "E-pred" and .["E-cand"].handoff_marker == "M-E"' "$states"
expect_deny "self-enroll: an enrolled candidate is still dispatch-disabled" "$COORD" \
  "$(tool_call mcp__t3-code__delegate_task '{"prompt":"x"}')" PLAYBOOK_COORDINATOR_REGISTRY="$states" T3CODE_THREAD_ID=E-cand
check "self-enroll: a draining shift enrolling itself keeps its drain" \
  as_thread "$states" E-drain coordinator add E-drain wave-d
check "self-enroll: the draining entry keeps its marker" \
  jq -e '.["E-drain"].state == "draining" and .["E-drain"].handoff_marker == "M-D"' "$states"
check "self-enroll: a retired entry enrolling itself stays retired" \
  as_thread "$states" E-ret coordinator add E-ret
check "self-enroll: the retired entry keeps its successor" \
  jq -e '.["E-ret"].state == "retired" and .["E-ret"].successor == "E-new"' "$states"
expect_deny "self-enroll: an enrolled retired entry is still inert" "$COORD" \
  "$(tool_call mcp__t3-code__delegate_task '{"prompt":"x"}')" PLAYBOOK_COORDINATOR_REGISTRY="$states" T3CODE_THREAD_ID=E-ret

# ── Path registrations: bound before launch, matched by session directory ──
# A worktree or snapshot root is registered before its child is launched into it.
# The guards match the session directory ($PWD, resolved with realpath) against the
# registered directories, so the first tool call of that child is already guarded.
pth=$tmp/pathreg
pwt=$pth/wt-a
pwt_b=$pth/wt-b
mkdir -p "$pwt/src/deep" "$pwt/inner/x" "$pwt_b" "$pth/wt-a-other" "$pth/unregistered"
ln -s "$pwt_b" "$pth/wt-b-link"
preg=$pth/workers.json
empty_wreg=$pth/empty-workers.json
prev=$pth/reviews.json
pcoord=$pth/coordinators.json
echo '{}' >"$preg"
echo '{}' >"$empty_wreg"
echo '{}' >"$prev"
echo '{}' >"$pcoord"
PWA=(PLAYBOOK_WORKER_REGISTRY="$preg")
PREV=(PLAYBOOK_REVIEW_REGISTRY="$prev")

# pregistry <cwd> <registry args...>: run playbook-registry.sh from <cwd> with the
# path test registries. The cwd is the registering shell (path_key refuses a key
# that contains it).
pregistry() {
  local dir=$1
  shift
  (cd "$dir" && env -i PATH="$PATH" HOME="$home" PLAYBOOK_WORKER_REGISTRY="$preg" \
    PLAYBOOK_REVIEW_REGISTRY="$prev" PLAYBOOK_COORDINATOR_REGISTRY="$pcoord" \
    bash "$hooks/playbook-registry.sh" "$@")
}

check "path: worker add --path registers a worktree before its launch" \
  pregistry "$pth" worker add --path "$pwt" feature/a
check "path: the entry is keyed by the canonical worktree" \
  jq -e --arg k "$(realpath "$pwt")" '.[$k].worktree == $k and .[$k].branch == "feature/a"' "$preg"
check "path: a trailing slash and a symlink register the real worktree" \
  pregistry "$pth" worker add --path "$pth/wt-b-link/"
check "path: the symlink registration is keyed by the real path" \
  jq -e --arg k "$(realpath "$pwt_b")" 'has($k)' "$preg"
check "path: a nested worktree registers under its own key" \
  pregistry "$pth" worker add --path "$pwt/inner" inner-b
refuses "path: the file-system root cannot be registered" pregistry "$pth" worker add --path /
refuses "path: the home directory cannot be registered" pregistry "$pth" worker add --path "$home"
refuses "path: a directory that contains the registering shell is refused" pregistry "$pwt" worker add --path "$pwt"
refuses "path: an ancestor of the registering shell is refused" pregistry "$pwt/src/deep" worker add --path "$pth"
refuses "path: a missing directory is refused" pregistry "$pth" worker add --path "$pth/absent"
refuses "path: a thread id that starts with a slash is refused" pregistry "$pth" worker add /x "$pwt"
check "path: refused registrations leave no key behind" \
  jq -e --arg h "$(realpath "$home")" '((has("/") | not) and (has($h) | not))' "$preg"

# Guard activation by session directory (no thread id, no environment).
GUARD_DIR=$pwt/src/deep expect_allow "path: a session in a registered worktree edits inside it" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$pwt/src/a.rs\"}")" "${PWA[@]}"
GUARD_DIR=$pwt/src/deep expect_deny "path: the same session cannot edit outside it" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/x\"}")" "${PWA[@]}"
GUARD_DIR=$pth/unregistered expect_allow "path: an unregistered session directory is not guarded" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/x\"}")" "${PWA[@]}"
GUARD_DIR=$pth/wt-a-other expect_allow "path: a sibling sharing the name prefix is not inside" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/x\"}")" "${PWA[@]}"
GUARD_DIR=$pth/wt-b-link expect_deny "path: a session reached through a symlink is matched" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/x\"}")" "${PWA[@]}"
GUARD_DIR=$pwt/inner/x expect_allow "path: the deepest registration wins inside its tree" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$pwt/inner/y.rs\"}")" "${PWA[@]}"
GUARD_DIR=$pwt/inner/x expect_deny "path: the nested worktree cannot edit its parent" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$pwt/src/a.rs\"}")" "${PWA[@]}"
GUARD_DIR=$pwt/inner/x expect_allow "path: a nested worker pushes its own branch" "$WORKER" \
  "$(bash_call "git -C $pwt/inner push origin inner-b")" "${PWA[@]}"
GUARD_DIR=$pwt/inner/x expect_deny "path: a nested worker cannot push its parent's branch" "$WORKER" \
  "$(bash_call "git -C $pwt/inner push origin feature/a")" "${PWA[@]}"
GUARD_DIR=$pwt/src/deep expect_allow "path: a registered worker pushes its branch" "$WORKER" \
  "$(bash_call "git -C $pwt push origin feature/a")" "${PWA[@]}"
GUARD_DIR=$pwt/src/deep expect_deny "path: a registered worker cannot push main" "$WORKER" \
  "$(bash_call "git -C $pwt push origin main")" "${PWA[@]}"

# The session directory decides activation, not the directory named in the hook JSON.
GUARD_DIR=$pwt/src/deep expect_deny "premise: the session directory activates the guard, not the JSON cwd" "$WORKER" \
  "$(cwd_call Edit "{\"file_path\":\"$out/x\"}" "$out")" "${PWA[@]}"
GUARD_DIR=$pth/unregistered expect_allow "premise: a registered JSON cwd does not activate an unregistered session" "$WORKER" \
  "$(cwd_call Edit "{\"file_path\":\"$out/x\"}" "$pwt")" "${PWA[@]}"

# Precedence: environment, then the thread's own entry, then the session directory.
check "path: a thread-id worker entry for the second worktree" \
  pregistry "$pth" worker add w-p "$pwt_b" feature/b
GUARD_DIR=$pwt/src/deep expect_deny "precedence: the thread entry wins over the session directory" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$pwt/src/a.rs\"}")" "${PWA[@]}" T3CODE_THREAD_ID=w-p
GUARD_DIR=$pwt/src/deep expect_allow "precedence: without a thread id the session directory applies" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$pwt/src/a.rs\"}")" "${PWA[@]}"
GUARD_DIR=$pwt/src/deep expect_deny "precedence: an unlisted thread id still gets the session directory" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/x\"}")" "${PWA[@]}" T3CODE_THREAD_ID=unlisted
GUARD_DIR=$pwt/src/deep expect_deny "precedence: the environment worktree wins over the session directory" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$pwt/src/a.rs\"}")" "${PWA[@]}" PLAYBOOK_WORKER_WORKTREE="$wt"
GUARD_DIR=$pwt/src/deep expect_allow "precedence: the environment worktree is the one that is writable" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$wt/src/a.rs\"}")" "${PWA[@]}" PLAYBOOK_WORKER_WORKTREE="$wt"

# The inactive guard exits before it reads stdin.
GUARD_DIR=$pth/unregistered open_stdin_guard "$WORKER" "${PWA[@]}"
if [ "$RC" -eq 0 ]; then
  pass=$((pass + 1))
else
  fail=$((fail + 1))
  echo "FAIL: path: an unregistered session must exit before reading stdin (rc $RC)"
fi

# Control: an active guard reads stdin, so the probe above can tell the two apart (124 = timed out).
GUARD_DIR=$pwt/src/deep open_stdin_guard "$WORKER" "${PWA[@]}"
if [ "$RC" -eq 124 ]; then
  pass=$((pass + 1))
else
  fail=$((fail + 1))
  echo "FAIL: path: an active guard must read stdin, so the stdin probe is meaningful (rc $RC)"
fi
GUARD_DIR=$pth/unregistered open_stdin_guard "$REVIEWER" "${PREV[@]}"
if [ "$RC" -eq 0 ]; then
  pass=$((pass + 1))
else
  fail=$((fail + 1))
  echo "FAIL: path review: an unregistered session must exit before reading stdin (rc $RC)"
fi

# A removed session directory cannot be matched: refused while any path key exists.
GUARD_GONE=1 expect_deny "path: a removed session directory is refused while worktrees are registered" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/x\"}")" "${PWA[@]}"
GUARD_GONE=1 expect_allow "path: a removed session directory is ignored when no path is registered" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/x\"}")" PLAYBOOK_WORKER_REGISTRY="$empty_wreg"
GUARD_GONE=1 expect_allow "path: a removed session directory is ignored when the registry is missing" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/x\"}")" PLAYBOOK_WORKER_REGISTRY="$pth/absent.json"

# Teardown: removing a path unguards that directory; the thread form leaves paths alone.
check "teardown: worker remove --path unregisters the worktree" \
  pregistry "$pth" worker remove --path "$pwt"
check "teardown: the nested registration is untouched" \
  jq -e --arg k "$(realpath "$pwt/inner")" 'has($k)' "$preg"
GUARD_DIR=$pwt/src/deep expect_allow "teardown: the removed worktree no longer guards its session" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/x\"}")" "${PWA[@]}"
check "teardown: worker remove <thread-id> leaves path keys alone" pregistry "$pth" worker remove w-p
check "teardown: a path key survives a thread-form removal" \
  jq -e --arg k "$(realpath "$pwt_b")" 'has($k)' "$preg"

# ── Review snapshots keyed by root ─────────────────────────────────────
root_p=$(pregistry "$pth" review snapshot --path "$src" "$snap_base" "$snap_head" 2>"$tmp/check-err") || root_p=""
check "path review: snapshot --path builds and prints its root" test -n "$root_p" -a -f "$root_p/tree/a.txt"
check "path review: the snapshot is keyed by its root, with no thread id" \
  jq -e --arg r "$root_p" '.[$r].snapshot_root == $r and (keys | length) == 1' "$prev"
root_pb=$(pregistry "$pth" review snapshot --path --with-base "$src" "$snap_base" "$snap_head" 2>"$tmp/check-err") || root_pb=""
check "path review: --with-base bundles the base under a path-keyed root" grep -qx one "$root_pb/base/a.txt"
check "path review: --with-base keeps the head under tree/" grep -qx two "$root_pb/tree/a.txt"
check "path review: the --with-base root is keyed by its own path" jq -e --arg r "$root_pb" '.[$r].snapshot_root == $r' "$prev"
check "path review: remove --path unregisters a --with-base snapshot" pregistry "$pth" review remove --path "$root_pb"
check "path review: remove --path deletes a --with-base snapshot" test ! -e "$root_pb"
GUARD_DIR=$root_p/tree expect_allow "path review: the reviewer reads inside its root" "$REVIEWER" \
  "$(tool_call Read "{\"file_path\":\"$root_p/tree/a.txt\"}")" "${PREV[@]}"
GUARD_DIR=$root_p/tree expect_deny "path review: the reviewer cannot read outside its root" "$REVIEWER" \
  "$(tool_call Read "{\"file_path\":\"$out/secret.txt\"}")" "${PREV[@]}"
GUARD_DIR=$root_p/tree expect_deny "path review: the reviewer has no shell" "$REVIEWER" \
  "$(bash_call 'ls')" "${PREV[@]}"
GUARD_DIR=$root_p/tree expect_allow "path review: a relative Read counts from the session directory" "$REVIEWER" \
  "$(cwd_call Read '{"file_path":"a.txt"}' "$root_p/tree")" "${PREV[@]}"
mkdir -p "${root_p}-other"
GUARD_DIR=${root_p}-other expect_allow "path review: a sibling sharing the root prefix is not inside" "$REVIEWER" \
  "$(bash_call 'ls')" "${PREV[@]}"
ln -s "$root_p" "$pth/snap-link"
GUARD_DIR=$pth/snap-link expect_deny "path review: a session reached through a symlink is matched" "$REVIEWER" \
  "$(bash_call 'ls')" "${PREV[@]}"
GUARD_GONE=1 expect_deny "path review: a removed session directory is refused while roots are registered" "$REVIEWER" \
  "$(tool_call Read "{\"file_path\":\"$root_p/tree/a.txt\"}")" "${PREV[@]}"
label_root=$(pregistry "$pth" review snapshot codex-pr-9 "$src" "$snap_base" "$snap_head" 2>"$tmp/check-err") || label_root=""
check "path review: a label-keyed snapshot (Codex) is registered under the label" \
  jq -e --arg r "$label_root" '.["codex-pr-9"].snapshot_root == $r' "$prev"
GUARD_DIR=$label_root expect_allow "path review: a label-keyed snapshot stays unguarded for a Codex shell" "$REVIEWER" \
  "$(bash_call 'ls')" "${PREV[@]}"
check "path review: review remove <label> unregisters it" pregistry "$pth" review remove codex-pr-9
check "path review: review remove <label> deletes its snapshot" test ! -e "$label_root"

mkdir -p "$pth/mismatch-root"
echo 'package_id=someone-else' >"$pth/mismatch-root/.playbook-snapshot"
jq --arg r "$pth/mismatch-root" '. + {($r): {snapshot_root: $r, package_id: "expected"}}' "$prev" >"$prev.tmp" && mv -f -- "$prev.tmp" "$prev"
check "path review: remove --path leaves a snapshot with another package id" \
  pregistry "$pth" review remove --path "$pth/mismatch-root"
check "path review: the mismatched snapshot still exists" test -f "$pth/mismatch-root/.playbook-snapshot"
refuses "path review: a mutable ref is refused for --path" pregistry "$pth" review snapshot --path "$src" HEAD "$snap_head"
check "path review: remove --path unregisters the root" pregistry "$pth" review remove --path "$root_p"
check "path review: remove --path deletes the snapshot" test ! -e "$root_p"
check "path review: the root entry is gone" jq -e --arg r "$root_p" 'has($r) | not' "$prev"

# ── Successor enrollment during a drain: candidate, never active ───────
sreg=$pth/succ.json
cat >"$sreg" <<'JSON'
{ "SP": { "state": "active", "draining": false, "generation": 4, "started_at": "2020-01-01T00:00:00Z", "cancel_count": 1, "slice": "wave-s" } }
JSON
check "succ: P drains under marker M-SUCC" as_thread "$sreg" SP drain M-SUCC
check "succ: a new thread that enrolls during the drain is bound as a candidate" \
  as_thread "$sreg" S-NEW coordinator add S-NEW --marker M-SUCC
check "succ: the candidate records its predecessor, marker, slice and generation" \
  jq -e '.["S-NEW"].state == "candidate" and .["S-NEW"].predecessor == "SP" and .["S-NEW"].handoff_marker == "M-SUCC" and .["S-NEW"].slice == "wave-s" and .["S-NEW"].generation == 4 and .SP.candidate == "S-NEW"' "$sreg"
check "succ: re-running the enrollment keeps the candidate" as_thread "$sreg" S-NEW coordinator add S-NEW
check "succ: the re-run changes nothing" jq -e '.["S-NEW"].state == "candidate" and .SP.candidate == "S-NEW"' "$sreg"
refuses "succ: a second thread is refused while a candidate is bound" as_thread "$sreg" S-LATE coordinator add S-LATE --marker M-SUCC
check "succ: the refused thread is not registered" jq -e 'has("S-LATE") | not' "$sreg"
SUCC_S=(PLAYBOOK_COORDINATOR_REGISTRY="$sreg" T3CODE_THREAD_ID=S-NEW)
expect_deny "succ: the candidate cannot dispatch" "$COORD" \
  "$(tool_call mcp__t3-code__delegate_task '{"prompt":"x"}')" "${SUCC_S[@]}"
expect_allow "succ: the candidate may re-run its own enrollment" "$COORD" \
  "$(bash_call 'playbook-registry.sh coordinator add S-NEW')" "${SUCC_S[@]}"
expect_deny "succ: the candidate cannot enroll another thread" "$COORD" \
  "$(bash_call 'playbook-registry.sh coordinator add S-LATE')" "${SUCC_S[@]}"
expect_deny "succ: the candidate cannot register a worktree by path" "$COORD" \
  "$(bash_call 'playbook-registry.sh worker add --path /tmp/x')" "${SUCC_S[@]}"
check "succ: the candidate takes over from P at the marker" as_thread "$sreg" S-NEW takeover SP M-SUCC
check "succ: takeover promotes the auto-bound candidate to active" \
  jq -e '.["S-NEW"].state == "active" and .["S-NEW"].generation == 5 and .["S-NEW"].predecessor == "SP"' "$sreg"
check "succ: takeover retires the predecessor" jq -e '.SP.state == "retired" and .SP.successor == "S-NEW"' "$sreg"

# Abort: the auto-bound candidate is retired and kept, and a later enrollment does not revive it.
ab2=$pth/succ-abort.json
cat >"$ab2" <<'JSON'
{ "AP": { "state": "active", "draining": false, "generation": 2, "started_at": "2020-01-01T00:00:00Z", "slice": "wave-a" } }
JSON
check "succ-abort: AP drains under M-AB2" as_thread "$ab2" AP drain M-AB2
check "succ-abort: a successor enrolls with the marker and is bound" as_thread "$ab2" AS coordinator add AS --marker M-AB2
check "succ-abort: abort under the right marker restores AP" as_thread "$ab2" AP abort M-AB2
check "succ-abort: the bound candidate is retired and AP has no candidate" \
  jq -e '.AS.state == "retired" and .AP.state == "active" and (.AP | has("candidate") | not)' "$ab2"
check "succ-abort: a retired candidate that enrolls again stays retired" as_thread "$ab2" AS coordinator add AS
check "succ-abort: it is still retired" jq -e '.AS.state == "retired"' "$ab2"

# Slice and two-drain guards: enrollment is refused when it would be ambiguous.
sl2=$pth/succ-slice.json
cat >"$sl2" <<'JSON'
{ "BP": { "state": "active", "draining": false, "generation": 1, "started_at": "2020-01-01T00:00:00Z", "slice": "wave-x" } }
JSON
as_thread "$sl2" BP drain M-SL2 >"$tmp/drain-text" 2>&1
check "succ: the drain output tells the successor to enroll first" grep -q 'coordinator add' "$tmp/drain-text"
refuses "succ: a thread for another slice is refused" as_thread "$sl2" BS-other coordinator add BS-other wave-y --marker M-SL2
check "succ: a thread for the draining slice binds" as_thread "$sl2" BS coordinator add BS wave-x --marker M-SL2
check "succ: the bound thread is a candidate" jq -e '.BS.state == "candidate" and .BS.slice == "wave-x"' "$sl2"
SL2_S=(PLAYBOOK_COORDINATOR_REGISTRY="$sl2" T3CODE_THREAD_ID=BS)
expect_deny "succ: a candidate cannot add a worktree by path" "$COORD" \
  "$(bash_call 'playbook-registry.sh worker add --path /tmp/x')" "${SL2_S[@]}"

two=$pth/succ-two.json
cat >"$two" <<'JSON'
{ "CP": { "state": "draining", "draining": true, "handoff_marker": "M-C", "slice": "wave-c" },
  "DP": { "state": "draining", "draining": true, "handoff_marker": "M-D", "slice": "wave-d" } }
JSON
refuses "succ: enrollment is refused while two shifts drain" as_thread "$two" CS coordinator add CS
check "succ: two draining shifts bind nothing" jq -e 'has("CS") | not' "$two"

# Coordinator gates for the path commands.
drain_env_s=(PLAYBOOK_COORDINATOR_REGISTRY="$tmp/coordinators.json" T3CODE_THREAD_ID=coord-drain)
expect_allow "gate: an active coordinator may register a worktree by path" "$COORD" \
  "$(bash_call 'playbook-registry.sh worker add --path /tmp/x')" "${COORD_ENV[@]}"
expect_allow "gate: an active coordinator may remove a worktree path" "$COORD" \
  "$(bash_call 'playbook-registry.sh worker remove --path /tmp/x')" "${COORD_ENV[@]}"
expect_allow "gate: an active coordinator may register a snapshot by path" "$COORD" \
  "$(bash_call 'playbook-registry.sh review snapshot --path /r /a b')" "${COORD_ENV[@]}"
expect_allow "gate: an active coordinator may remove a snapshot by path" "$COORD" \
  "$(bash_call 'playbook-registry.sh review remove --path /tmp/x')" "${COORD_ENV[@]}"
expect_deny "gate: a draining coordinator cannot register a worktree" "$COORD" \
  "$(bash_call 'playbook-registry.sh worker add --path /tmp/x')" "${drain_env_s[@]}"
expect_deny "gate: a draining coordinator cannot remove a worktree path" "$COORD" \
  "$(bash_call 'playbook-registry.sh worker remove --path /tmp/x')" "${drain_env_s[@]}"
expect_allow "gate: a draining coordinator may remove a snapshot by path" "$COORD" \
  "$(bash_call 'playbook-registry.sh review remove --path /tmp/x')" "${drain_env_s[@]}"

# ── Coordinator worktrees: two git worktree add shapes under the worktrees root ──
# Only `git worktree add -b <branch> <path> origin/<default>` (a worker's worktree) and
# `git worktree add --detach <path> <oid>` (a review worktree) pass. Each must be the
# only command on its line, for an active coordinator, with <path> under
# $PLAYBOOK_WORKTREES_ROOT, and <branch> must not be protected.
wtroot=$tmp/worktrees
mkdir -p "$wtroot"
ln -s "$out" "$wtroot/escape-link"
wcoords=$tmp/wt-coordinators.json
cat >"$wcoords" <<'JSON'
{
  "wc-active": { "state": "active", "draining": false, "generation": 1, "started_at": "2020-01-01T00:00:00Z", "cancel_count": 0 },
  "wc-drain": { "state": "draining", "draining": true, "handoff_marker": "M-WC" },
  "wc-cand": { "state": "candidate", "draining": false, "predecessor": "wc-drain", "handoff_marker": "M-WC", "generation": 1, "started_at": "2020-01-01T00:00:00Z" },
  "wc-retired": { "state": "retired", "draining": true, "successor": "wc-active" }
}
JSON
WC_ACT=(PLAYBOOK_COORDINATOR_REGISTRY="$wcoords" T3CODE_THREAD_ID=wc-active PLAYBOOK_WORKTREES_ROOT="$wtroot")
WC_DRAIN=(PLAYBOOK_COORDINATOR_REGISTRY="$wcoords" T3CODE_THREAD_ID=wc-drain PLAYBOOK_WORKTREES_ROOT="$wtroot")
WC_CAND=(PLAYBOOK_COORDINATOR_REGISTRY="$wcoords" T3CODE_THREAD_ID=wc-cand PLAYBOOK_WORKTREES_ROOT="$wtroot")
WC_RET=(PLAYBOOK_COORDINATOR_REGISTRY="$wcoords" T3CODE_THREAD_ID=wc-retired PLAYBOOK_WORKTREES_ROOT="$wtroot")
oid40=$(printf 'a%.0s' $(seq 40))
oid64=$(printf 'b%.0s' $(seq 64))

for c in \
  "git -c core.hooksPath=/dev/null worktree add -b feature/a $wtroot/feature-a origin/main" \
  "git -c core.hooksPath=/dev/null worktree add -b feature/b $wtroot/feature-b origin/main 2>&1" \
  "git -c core.hooksPath=/dev/null worktree add --detach $wtroot/review-1 $oid40" \
  "git -c core.hooksPath=/dev/null worktree add --detach $wtroot/review-2 $oid64"; do
  expect_allow "worktree: allowed: $c" "$COORD" "$(bash_call "$c")" "${WC_ACT[@]}"
done
expect_allow "worktree: the default root is the state directory" "$COORD" \
  "$(bash_call "git -c core.hooksPath=/dev/null worktree add -b feature/d $home/.local/state/agent-playbook/worktrees/feature-d origin/main")" \
  PLAYBOOK_COORDINATOR_REGISTRY="$wcoords" T3CODE_THREAD_ID=wc-active
expect_allow "worktree: PLAYBOOK_DEFAULT_BRANCH names the base" "$COORD" \
  "$(bash_call "git -c core.hooksPath=/dev/null worktree add -b feature/e $wtroot/feature-e origin/trunk")" "${WC_ACT[@]}" PLAYBOOK_DEFAULT_BRANCH=trunk
expect_allow "worktree: a branch in the protected list is refused, others pass" "$COORD" \
  "$(bash_call "git -c core.hooksPath=/dev/null worktree add -b feature/f $wtroot/feature-f origin/main")" "${WC_ACT[@]}" PLAYBOOK_PROTECTED_BRANCHES=release

# Every case below carries `-c core.hooksPath=/dev/null`, so each one reaches the rule it names
# (path, branch, oid, -C, a chained command, a redirection, ...) and not the missing-`-c` rule.
# The missing `-c` and a wrong `-c` value are tested on their own, after the loop.
HOOKS_OFF="git -c core.hooksPath=/dev/null"
for c in \
  "$HOOKS_OFF worktree add -b feature/a /tmp/elsewhere origin/main" \
  "$HOOKS_OFF worktree add -b feature/a $wtroot origin/main" \
  "$HOOKS_OFF worktree add -b feature/a $wtroot/../escape origin/main" \
  "$HOOKS_OFF worktree add -b feature/a $wtroot/x/../../escape origin/main" \
  "$HOOKS_OFF worktree add -b feature/a $wtroot/escape-link/x origin/main" \
  "$HOOKS_OFF worktree add -b feature/a $wtroot-other/x origin/main" \
  "$HOOKS_OFF worktree add -b feature/a relative-dir origin/main" \
  "$HOOKS_OFF worktree add -b feature/a \"$wtroot/my dir\" origin/main" \
  "$HOOKS_OFF worktree add -b feature/a \$wtroot/x origin/main" \
  "$HOOKS_OFF worktree add -b feature/a $wtroot/\$X origin/main" \
  "$HOOKS_OFF worktree add -b feature/a $wtroot/* origin/main" \
  "$HOOKS_OFF worktree add -b feature/a ~/x origin/main" \
  "$HOOKS_OFF worktree add -b main $wtroot/main origin/main" \
  "$HOOKS_OFF worktree add -b master $wtroot/master origin/main" \
  "$HOOKS_OFF worktree add -b develop $wtroot/develop origin/main" \
  "$HOOKS_OFF worktree add -b -x $wtroot/dash origin/main" \
  "$HOOKS_OFF worktree add -b refs/heads/feature/x $wtroot/refs origin/main" \
  "$HOOKS_OFF worktree add -b feature..x $wtroot/dots origin/main" \
  "$HOOKS_OFF worktree add -b HEAD $wtroot/head origin/main" \
  "$HOOKS_OFF worktree add -b feature/a $wtroot/a origin/feature/x" \
  "$HOOKS_OFF worktree add -b feature/a $wtroot/a HEAD" \
  "$HOOKS_OFF worktree add -b feature/a $wtroot/a main" \
  "$HOOKS_OFF worktree add -b feature/a $wtroot/a origin/main^" \
  "$HOOKS_OFF worktree add -b feature/a $wtroot/a origin/main extra" \
  "$HOOKS_OFF worktree add -b feature/a $wtroot/a" \
  "$HOOKS_OFF worktree add -B feature/a $wtroot/a origin/main" \
  "$HOOKS_OFF worktree add --force -b feature/a $wtroot/a origin/main" \
  "$HOOKS_OFF worktree add --no-checkout -b feature/a $wtroot/a origin/main" \
  "$HOOKS_OFF worktree add --orphan feature/a $wtroot/a" \
  "$HOOKS_OFF worktree add --detach $wtroot/r main" \
  "$HOOKS_OFF worktree add --detach $wtroot/r ${oid40:0:39}" \
  "$HOOKS_OFF worktree add --detach $wtroot/r $(printf 'A%.0s' $(seq 40))" \
  "$HOOKS_OFF worktree add --detach $wtroot/r $oid40 extra" \
  "$HOOKS_OFF worktree add --detach $wtroot/../r $oid40" \
  "$HOOKS_OFF worktree add --detach /tmp/elsewhere $oid40" \
  "$HOOKS_OFF worktree add -b feature/a $wtroot/a origin/main && rm -rf $out" \
  "$HOOKS_OFF worktree add -b feature/a $wtroot/a origin/main && git status" \
  "$HOOKS_OFF worktree add -b feature/a $wtroot/a origin/main; ls" \
  "$HOOKS_OFF worktree add -b feature/a $wtroot/a origin/main | cat" \
  "$HOOKS_OFF worktree add -b feature/a $wtroot/a origin/main & ls" \
  "$HOOKS_OFF worktree add -b feature/a $wtroot/a origin/main > $out/log" \
  "$HOOKS_OFF worktree add -b feature/a $wtroot/a \$(echo origin/main)" \
  "git -c core.hooksPath=/dev/null -C $tmp worktree add -b feature/a $wtroot/a origin/main" \
  "/usr/bin/git -c core.hooksPath=/dev/null worktree add -b feature/a $wtroot/a origin/main" \
  "GIT_DIR=$tmp/x $HOOKS_OFF worktree add -b feature/a $wtroot/a origin/main" \
  "$HOOKS_OFF worktree remove $wtroot/review-1" \
  "$HOOKS_OFF worktree prune"; do
  expect_deny "worktree: denied: $c" "$COORD" "$(bash_call "$c")" "${WC_ACT[@]}"
done
expect_deny "worktree: a missing -c core.hooksPath=/dev/null is refused (no other rule applies)" "$COORD" \
  "$(bash_call "git worktree add -b feature/a $wtroot/a origin/main")" "${WC_ACT[@]}"
expect_deny "worktree: a -c core.hooksPath with another value is refused (the value is checked)" "$COORD" \
  "$(bash_call "git -c core.hooksPath=/x worktree add -b feature/a $wtroot/a origin/main")" "${WC_ACT[@]}"
expect_deny "worktree: a newline chains a second command" "$COORD" \
  "$(bash_call "git worktree add -b feature/a $wtroot/a origin/main"$'\n'"ls")" "${WC_ACT[@]}"
expect_deny "worktree: a configured default branch is protected" "$COORD" \
  "$(bash_call "git -c core.hooksPath=/dev/null worktree add -b trunk $wtroot/trunk origin/trunk")" "${WC_ACT[@]}" PLAYBOOK_DEFAULT_BRANCH=trunk
expect_deny "worktree: a branch in the configured protected list is refused" "$COORD" \
  "$(bash_call "git -c core.hooksPath=/dev/null worktree add -b release $wtroot/release origin/main")" "${WC_ACT[@]}" PLAYBOOK_PROTECTED_BRANCHES=release
expect_deny "worktree: the default root does not admit a sibling of the state directory" "$COORD" \
  "$(bash_call "git worktree add -b feature/d $home/.local/state/agent-playbook/worktrees-x/d origin/main")" \
  PLAYBOOK_COORDINATOR_REGISTRY="$wcoords" T3CODE_THREAD_ID=wc-active

# Not active: a draining, candidate or retired coordinator creates no worktree.
for c in "git worktree add -b feature/a $wtroot/s origin/main" "git worktree add --detach $wtroot/s $oid40"; do
  expect_deny "worktree: draining may not create: $c" "$COORD" "$(bash_call "$c")" "${WC_DRAIN[@]}"
  expect_deny "worktree: candidate may not create: $c" "$COORD" "$(bash_call "$c")" "${WC_CAND[@]}"
  expect_deny "worktree: retired may not create: $c" "$COORD" "$(bash_call "$c")" "${WC_RET[@]}"
done

# ── Review worktrees: the snapshot lives in a worktree, the reviewer sees only the snapshot ──
# The worktree root is the path key (it is the reviewer's launch directory); the
# reviewer guard confines Read, Grep and Glob to <root>/.playbook-review.
wsrc=$tmp/wsrc
mkdir -p "$wsrc"
git -C "$wsrc" init -q -b main
git -C "$wsrc" config user.name fixture
git -C "$wsrc" config user.email fixture@example.invalid
git -C "$wsrc" config commit.gpgsign false
git -C "$wsrc" config core.hooksPath ''
echo one >"$wsrc/a.txt"
mkdir -p "$wsrc/sub"
echo '# doc' >"$wsrc/sub/doc.md"
ln -s ../../.git "$wsrc/link-git"
ln -s ../../ "$wsrc/escape-dir"
ln -s "$out/secret.txt" "$wsrc/link-out"
git -C "$wsrc" add -A
git -C "$wsrc" commit -qm base
wbase=$(git -C "$wsrc" rev-parse HEAD)
echo two >"$wsrc/a.txt"
git -C "$wsrc" add -A
git -C "$wsrc" commit -qm head
whead=$(git -C "$wsrc" rev-parse HEAD)

wrev=$tmp/wt-reviews.json
echo '{}' >"$wrev"
# wregistry <command...>: run from $tmp with the worktrees root and the path registries.
wregistry() {
  (cd "$tmp" && env -i PATH="$PATH" HOME="$home" PLAYBOOK_WORKTREES_ROOT="$wtroot" \
    PLAYBOOK_REVIEW_REGISTRY="$wrev" PLAYBOOK_WORKER_REGISTRY="$tmp/wt-workers.json" \
    PLAYBOOK_COORDINATOR_REGISTRY="$wcoords" "$@")
}
REVW=(PLAYBOOK_REVIEW_REGISTRY="$wrev")

# The coordinator may build one, or adopt one, and a draining coordinator may not.
expect_allow "review worktree: an active coordinator may build one" "$COORD" \
  "$(bash_call "playbook-registry.sh review snapshot --worktree $wsrc $wbase $whead")" "${WC_ACT[@]}"
expect_allow "review worktree: an active coordinator may adopt one" "$COORD" \
  "$(bash_call "playbook-registry.sh review snapshot --worktree-dir $wtroot/own-1 $wsrc $wbase $whead")" "${WC_ACT[@]}"
expect_deny "review worktree: a draining coordinator may not build one" "$COORD" \
  "$(bash_call "playbook-registry.sh review snapshot --worktree $wsrc $wbase $whead")" "${WC_DRAIN[@]}"

wout=$(wregistry bash "$hooks/playbook-registry.sh" review snapshot --worktree --with-base "$wsrc" "$wbase" "$whead" 2>"$tmp/check-err") || wout=""
wwt=$(sed -n 1p <<<"$wout")
wsnap=$(sed -n 2p <<<"$wout")
check "review worktree: built, and prints the worktree root then the snapshot root" test -n "$wwt" -a -d "$wsnap/tree"
check "review worktree: git lists it as a worktree of the source" \
  bash -c "git -C '$wsrc' worktree list --porcelain | grep -qx 'worktree $wwt'"
check "review worktree: the snapshot is the head tree" grep -qx two "$wsnap/tree/a.txt"
check "review worktree: the base is in base/" grep -qx one "$wsnap/base/a.txt"
check "review worktree: the snapshot has no .git" test ! -e "$wsnap/tree/.git"
check "review worktree: the worktree's .git is a link file" test -f "$wwt/.git"
check "review worktree: the registry key is the worktree root" \
  jq -e --arg k "$wwt" --arg r "$wsnap" '.[$k].snapshot_root == $r and .[$k].worktree == $k and (keys | length) == 1' "$wrev"

GUARD_DIR=$wwt expect_allow "review worktree: the reviewer reads inside the snapshot" "$REVIEWER" \
  "$(tool_call Read "{\"file_path\":\"$wsnap/tree/a.txt\"}")" "${REVW[@]}"
GUARD_DIR=$wwt expect_allow "review worktree: a relative Read counts from the worktree root" "$REVIEWER" \
  "$(cwd_call Read '{"file_path":".playbook-review/tree/a.txt"}' "$wwt")" "${REVW[@]}"
GUARD_DIR=$wwt expect_deny "review worktree: the reviewer cannot read the worktree's .git link" "$REVIEWER" \
  "$(tool_call Read "{\"file_path\":\"$wwt/.git\"}")" "${REVW[@]}"
GUARD_DIR=$wwt expect_deny "review worktree: the reviewer cannot read .git through the snapshot's .." "$REVIEWER" \
  "$(tool_call Read "{\"file_path\":\"$wsnap/../.git\"}")" "${REVW[@]}"
GUARD_DIR=$wwt expect_deny "review worktree: a checkout file outside the snapshot is unreadable" "$REVIEWER" \
  "$(tool_call Read "{\"file_path\":\"$wwt/a.txt\"}")" "${REVW[@]}"
GUARD_DIR=$wwt expect_deny "review worktree: a snapshot symlink to .git is refused" "$REVIEWER" \
  "$(tool_call Read "{\"file_path\":\"$wsnap/tree/link-git\"}")" "${REVW[@]}"
GUARD_DIR=$wwt expect_deny "review worktree: a snapshot symlink to the worktree root is refused" "$REVIEWER" \
  "$(tool_call Read "{\"file_path\":\"$wsnap/tree/escape-dir/.git\"}")" "${REVW[@]}"
GUARD_DIR=$wwt expect_deny "review worktree: a snapshot symlink out of the worktree is refused" "$REVIEWER" \
  "$(tool_call Read "{\"file_path\":\"$wsnap/tree/link-out\"}")" "${REVW[@]}"
GUARD_DIR=$wwt expect_deny "review worktree: Grep of the worktree root is refused" "$REVIEWER" \
  "$(tool_call Grep "{\"pattern\":\"x\",\"path\":\"$wwt\"}")" "${REVW[@]}"
GUARD_DIR=$wwt expect_deny "review worktree: Grep through a symlink to the root is refused" "$REVIEWER" \
  "$(tool_call Grep "{\"pattern\":\"x\",\"path\":\"$wsnap/tree/escape-dir\"}")" "${REVW[@]}"
GUARD_DIR=$wwt expect_allow "review worktree: Grep inside the snapshot is allowed" "$REVIEWER" \
  "$(tool_call Grep "{\"pattern\":\"x\",\"path\":\"$wsnap/tree\"}")" "${REVW[@]}"
GUARD_DIR=$wwt expect_deny "review worktree: Glob of the worktree root is refused" "$REVIEWER" \
  "$(tool_call Glob "{\"pattern\":\"*\",\"path\":\"$wwt\"}")" "${REVW[@]}"
GUARD_DIR=$wwt expect_deny "review worktree: a Glob pattern with .. is refused" "$REVIEWER" \
  "$(tool_call Glob "{\"pattern\":\"../*\",\"path\":\"$wsnap\"}")" "${REVW[@]}"
GUARD_DIR=$wwt expect_deny "review worktree: the reviewer has no shell in the worktree" "$REVIEWER" \
  "$(bash_call 'cat a.txt')" "${REVW[@]}"
GUARD_DIR=$wwt expect_deny "review worktree: the reviewer has no shell in the snapshot" "$REVIEWER" \
  "$(bash_call 'ls')" "${REVW[@]}"

# Failure leaves nothing behind: a head with a submodule cannot be exported.
gsrc=$tmp/gsrc
mkdir -p "$gsrc"
git -C "$gsrc" init -q -b main
git -C "$gsrc" config user.name fixture
git -C "$gsrc" config user.email fixture@example.invalid
git -C "$gsrc" config commit.gpgsign false
git -C "$gsrc" config core.hooksPath ''
echo x >"$gsrc/a"
git -C "$gsrc" add -A
git -C "$gsrc" commit -qm base
gbase=$(git -C "$gsrc" rev-parse HEAD)
git -C "$gsrc" update-index --add --cacheinfo "160000,$gbase,sub"
git -C "$gsrc" commit -qm gitlink
ghead=$(git -C "$gsrc" rev-parse HEAD)
gcount_before=$(git -C "$gsrc" worktree list --porcelain | grep -c '^worktree ')
dcount_before=$(find "$wtroot" -mindepth 1 -maxdepth 1 -name 'review.*' | wc -l)
refuses "review worktree: a submodule head is refused" wregistry bash "$hooks/playbook-registry.sh" \
  review snapshot --worktree "$gsrc" "$gbase" "$ghead"
check "review worktree: the failed build leaves no worktree" \
  test "$(git -C "$gsrc" worktree list --porcelain | grep -c '^worktree ')" -eq "$gcount_before"
check "review worktree: the failed build leaves no directory" \
  test "$(find "$wtroot" -mindepth 1 -maxdepth 1 -name 'review.*' | wc -l)" -eq "$dcount_before"

# A head that tracks .playbook-review cannot take the snapshot directory: refused, nothing left behind.
git -C "$gsrc" checkout -q --detach "$gbase"
echo x >"$gsrc/.playbook-review"
git -C "$gsrc" add -A
git -C "$gsrc" commit -qm tracked
gtracked=$(git -C "$gsrc" rev-parse HEAD)
dcount_before2=$(find "$wtroot" -mindepth 1 -maxdepth 1 -name 'review.*' | wc -l)
refuses "review worktree: a tracked .playbook-review is refused" wregistry bash "$hooks/playbook-registry.sh" \
  review snapshot --worktree "$gsrc" "$gbase" "$gtracked"
check "review worktree: the tracked-name refusal leaves no directory" \
  test "$(find "$wtroot" -mindepth 1 -maxdepth 1 -name 'review.*' | wc -l)" -eq "$dcount_before2"

# Adoption: an existing worktree is taken only when it is a clean, detached worktree of
# this repository at head, under the worktrees root.
git -C "$wsrc" worktree add -q --detach "$wtroot/own-1" "$whead"
check "review worktree: an adopted worktree at head is registered" \
  wregistry bash "$hooks/playbook-registry.sh" review snapshot --worktree-dir "$wtroot/own-1" "$wsrc" "$wbase" "$whead"
check "review worktree: the adopted key is the worktree root" \
  jq -e --arg k "$wtroot/own-1" 'has($k) and .[$k].worktree == $k' "$wrev"
git -C "$wsrc" worktree add -q --detach "$wtroot/own-2" "$wbase"
refuses "review worktree: an adopted worktree at another commit is refused" wregistry bash "$hooks/playbook-registry.sh" \
  review snapshot --worktree-dir "$wtroot/own-2" "$wsrc" "$wbase" "$whead"
git -C "$wsrc" worktree add -q --detach "$wtroot/own-3" "$whead"
echo dirty >"$wtroot/own-3/dirty"
refuses "review worktree: a dirty worktree is refused" wregistry bash "$hooks/playbook-registry.sh" \
  review snapshot --worktree-dir "$wtroot/own-3" "$wsrc" "$wbase" "$whead"
git -C "$wsrc" worktree add -q -b review-branch "$wtroot/own-4" "$whead"
refuses "review worktree: a worktree on a branch is refused" wregistry bash "$hooks/playbook-registry.sh" \
  review snapshot --worktree-dir "$wtroot/own-4" "$wsrc" "$wbase" "$whead"
git -C "$wsrc" worktree add -q --detach "$tmp/outside-wt" "$whead"
refuses "review worktree: an adopted worktree outside the root is refused" wregistry bash "$hooks/playbook-registry.sh" \
  review snapshot --worktree-dir "$tmp/outside-wt" "$wsrc" "$wbase" "$whead"
check "review worktree: a refused adoption writes no snapshot" \
  test ! -e "$wtroot/own-2/.playbook-review" -a ! -e "$wtroot/own-3/.playbook-review"
other=$tmp/other
mkdir -p "$other"
git -C "$other" init -q -b main
git -C "$other" -c user.name=f -c user.email=f@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m other
git -C "$other" worktree add -q --detach "$wtroot/other-1" "$(git -C "$other" rev-parse HEAD)"
refuses "review worktree: a worktree of another repository is refused" wregistry bash "$hooks/playbook-registry.sh" \
  review snapshot --worktree-dir "$wtroot/other-1" "$wsrc" "$wbase" "$whead"
refuses "review worktree: --worktree-dir needs a directory" wregistry bash "$hooks/playbook-registry.sh" \
  review snapshot --worktree-dir "" "$wsrc" "$wbase" "$whead"

# Teardown: review remove --path removes the snapshot, the registration and the worktree.
check "review worktree: review remove --path removes the built worktree" \
  wregistry bash "$hooks/playbook-registry.sh" review remove --path "$wwt"
check "review worktree: the worktree directory and snapshot are gone" test ! -e "$wwt" -a ! -e "$wsnap"
check "review worktree: git no longer lists it" \
  bash -c "! git -C '$wsrc' worktree list --porcelain | grep -qx 'worktree $wwt'"
check "review worktree: the registration is gone" jq -e --arg k "$wwt" 'has($k) | not' "$wrev"
check "review worktree: review remove --path removes an adopted worktree" \
  wregistry bash "$hooks/playbook-registry.sh" review remove --path "$wtroot/own-1"
check "review worktree: the adopted worktree directory is gone" test ! -e "$wtroot/own-1"

# A tampered entry that points outside the root unregisters but leaves the worktree alone.
jq --arg k "$(realpath "$tmp/outside-wt")" --arg c "$(realpath "$wsrc/.git")" \
  '. + {($k): {snapshot_root: ($k + "/nosnap"), package_id: "nosnap", worktree: $k, common_dir: $c}}' \
  "$wrev" >"$wrev.tmp" && mv -f -- "$wrev.tmp" "$wrev"
check "review worktree: a worktree outside the root is unregistered but left in place" \
  wregistry bash "$hooks/playbook-registry.sh" review remove --path "$tmp/outside-wt"
check "review worktree: the outside worktree still exists" test -e "$tmp/outside-wt/.git"
rm -rf -- "$tmp/outside-wt"
git -C "$wsrc" worktree prune
unknown_out=$(wregistry bash "$hooks/playbook-registry.sh" review remove --path "$wwt" 2>&1)
check "review remove: an unknown key is named, not silently ignored" grep -q 'no review registration' <<<"$unknown_out"

# Non-forcing teardown (safe-cleanup): --no-force checks the worktree first. A dirty worktree is
# refused before anything is deleted: the worktree and its registration stay and the command
# exits 1. A clean worktree is then stripped of its snapshot and removed without --force.
nf_out=$(wregistry bash "$hooks/playbook-registry.sh" review snapshot --worktree "$wsrc" "$wbase" "$whead" 2>"$tmp/check-err") || nf_out=""
nf_wt=$(sed -n 1p <<<"$nf_out")
nf_snap=$(sed -n 2p <<<"$nf_out")
check "no-force: a review worktree is built for the dirty case" test -n "$nf_wt" -a -d "$nf_snap/tree"
echo dirty >"$nf_wt/dirty.txt"
refuses "no-force: a dirty worktree is refused" \
  wregistry bash "$hooks/playbook-registry.sh" review remove --path "$nf_wt" --no-force
check "no-force: the refusal names the worktree and says it is kept" \
  grep -q "review worktree $nf_wt is dirty, locked or not removable without --force; it is kept" "$tmp/refuse-err"
check "no-force: the dirty worktree survives" test -f "$nf_wt/dirty.txt"
check "no-force: git still lists the dirty worktree" \
  bash -c "git -C '$wsrc' worktree list --porcelain | grep -qx 'worktree $nf_wt'"
check "no-force: the registration survives the refusal" jq -e --arg k "$nf_wt" 'has($k)' "$wrev"
rm -f -- "$nf_wt/dirty.txt"
check "no-force: a clean worktree is removed" \
  wregistry bash "$hooks/playbook-registry.sh" review remove --path "$nf_wt" --no-force
check "no-force: the clean worktree directory and snapshot are gone" test ! -e "$nf_wt" -a ! -e "$nf_snap"
check "no-force: git no longer lists the removed worktree" \
  bash -c "! git -C '$wsrc' worktree list --porcelain | grep -qx 'worktree $nf_wt'"
check "no-force: the registration is gone after the removal" jq -e --arg k "$nf_wt" 'has($k) | not' "$wrev"

# The default teardown is unchanged: it still removes a dirty review worktree with --force.
df_out=$(wregistry bash "$hooks/playbook-registry.sh" review snapshot --worktree "$wsrc" "$wbase" "$whead" 2>"$tmp/check-err") || df_out=""
df_wt=$(sed -n 1p <<<"$df_out")
echo dirty >"$df_wt/dirty.txt"
check "default: a dirty review worktree is removed by review remove --path" \
  wregistry bash "$hooks/playbook-registry.sh" review remove --path "$df_wt"
check "default: the dirty worktree directory is gone" test ! -e "$df_wt"
check "default: the registration is gone" jq -e --arg k "$df_wt" 'has($k) | not' "$wrev"

# A misspelt or stray option is refused. It must not fall through to the forced teardown.
st_out=$(wregistry bash "$hooks/playbook-registry.sh" review snapshot --worktree "$wsrc" "$wbase" "$whead" 2>"$tmp/check-err") || st_out=""
st_wt=$(sed -n 1p <<<"$st_out")
refuses "no-force: a misspelt --no-forc is refused" \
  wregistry bash "$hooks/playbook-registry.sh" review remove --path "$st_wt" --no-forc
refuses "no-force: a stray argument after --no-force is refused" \
  wregistry bash "$hooks/playbook-registry.sh" review remove --path "$st_wt" --no-force extra
refuses "no-force: a stray argument after --path is refused" \
  wregistry bash "$hooks/playbook-registry.sh" review remove --path "$st_wt" extra
refuses "no-force: --no-force cannot follow a thread id" wregistry bash "$hooks/playbook-registry.sh" review remove rv-x --no-force
refuses "no-force: --no-force cannot follow a branch" \
  wregistry bash "$hooks/playbook-registry.sh" review remove --branch review/9-x --no-force
check "no-force: the refused forms leave the worktree in place" test -d "$st_wt"
check "no-force: the refused forms leave the registration in place" jq -e --arg k "$st_wt" 'has($k)' "$wrev"
check "no-force: the worktree is removed by the plain form afterwards" \
  wregistry bash "$hooks/playbook-registry.sh" review remove --path "$st_wt"

# The safe-cleanup preflight exempts only the registered snapshot. A clean review worktree holds
# only .playbook-review/, so the documented pathspec prints nothing and --no-force removes it.
# One extra untracked file makes the pathspec print it, and git then refuses the removal.
pf_out=$(wregistry bash "$hooks/playbook-registry.sh" review snapshot --worktree "$wsrc" "$wbase" "$whead" 2>"$tmp/check-err") || pf_out=""
pf_wt=$(sed -n 1p <<<"$pf_out")
check "preflight: a review worktree is built with its snapshot" test -n "$pf_wt" -a -d "$pf_wt/.playbook-review/tree"
check "preflight: a snapshot-only worktree passes the documented check" \
  test -z "$(git -C "$pf_wt" status --porcelain -- . ':(exclude).playbook-review')"
echo extra >"$pf_wt/extra.txt"
check "preflight: an extra untracked file is reported by the documented check" \
  test -n "$(git -C "$pf_wt" status --porcelain -- . ':(exclude).playbook-review')"
refuses "preflight: --no-force refuses a worktree with an extra untracked file" \
  wregistry bash "$hooks/playbook-registry.sh" review remove --path "$pf_wt" --no-force
check "preflight: the extra-file worktree survives the refusal" test -f "$pf_wt/extra.txt"
rm -f -- "$pf_wt/extra.txt"
check "preflight: --no-force removes the snapshot-only worktree" \
  wregistry bash "$hooks/playbook-registry.sh" review remove --path "$pf_wt" --no-force
check "preflight: the snapshot-only worktree directory is gone" test ! -e "$pf_wt"

# A locked review worktree is clean, so only the lock makes git refuse it. Both teardowns refuse
# it before anything is changed: the worktree, its registration and its snapshot all stay, and
# the command exits 1. Nothing is deleted first and then reported as a success.
lk_out=$(wregistry bash "$hooks/playbook-registry.sh" review snapshot --worktree "$wsrc" "$wbase" "$whead" 2>"$tmp/check-err") || lk_out=""
lk_wt=$(sed -n 1p <<<"$lk_out")
lk_snap=$(sed -n 2p <<<"$lk_out")
check "locked: a review worktree is built with its snapshot" test -n "$lk_wt" -a -d "$lk_snap/tree"
git -C "$wsrc" worktree lock "$lk_wt"
refuses "locked: --no-force refuses a locked worktree" \
  wregistry bash "$hooks/playbook-registry.sh" review remove --path "$lk_wt" --no-force
check "locked: the no-force refusal names the worktree and says it is kept" \
  grep -q "review worktree $lk_wt is dirty, locked or not removable without --force; it is kept" "$tmp/refuse-err"
check "locked: the no-force refusal keeps the snapshot" test -d "$lk_snap/tree"
check "locked: the no-force refusal keeps the worktree" test -d "$lk_wt"
check "locked: the no-force refusal keeps the registration" jq -e --arg k "$lk_wt" 'has($k)' "$wrev"
refuses "locked: the forced teardown refuses a locked worktree" \
  wregistry bash "$hooks/playbook-registry.sh" review remove --path "$lk_wt"
check "locked: the forced refusal keeps the snapshot" test -d "$lk_snap/tree"
check "locked: the forced refusal keeps the worktree" test -d "$lk_wt"
check "locked: the forced refusal keeps the registration" jq -e --arg k "$lk_wt" 'has($k)' "$wrev"
git -C "$wsrc" worktree unlock "$lk_wt"
check "locked: once unlocked, --no-force removes the clean worktree" \
  wregistry bash "$hooks/playbook-registry.sh" review remove --path "$lk_wt" --no-force
check "locked: the unlocked worktree and its snapshot are gone" test ! -e "$lk_wt" -a ! -e "$lk_snap"
check "locked: the unlocked worktree's registration is gone" jq -e --arg k "$lk_wt" 'has($k) | not' "$wrev"

# An absent review worktree: its directory was removed, but git still has its record. The non-forcing
# teardown cannot read a status from a missing directory, so git decides: unlocked, git removes the
# record and the registration goes; locked, git refuses and nothing is unregistered. The snapshot
# sits in the removed directory, so no in-directory check applies. Each variant gets its own worktree
# because a removal is one-shot. A read-only snapshot needs chmod before rm -rf.
abs_mk() {
  wregistry bash "$hooks/playbook-registry.sh" review snapshot --worktree "$wsrc" "$wbase" "$whead" 2>"$tmp/check-err" | sed -n 1p
}
abs_nf=$(abs_mk) || abs_nf=""
check "absent: a review worktree is built for the no-force case" test -n "$abs_nf" -a -d "$abs_nf/.playbook-review/tree"
chmod -R u+w -- "$abs_nf" && rm -rf -- "$abs_nf"
check "absent: the directory is gone and git still lists the worktree" \
  bash -c "test ! -e '$abs_nf' && git -C '$wsrc' worktree list --porcelain | grep -qx 'worktree $abs_nf'"
check "absent: --no-force removes the registration once git accepts the removal" \
  wregistry bash "$hooks/playbook-registry.sh" review remove --path "$abs_nf" --no-force
check "absent: git no longer lists the removed worktree" \
  bash -c "! git -C '$wsrc' worktree list --porcelain | grep -qx 'worktree $abs_nf'"
check "absent: the no-force teardown removes the registration" jq -e --arg k "$abs_nf" 'has($k) | not' "$wrev"

abs_fc=$(abs_mk) || abs_fc=""
check "absent: a review worktree is built for the forced case" test -n "$abs_fc" -a -d "$abs_fc/.playbook-review/tree"
chmod -R u+w -- "$abs_fc" && rm -rf -- "$abs_fc"
check "absent: the forced teardown removes the registration" \
  wregistry bash "$hooks/playbook-registry.sh" review remove --path "$abs_fc"
check "absent: the forced teardown leaves git no record of the worktree" \
  bash -c "! git -C '$wsrc' worktree list --porcelain | grep -qx 'worktree $abs_fc'"
check "absent: the forced teardown removes the registration entry" jq -e --arg k "$abs_fc" 'has($k) | not' "$wrev"

abs_lk=$(abs_mk) || abs_lk=""
check "absent locked: a review worktree is built for the lock case" test -n "$abs_lk" -a -d "$abs_lk/.playbook-review/tree"
git -C "$wsrc" worktree lock "$abs_lk"
chmod -R u+w -- "$abs_lk" && rm -rf -- "$abs_lk"
refuses "absent locked: --no-force refuses a locked worktree whose directory is gone" \
  wregistry bash "$hooks/playbook-registry.sh" review remove --path "$abs_lk" --no-force
check "absent locked: the refusal keeps the registration" jq -e --arg k "$abs_lk" 'has($k)' "$wrev"
check "absent locked: the refusal keeps git's record of the locked worktree" \
  bash -c "git -C '$wsrc' worktree list --porcelain | grep -qx 'worktree $abs_lk'"
git -C "$wsrc" worktree unlock "$abs_lk"
check "absent locked: once unlocked, --no-force removes the registration" \
  wregistry bash "$hooks/playbook-registry.sh" review remove --path "$abs_lk" --no-force
check "absent locked: the unlocked teardown removes the registration entry" jq -e --arg k "$abs_lk" 'has($k) | not' "$wrev"

# ── Branch keys: a child T3 Code launches on a branch is bound by that branch ──
# T3 Code creates the child's worktree at launch on the named branch, so the registry
# keys "branch:<name>" and the guards match the branch of the session directory. A
# detached HEAD or a directory outside any repository matches nothing.
bk=$tmp/bkeys
bkrepo=$bk/repo
bkreg=$bk/workers.json
bkrev=$bk/reviews.json
mkdir -p "$bkrepo/src" "$bk/plain" "$bk/worktrees"
git -C "$bkrepo" init -q -b main
git -C "$bkrepo" config user.name fixture
git -C "$bkrepo" config user.email fixture@example.invalid
git -C "$bkrepo" config commit.gpgsign false
git -C "$bkrepo" config core.hooksPath ''
echo one >"$bkrepo/a.txt"
echo base >"$bkrepo/src/x.txt"
git -C "$bkrepo" add -A
git -C "$bkrepo" commit -qm base
bkbase=$(git -C "$bkrepo" rev-parse HEAD)
git -C "$bkrepo" update-ref refs/remotes/origin/main "$bkbase"
echo two >"$bkrepo/a.txt"
git -C "$bkrepo" commit -qam head
bkhead=$(git -C "$bkrepo" rev-parse HEAD)
git -C "$bkrepo" worktree add -q -b feature/b1 "$bk/wt-a" "$bkbase"
git -C "$bkrepo" worktree add -q -b feature/b2 "$bk/wt-b" "$bkbase"
git -C "$bkrepo" worktree add -q --detach "$bk/wt-detached" "$bkbase"
git -C "$bkrepo" worktree add -q -b review/1-abc "$bk/wt-rev" "$bkbase"
bkrev_wt=$(realpath "$bk/wt-rev")
echo '{}' >"$bkreg"
echo '{}' >"$bkrev"
BKW=(PLAYBOOK_WORKER_REGISTRY="$bkreg")
BKR=(PLAYBOOK_REVIEW_REGISTRY="$bkrev")

# bkreg_run <args...>: playbook-registry.sh with the branch test registries.
bkreg_run() {
  (cd "$tmp" && env -i PATH="$PATH" HOME="$home" PLAYBOOK_WORKER_REGISTRY="$bkreg" \
    PLAYBOOK_REVIEW_REGISTRY="$bkrev" PLAYBOOK_COORDINATOR_REGISTRY="$pcoord" \
    PLAYBOOK_WORKTREES_ROOT="$bk/worktrees" bash "$hooks/playbook-registry.sh" "$@")
}

# Registration: a branch is registered once, never protected, and never twice.
check "branch: worker add --branch registers a feature branch" bkreg_run worker add --branch feature/b1
check "branch: the entry is keyed branch:<name>" jq -e '.["branch:feature/b1"].branch == "feature/b1"' "$bkreg"
refuses "branch: main cannot be registered" bkreg_run worker add --branch main
refuses "branch: develop cannot be registered" bkreg_run worker add --branch develop
refuses "branch: HEAD is not a branch" bkreg_run worker add --branch HEAD
refuses "branch: a name with .. is refused" bkreg_run worker add --branch 'feature/a..b'
refuses "branch: a name that starts with a dash is refused" bkreg_run worker add --branch -x
refuses "branch: a second registration of the same branch is refused" bkreg_run worker add --branch feature/b1
check "branch: a thread entry on feature/b2 is registered" bkreg_run worker add w-dup "$bk/wt-b" feature/b2
refuses "branch: a branch that another worker entry names is refused" bkreg_run worker add --branch feature/b2
check "branch: that other entry is removed again" bkreg_run worker remove w-dup
check "branch: a thread entry on the second worktree (precedence)" bkreg_run worker add w-thr "$bk/wt-b"

# The worker guard: the session directory's branch binds the worktree T3 Code created.
GUARD_DIR=$bk/wt-a expect_allow "branch: a session on the registered branch edits inside its worktree" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$bk/wt-a/src/new.rs\"}")" "${BKW[@]}"
GUARD_DIR=$bk/wt-a expect_deny "branch: the same session cannot edit outside its worktree" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/x\"}")" "${BKW[@]}"
GUARD_DIR=$bk/wt-a/src expect_deny "branch: a session in a subdirectory is bound through the toplevel" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/x\"}")" "${BKW[@]}"
GUARD_DIR=$bk/wt-a/src expect_allow "branch: the toplevel of a subdirectory session is writable" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$bk/wt-a/top.txt\"}")" "${BKW[@]}"
GUARD_DIR=$bk/wt-b expect_allow "branch: an unregistered branch is not guarded" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/x\"}")" "${BKW[@]}"
GUARD_DIR=$bk/wt-detached expect_allow "branch: a detached HEAD matches no branch key" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/x\"}")" "${BKW[@]}"
GUARD_DIR=$bk/plain expect_allow "branch: a directory outside any repository matches no branch key" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/x\"}")" "${BKW[@]}"
GUARD_DIR=$bk/wt-a expect_deny "branch: a bound worker cannot push main" "$WORKER" \
  "$(bash_call "git -C $bk/wt-a push origin main")" "${BKW[@]}"
GUARD_DIR=$bk/wt-a expect_deny "branch: a bound worker cannot push another worker's branch" "$WORKER" \
  "$(bash_call "git -C $bk/wt-a push origin feature/b2")" "${BKW[@]}"
GUARD_DIR=$bk/wt-a expect_allow "branch: a bound worker pushes its own branch" "$WORKER" \
  "$(bash_call "git -C $bk/wt-a push origin feature/b1")" "${BKW[@]}"
GUARD_DIR=$bk/wt-a expect_deny "branch: a bound worker cannot switch away from its branch" "$WORKER" \
  "$(bash_call "git -C $bk/wt-a switch -c other")" "${BKW[@]}"
GUARD_DIR=$bk/wt-a expect_deny "branch: a bound worker cannot checkout another branch" "$WORKER" \
  "$(bash_call "git -C $bk/wt-a checkout main")" "${BKW[@]}"
GUARD_DIR=$bk/wt-a expect_deny "branch: a bound worker cannot rename its branch" "$WORKER" \
  "$(bash_call "git -C $bk/wt-a branch -m renamed")" "${BKW[@]}"
GUARD_DIR=$bk/wt-a expect_allow "branch: a bound worker may run read-only git" "$WORKER" \
  "$(bash_call "git -C $bk/wt-a status")" "${BKW[@]}"
GUARD_DIR=$bk/wt-a expect_allow "branch: a bound worker may restore files without moving its branch" "$WORKER" \
  "$(bash_call "git -C $bk/wt-a restore a.txt")" "${BKW[@]}"
GUARD_GONE=1 expect_deny "branch: a removed session directory is refused while a branch is registered" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/x\"}")" "${BKW[@]}"

# Precedence: environment, then thread entry, then path key, then branch key.
GUARD_DIR=$bk/wt-a expect_deny "precedence: the thread entry beats the branch key" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$bk/wt-a/src/a.rs\"}")" "${BKW[@]}" T3CODE_THREAD_ID=w-thr
GUARD_DIR=$bk/wt-a expect_allow "precedence: the thread entry's worktree is writable" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$bk/wt-b/src/a.rs\"}")" "${BKW[@]}" T3CODE_THREAD_ID=w-thr
GUARD_DIR=$bk/wt-a expect_allow "precedence: the environment worktree beats the branch key" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$bk/wt-b/src/a.rs\"}")" "${BKW[@]}" PLAYBOOK_WORKER_WORKTREE="$bk/wt-b"
check "precedence: a path key for a subdirectory of the bound worktree" \
  bkreg_run worker add --path "$bk/wt-a/src" inner
GUARD_DIR=$bk/wt-a/src expect_deny "precedence: the path key beats the branch key" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$bk/wt-a/top.txt\"}")" "${BKW[@]}"
GUARD_DIR=$bk/wt-a/src expect_allow "precedence: the path key's own tree is writable" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$bk/wt-a/src/q.rs\"}")" "${BKW[@]}"
check "precedence: the path key is removed again" bkreg_run worker remove --path "$bk/wt-a/src"
check "precedence: the thread entry is removed again" bkreg_run worker remove w-thr

# Inactive guard: no session key matches, so it exits before reading stdin.
GUARD_DIR=$bk/plain open_stdin_guard "$WORKER" "${BKW[@]}"
if [ "$RC" -eq 0 ]; then
  pass=$((pass + 1))
else
  fail=$((fail + 1))
  echo "FAIL: branch: an unmatched session must exit before reading stdin (rc $RC)"
fi
GUARD_DIR=$bk/wt-a open_stdin_guard "$WORKER" "${BKW[@]}"
if [ "$RC" -eq 124 ]; then
  pass=$((pass + 1))
else
  fail=$((fail + 1))
  echo "FAIL: branch: a matched session must read stdin (rc $RC)"
fi

# Coordinator gate: an active coordinator may register branches; a draining one may not.
expect_allow "gate: an active coordinator may register a worker branch" "$COORD" \
  "$(bash_call 'playbook-registry.sh worker add --branch feature/x')" "${COORD_ENV[@]}"
expect_deny "gate: a draining coordinator cannot register a worker branch" "$COORD" \
  "$(bash_call 'playbook-registry.sh worker add --branch feature/x')" "${drain_env_s[@]}"

# Reviewer: a snapshot keyed by a review branch, confined by the reviewer guard.
bkroot=$(bkreg_run review snapshot --branch review/1-abc "$bkrepo" "$bkbase" "$bkhead" 2>"$tmp/check-err") || bkroot=""
check "branch review: the snapshot is built and printed" test -n "$bkroot" -a -f "$bkroot/tree/a.txt"
check "branch review: the snapshot is the head tree and has no .git" \
  bash -c "grep -qx two '$bkroot/tree/a.txt' && test ! -e '$bkroot/tree/.git'"
check "branch review: the registry key is branch:<review branch>" \
  jq -e --arg r "$bkroot" '.["branch:review/1-abc"].snapshot_root == $r and .["branch:review/1-abc"].branch == "review/1-abc"' "$bkrev"
refuses "branch review: a branch outside review/ is refused" bkreg_run review snapshot --branch feature/zz "$bkrepo" "$bkbase" "$bkhead"
refuses "branch review: a protected branch is refused" bkreg_run review snapshot --branch main "$bkrepo" "$bkbase" "$bkhead"
refuses "branch review: a second snapshot on the same branch is refused" bkreg_run review snapshot --branch review/1-abc "$bkrepo" "$bkbase" "$bkhead"
refuses "branch review: --branch cannot combine with --worktree" bkreg_run review snapshot --branch review/9-x --worktree "$bkrepo" "$bkbase" "$bkhead"
check "branch review: refused snapshots leave no registration behind" \
  jq -e 'keys == ["branch:review/1-abc"]' "$bkrev"
GUARD_DIR=$bk/wt-rev expect_allow "branch review: the reviewer reads inside the snapshot" "$REVIEWER" \
  "$(tool_call Read "{\"file_path\":\"$bkroot/tree/a.txt\"}")" "${BKR[@]}"
GUARD_DIR=$bk/wt-rev expect_deny "branch review: a read outside the snapshot is denied" "$REVIEWER" \
  "$(tool_call Read "{\"file_path\":\"$out/secret.txt\"}")" "${BKR[@]}"
GUARD_DIR=$bk/wt-rev expect_deny "branch review: the reviewer cannot read its own checkout" "$REVIEWER" \
  "$(tool_call Read "{\"file_path\":\"$bk/wt-rev/a.txt\"}")" "${BKR[@]}"
GUARD_DIR=$bk/wt-rev expect_deny "branch review: the reviewer has no shell" "$REVIEWER" \
  "$(bash_call 'ls')" "${BKR[@]}"
GUARD_DIR=$bk/wt-b expect_allow "branch review: an unregistered branch is not guarded" "$REVIEWER" \
  "$(tool_call Read "{\"file_path\":\"$out/secret.txt\"}")" "${BKR[@]}"

check "branch review: the first match recorded the review worktree as a path key" \
  jq -e --arg p "$bkrev_wt" '.[$p].branch == "review/1-abc" and .[$p].branch_bound == true' "$bkrev"
# Teardown: the snapshot, the registration, the T3 worktree and the review branch go.
check "branch teardown: review remove --branch removes the registration" \
  bkreg_run review remove --branch review/1-abc
check "branch teardown: the snapshot is deleted" test ! -e "$bkroot"
check "branch teardown: the review worktree is removed" \
  bash -c "! git -C '$bkrepo' worktree list --porcelain | grep -qx 'worktree $bkrev_wt'"
check "branch teardown: the review branch with no commit beyond origin/main is deleted" \
  bash -c "! git -C '$bkrepo' rev-parse -q --verify refs/heads/review/1-abc"
check "branch teardown: the registration is gone" jq -e 'has("branch:review/1-abc") | not' "$bkrev"
check "branch teardown: the path key of the review worktree is gone with it" \
  jq -e --arg p "$bkrev_wt" 'has($p) | not' "$bkrev"
# A review branch with a commit beyond origin/main keeps its branch; its clean worktree still goes.
git -C "$bkrepo" worktree add -q -b review/2-keep "$bk/wt-keep" "$bkhead"
keep_root=$(bkreg_run review snapshot --branch review/2-keep "$bkrepo" "$bkbase" "$bkhead" 2>"$tmp/check-err") || keep_root=""
check "branch teardown: the kept review's snapshot is registered" test -n "$keep_root" -a -d "$keep_root/tree"
bkreg_run review remove --branch review/2-keep >/dev/null 2>"$tmp/teardown-err" || true
check "branch teardown: a kept branch is not deleted" git -C "$bkrepo" rev-parse -q --verify refs/heads/review/2-keep
check "branch teardown: the kept review's snapshot is deleted" test ! -e "$keep_root"
check "branch teardown: the kept review's registration is gone" jq -e 'has("branch:review/2-keep") | not' "$bkrev"
check "branch teardown: the kept branch's stderr names it" grep -q 'review/2-keep' "$tmp/teardown-err"
# --keep-branch: the registration, the snapshot and the clean worktree go, and the branch stays.
# origin/main moves to the head first, so review/3-kb has no commit beyond it. The default
# teardown would then delete it with -D; only --keep-branch can keep it.
git -C "$bkrepo" update-ref refs/remotes/origin/main "$bkhead"
git -C "$bkrepo" worktree add -q -b review/3-kb "$bk/wt-kb" "$bkhead"
kb_root=$(bkreg_run review snapshot --branch review/3-kb "$bkrepo" "$bkbase" "$bkhead" 2>"$tmp/check-err") || kb_root=""
check "keep-branch: the snapshot is registered" test -n "$kb_root" -a -d "$kb_root/tree"
check "keep-branch: the teardown succeeds" bkreg_run review remove --branch review/3-kb --keep-branch
check "keep-branch: the branch is kept, not deleted with -D" \
  git -C "$bkrepo" rev-parse -q --verify refs/heads/review/3-kb
check "keep-branch: the registration is gone" jq -e 'has("branch:review/3-kb") | not' "$bkrev"
check "keep-branch: the snapshot is deleted" test ! -e "$kb_root"
check "keep-branch: the clean worktree is removed" \
  bash -c "! git -C '$bkrepo' worktree list --porcelain | grep -qx 'worktree $bk/wt-kb'"
check "keep-branch: git branch -d, the caller's own rule, deletes it afterwards" \
  git -C "$bkrepo" branch -d review/3-kb
# The same setup without --keep-branch deletes the branch, so the case above discriminates.
git -C "$bkrepo" worktree add -q -b review/4-dflt "$bk/wt-dflt" "$bkhead"
dflt_root=$(bkreg_run review snapshot --branch review/4-dflt "$bkrepo" "$bkbase" "$bkhead" 2>"$tmp/check-err") || dflt_root=""
check "default teardown: the snapshot is registered" test -n "$dflt_root" -a -d "$dflt_root/tree"
check "default teardown: the teardown succeeds" bkreg_run review remove --branch review/4-dflt
check "default teardown: the branch with no commit beyond origin/main is deleted" \
  bash -c "! git -C '$bkrepo' rev-parse -q --verify refs/heads/review/4-dflt"
# A locked review worktree is refused by the branch teardown, with --keep-branch and without it,
# before anything is unregistered or deleted: the registration, the snapshot, the worktree and the
# branch all stay, and the command exits 1. The worktree is clean, so only the lock refuses it.
git -C "$bkrepo" worktree add -q -b review/5-lock "$bk/wt-lock" "$bkhead"
lock_root=$(bkreg_run review snapshot --branch review/5-lock "$bkrepo" "$bkbase" "$bkhead" 2>"$tmp/check-err") || lock_root=""
check "locked branch: the snapshot is registered" test -n "$lock_root" -a -d "$lock_root/tree"
git -C "$bkrepo" worktree lock "$bk/wt-lock"
refuses "locked branch: --keep-branch refuses a locked worktree" \
  bkreg_run review remove --branch review/5-lock --keep-branch
check "locked branch: the keep-branch refusal names the branch" grep -q 'review/5-lock' "$tmp/refuse-err"
check "locked branch: the keep-branch refusal keeps the registration" jq -e 'has("branch:review/5-lock")' "$bkrev"
check "locked branch: the keep-branch refusal keeps the snapshot" test -d "$lock_root/tree"
check "locked branch: the keep-branch refusal keeps the locked worktree" \
  bash -c "git -C '$bkrepo' worktree list --porcelain | grep -qx 'worktree $bk/wt-lock'"
check "locked branch: the keep-branch refusal keeps the branch" \
  git -C "$bkrepo" rev-parse -q --verify refs/heads/review/5-lock
refuses "locked branch: the default teardown refuses a locked worktree too" \
  bkreg_run review remove --branch review/5-lock
check "locked branch: the default refusal keeps the registration" jq -e 'has("branch:review/5-lock")' "$bkrev"
check "locked branch: the default refusal keeps the snapshot" test -d "$lock_root/tree"
check "locked branch: the default refusal keeps the branch" \
  git -C "$bkrepo" rev-parse -q --verify refs/heads/review/5-lock
git -C "$bkrepo" worktree unlock "$bk/wt-lock"
check "locked branch: once unlocked, --keep-branch tears the review down" \
  bkreg_run review remove --branch review/5-lock --keep-branch
check "locked branch: the unlocked teardown keeps the branch" \
  git -C "$bkrepo" rev-parse -q --verify refs/heads/review/5-lock
check "locked branch: the unlocked teardown deletes the snapshot" test ! -e "$lock_root"
# An absent branch worktree (its directory removed, git still has the record): the teardown leaves the
# check to git, which removes the unlocked record. Both --keep-branch and the default teardown
# unregister, and a locked record is refused before anything is unregistered.
git -C "$bkrepo" worktree add -q -b review/6-abs "$bk/wt-abs" "$bkhead"
abs_root=$(bkreg_run review snapshot --branch review/6-abs "$bkrepo" "$bkbase" "$bkhead" 2>"$tmp/check-err") || abs_root=""
check "absent branch: the snapshot is registered" test -n "$abs_root" -a -d "$abs_root/tree"
rm -rf -- "$bk/wt-abs"
check "absent branch: the default teardown succeeds with the directory gone" \
  bkreg_run review remove --branch review/6-abs
check "absent branch: the registration is gone" jq -e 'has("branch:review/6-abs") | not' "$bkrev"
check "absent branch: git no longer lists the removed worktree" \
  bash -c "! git -C '$bkrepo' worktree list --porcelain | grep -qx 'worktree $bk/wt-abs'"
check "absent branch: the snapshot is deleted" test ! -e "$abs_root"
git -C "$bkrepo" worktree add -q -b review/7-abs-kb "$bk/wt-abs-kb" "$bkhead"
abs_kb_root=$(bkreg_run review snapshot --branch review/7-abs-kb "$bkrepo" "$bkbase" "$bkhead" 2>"$tmp/check-err") || abs_kb_root=""
check "absent keep-branch: the snapshot is registered" test -n "$abs_kb_root" -a -d "$abs_kb_root/tree"
rm -rf -- "$bk/wt-abs-kb"
check "absent keep-branch: --keep-branch succeeds with the directory gone" \
  bkreg_run review remove --branch review/7-abs-kb --keep-branch
check "absent keep-branch: the registration is gone" jq -e 'has("branch:review/7-abs-kb") | not' "$bkrev"
check "absent keep-branch: git no longer lists the removed worktree" \
  bash -c "! git -C '$bkrepo' worktree list --porcelain | grep -qx 'worktree $bk/wt-abs-kb'"
check "absent keep-branch: the branch is kept" git -C "$bkrepo" rev-parse -q --verify refs/heads/review/7-abs-kb
git -C "$bkrepo" worktree add -q -b review/8-abs-lock "$bk/wt-abs-lock" "$bkhead"
abs_lock_root=$(bkreg_run review snapshot --branch review/8-abs-lock "$bkrepo" "$bkbase" "$bkhead" 2>"$tmp/check-err") || abs_lock_root=""
check "absent locked branch: the snapshot is registered" test -n "$abs_lock_root" -a -d "$abs_lock_root/tree"
git -C "$bkrepo" worktree lock "$bk/wt-abs-lock"
rm -rf -- "$bk/wt-abs-lock"
refuses "absent locked branch: --keep-branch refuses a locked record whose directory is gone" \
  bkreg_run review remove --branch review/8-abs-lock --keep-branch
check "absent locked branch: the refusal keeps the registration" jq -e 'has("branch:review/8-abs-lock")' "$bkrev"
check "absent locked branch: the refusal keeps the branch" git -C "$bkrepo" rev-parse -q --verify refs/heads/review/8-abs-lock
check "absent locked branch: the refusal keeps git's record" \
  bash -c "git -C '$bkrepo' worktree list --porcelain | grep -qx 'worktree $bk/wt-abs-lock'"
git -C "$bkrepo" worktree unlock "$bk/wt-abs-lock"
check "absent locked branch: once unlocked, --keep-branch tears the review down" \
  bkreg_run review remove --branch review/8-abs-lock --keep-branch
check "absent locked branch: the unlocked teardown removes the registration" jq -e 'has("branch:review/8-abs-lock") | not' "$bkrev"
refuses "keep-branch: --keep-branch needs --branch" bkreg_run review remove --path "$tmp" --keep-branch
refuses "keep-branch: --keep-branch cannot follow a thread id" bkreg_run review remove rv-x --keep-branch
refuses "keep-branch: a bare --keep-branch is refused" bkreg_run review remove --keep-branch
refuses "keep-branch: a stray argument after --keep-branch is refused" \
  bkreg_run review remove --branch review/3-x --keep-branch extra
check "branch teardown: worker remove --branch unregisters" bkreg_run worker remove --branch feature/b1
GUARD_DIR=$bk/wt-a expect_allow "branch teardown: an unregistered branch is no longer guarded" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/x\"}")" "${BKW[@]}"

# ── Sticky path binding: the first branch match records the worktree as a path key ──
# On the first branch-key match the guard records a path key for the worktree toplevel
# of the session, in the same registry, in one locked write. Later lookups match that
# key first, so a detached HEAD in the worktree (a rebase) stays guarded. A second
# worktree on the same branch is refused. A registry that cannot be written, or that is
# locked, denies the call: the guard fails closed.
sk=$tmp/sticky
skreg=$sk/workers.json
skrev=$sk/reviews.json
mkdir -p "$sk"
echo '{}' >"$skreg"
echo '{}' >"$skrev"
SKW=(PLAYBOOK_WORKER_REGISTRY="$skreg")

# skreg_run <args...>: playbook-registry.sh with the sticky test registries.
skreg_run() {
  (cd "$tmp" && env -i PATH="$PATH" HOME="$home" PLAYBOOK_WORKER_REGISTRY="$skreg" \
    PLAYBOOK_REVIEW_REGISTRY="$skrev" PLAYBOOK_COORDINATOR_REGISTRY="$pcoord" \
    PLAYBOOK_WORKTREES_ROOT="$sk/worktrees" bash "$hooks/playbook-registry.sh" "$@")
}

# reg_same <file> <checksum>: the file still has that checksum (cksum of its bytes).
reg_same() { [ "$(cksum <"$1")" = "$2" ]; }

# expect_deny_with <name> <pattern> <guard> <json> [VAR=value ...]: a deny whose reason
# on stderr matches <pattern>.
expect_deny_with() {
  local name=$1 pattern=$2 guard=$3 json=$4
  shift 4
  run_guard "$guard" "$json" "$@"
  if [ "$RC" -eq 2 ] && grep -q -- "$pattern" <<<"$ERR" \
    && jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$OUT" >/dev/null 2>&1; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    echo "FAIL (expected deny with '$pattern', exit $RC): $name -- stdout: $OUT stderr: $ERR"
  fi
}

# sticky_expect <rc> <name> <registry> <branch> <toplevel>: record_sticky_path returns <rc>.
sticky_expect() {
  local want=$1 name=$2 got=0
  shift 2
  (
    . "$hooks/guard-lib.sh"
    record_sticky_path "$@"
  ) >/dev/null 2>&1 || got=$?
  if [ "$got" = "$want" ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    echo "FAIL (record_sticky_path returned $got, expected $want): $name"
  fi
}

git -C "$bkrepo" worktree add -q -b feature/s1 "$sk/wt-s1" "$bkbase"
git -C "$bkrepo" worktree add -q -f "$sk/wt-s2" feature/s1
git -C "$bkrepo" worktree add -q -b feature/rb "$sk/wt-rb" "$bkbase"
git -C "$bkrepo" worktree add -q -b feature/wf "$sk/wt-wf" "$bkbase"
git -C "$bkrepo" worktree add -q -b feature/lk "$sk/wt-lk" "$bkbase"
git -C "$bkrepo" worktree add -q -b review/9-sk "$sk/wt-rv" "$bkbase"

# record_sticky_path, unit level: the verdicts and the no-overwrite rule, on fixtures.
ureg=$sk/unit.json
echo '{"branch:feature/u1": {"branch": "feature/u1"}}' >"$ureg"
sticky_expect 0 "record: the first record writes the path key" "$ureg" feature/u1 "$sk/u1-wt"
check "record: the path key holds the branch entry, worktree and branch_bound" \
  jq -e --arg p "$sk/u1-wt" '.[$p] == {branch: "feature/u1", worktree: $p, branch_bound: true}' "$ureg"
before=$(cksum <"$ureg")
sticky_expect 0 "record: a repeat record of the same worktree is a no-op" "$ureg" feature/u1 "$sk/u1-wt"
check "record: the repeat leaves the registry byte-identical" reg_same "$ureg" "$before"
sticky_expect 3 "record: a second worktree on the same branch is refused" "$ureg" feature/u1 "$sk/u1-wt2"
check "record: the refused second worktree adds no key" reg_same "$ureg" "$before"
jq -n --arg p "$sk/u2-wt" '{"branch:feature/u2": {branch: "feature/u2"}, ($p): {branch: "other", worktree: $p}}' >"$sk/unit2.json"
before2=$(cksum <"$sk/unit2.json")
sticky_expect 3 "record: a path key held by another entry is never overwritten" "$sk/unit2.json" feature/u2 "$sk/u2-wt"
check "record: the held key is left as it was" reg_same "$sk/unit2.json" "$before2"
echo '{}' >"$sk/unit3.json"
sticky_expect 4 "record: a branch key that is gone cannot be recorded" "$sk/unit3.json" feature/u3 "$sk/u3-wt"
echo '{"branch:feature/u4": {"branch": "feature/u4"}}' >"$sk/unit4.json"
mkdir "$sk/unit4.json.lock"
sticky_expect 4 "record: a registry locked by another writer fails closed" "$sk/unit4.json" feature/u4 "$sk/u4-wt"
rmdir "$sk/unit4.json.lock"
check "record: the locked registry gained no key" jq -e 'keys == ["branch:feature/u4"]' "$sk/unit4.json"

# The worker guard: the first match records the worktree, a repeat changes nothing.
check "sticky: worker add --branch registers feature/s1" skreg_run worker add --branch feature/s1
GUARD_DIR=$sk/wt-s1 expect_allow "sticky: the first match on the branch binds the worktree" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$sk/wt-s1/a.rs\"}")" "${SKW[@]}"
check "sticky: the first match records the worktree toplevel as a branch-bound path key" \
  jq -e --arg p "$(realpath "$sk/wt-s1")" '.[$p] == {branch: "feature/s1", worktree: $p, branch_bound: true}' "$skreg"
before=$(cksum <"$skreg")
GUARD_DIR=$sk/wt-s1 expect_allow "sticky: a repeat match in the worktree is allowed" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$sk/wt-s1/b.rs\"}")" "${SKW[@]}"
check "sticky: a repeat match leaves the registry byte-identical" reg_same "$skreg" "$before"

# A detached HEAD during a rebase stays guarded through the path key.
check "rebase: worker add --branch registers feature/rb" skreg_run worker add --branch feature/rb
echo rb >"$sk/wt-rb/a.txt"
git -C "$sk/wt-rb" commit -qam rb
GUARD_DIR=$sk/wt-rb expect_allow "rebase: the branch-bound session edits its worktree before the rebase" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$sk/wt-rb/a.rs\"}")" "${SKW[@]}"
git -C "$sk/wt-rb" rebase -q main >/dev/null 2>&1 || true
check "rebase: the rebase stopped on a conflict" bash -c "git -C '$sk/wt-rb' status | grep -q 'rebase in progress'"
check "rebase: HEAD is detached mid-rebase" bash -c "! git -C '$sk/wt-rb' symbolic-ref -q HEAD >/dev/null"
GUARD_DIR=$sk/wt-rb expect_deny "rebase: a detached HEAD stays guarded: a write outside the worktree is denied" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/x\"}")" "${SKW[@]}"
GUARD_DIR=$sk/wt-rb expect_allow "rebase: a detached HEAD: a write inside the worktree is allowed" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$sk/wt-rb/a.txt\"}")" "${SKW[@]}"
GUARD_DIR=$sk/wt-rb expect_deny "rebase: a detached HEAD: a push to main is denied" "$WORKER" \
  "$(bash_call "git -C $sk/wt-rb push origin main")" "${SKW[@]}"
GUARD_DIR=$sk/wt-rb expect_deny "rebase: a detached HEAD: the bound branch cannot be switched" "$WORKER" \
  "$(bash_call "git -C $sk/wt-rb switch main")" "${SKW[@]}"
GUARD_DIR=$sk/wt-rb expect_allow "rebase: a detached HEAD: the rebase may continue in the worktree" "$WORKER" \
  "$(bash_call "git -C $sk/wt-rb rebase --continue")" "${SKW[@]}"

# A second worktree on the same branch is refused with a reason, and gets no binding.
GUARD_DIR=$sk/wt-s2 expect_deny_with "second worktree: a session on the same branch in another worktree is refused" \
  "already bound to another worktree" "$WORKER" "$(tool_call Edit "{\"file_path\":\"$sk/wt-s2/a.rs\"}")" "${SKW[@]}"
check "second worktree: the refused worktree gets no path key" \
  jq -e --arg p "$(realpath "$sk/wt-s2")" 'has($p) | not' "$skreg"
GUARD_DIR=$sk/wt-s1 expect_allow "second worktree: the first worktree stays bound and writable" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$sk/wt-s1/c.rs\"}")" "${SKW[@]}"
GUARD_DIR=$sk/wt-s1 expect_deny "second worktree: the first worktree is still guarded" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/x\"}")" "${SKW[@]}"

# Removal clears the branch key and its path key together, and nothing else.
check "remove: worker remove --branch removes the branch key" skreg_run worker remove --branch feature/s1
check "remove: the path key of the bound worktree is removed with it" \
  jq -e --arg p "$(realpath "$sk/wt-s1")" 'has($p) | not' "$skreg"
check "remove: the path key of another branch is kept" \
  jq -e --arg p "$(realpath "$sk/wt-rb")" 'has($p)' "$skreg"
GUARD_DIR=$sk/wt-s1 expect_allow "remove: the removed worktree is no longer guarded" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/x\"}")" "${SKW[@]}"

# A registry that cannot be written denies the first call and leaves no trace.
check "write failure: worker add --branch registers feature/wf" skreg_run worker add --branch feature/wf
mkdir -p "$sk/shim"
printf '#!/bin/sh\nexit 1\n' >"$sk/shim/mv"
chmod +x "$sk/shim/mv"
before=$(cksum <"$skreg")
GUARD_DIR=$sk/wt-wf expect_deny_with "write failure: a registry that cannot be written denies the first call" \
  "could not record" "$WORKER" "$(tool_call Edit "{\"file_path\":\"$sk/wt-wf/a.rs\"}")" "${SKW[@]}" PATH="$sk/shim:$PATH"
check "write failure: the registry is unchanged" reg_same "$skreg" "$before"
check "write failure: no lock is left behind" test ! -e "$skreg.lock"
check "write failure: no temporary file is left behind" bash -c "! ls '$sk'/workers.json.* >/dev/null 2>&1"
GUARD_DIR=$sk/wt-wf expect_allow "write failure: once the registry is writable the first call binds" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$sk/wt-wf/a.rs\"}")" "${SKW[@]}"

# A registry locked by another writer also denies the first call, and binds nothing.
check "lock: worker add --branch registers feature/lk" skreg_run worker add --branch feature/lk
mkdir "$skreg.lock"
before=$(cksum <"$skreg")
GUARD_DIR=$sk/wt-lk expect_deny_with "lock: a registry held by another writer denies the first call" \
  "could not record" "$WORKER" "$(tool_call Edit "{\"file_path\":\"$sk/wt-lk/a.rs\"}")" "${SKW[@]}"
check "lock: the registry gained no path key while locked" reg_same "$skreg" "$before"
rmdir "$skreg.lock"
GUARD_DIR=$sk/wt-lk expect_allow "lock: once the lock is released the first call binds" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$sk/wt-lk/a.rs\"}")" "${SKW[@]}"

# The reviewer guard shares the rule: a review branch records its worktree and fails closed.
jq -n --arg k "branch:review/9-sk" '{($k): {snapshot_root: "/nonexistent-snapshot", package_id: "p", branch: "review/9-sk"}}' >"$skrev"
mkdir "$skrev.lock"
GUARD_DIR=$sk/wt-rv expect_deny_with "reviewer: a locked review registry denies the first call" \
  "could not record" "$REVIEWER" "$(tool_call Read "{\"file_path\":\"$sk/wt-rv/a.md\"}")" PLAYBOOK_REVIEW_REGISTRY="$skrev"
rmdir "$skrev.lock"
GUARD_DIR=$sk/wt-rv expect_deny_with "reviewer: once the lock is released the call binds, then the snapshot check denies" \
  "snapshot_root does not resolve" "$REVIEWER" "$(tool_call Read "{\"file_path\":\"$sk/wt-rv/a.md\"}")" \
  PLAYBOOK_REVIEW_REGISTRY="$skrev"
check "reviewer: the review worktree is recorded as a path key" \
  jq -e --arg p "$(realpath "$sk/wt-rv")" '.[$p].branch == "review/9-sk" and .[$p].branch_bound == true' "$skrev"

# ── Review round 1 ─────────────────────────────────────────────────────
# One group per finding of the review. Each regression case fails on 6db2a6b and passes
# after the fix. Fixtures are fresh per group, so no group depends on another's registry.
r1=$tmp/r1
mkdir -p "$r1"
r1repo=$r1/repo
mkdir -p "$r1repo"
git -C "$r1repo" init -q -b main
git -C "$r1repo" config user.name fixture
git -C "$r1repo" config user.email fixture@example.invalid
git -C "$r1repo" config commit.gpgsign false
git -C "$r1repo" config core.hooksPath ''
echo base >"$r1repo/a.txt"
git -C "$r1repo" add -A
git -C "$r1repo" commit -qm base
r1base=$(git -C "$r1repo" rev-parse HEAD)
git -C "$r1repo" worktree add -q -b feature/r1 "$r1/wt-r1" "$r1base"
git -C "$r1repo" worktree add -q -b feature/r2 "$r1/wt-r2" "$r1base"

# r1reg <registry-kind> <file> <args...>: run playbook-registry.sh as a thread, with the
# worker, review and coordinator registries of this round. The caller's thread is
# $R1_THREAD (empty for none); the registry file of the kind is <file>.
r1reg() {
  local kind=$1 file=$2
  shift 2
  local vars=(PLAYBOOK_WORKER_REGISTRY="$r1/none-workers.json" PLAYBOOK_REVIEW_REGISTRY="$r1/none-reviews.json"
    PLAYBOOK_COORDINATOR_REGISTRY="$r1/none-coords.json" PLAYBOOK_WORKTREES_ROOT="$r1/worktrees")
  case $kind in
    worker) vars[0]=PLAYBOOK_WORKER_REGISTRY=$file ;;
    review) vars[1]=PLAYBOOK_REVIEW_REGISTRY=$file ;;
    coord) vars[2]=PLAYBOOK_COORDINATOR_REGISTRY=$file ;;
  esac
  (cd "$tmp" && env -i PATH="$PATH" HOME="$home" "${vars[@]}" ${R1_THREAD:+T3CODE_THREAD_ID=$R1_THREAD} \
    bash "$hooks/playbook-registry.sh" "$@")
}

# ── Finding 1: a worker may not change its worktree; only `worktree list` passes ──
r1w1=$r1/w-f1.json
echo '{}' >"$r1w1"
check "f1: worker add --path registers the worktree before its launch" r1reg worker "$r1w1" worker add --path "$r1/wt-r1" feature/r1
GUARD_DIR=$r1/wt-r1 expect_deny "f1: a path-keyed worker may not add a worktree outside its own" "$WORKER" \
  "$(bash_call "git -C $r1/wt-r1 worktree add /outside/x")" PLAYBOOK_WORKER_REGISTRY="$r1w1"
GUARD_DIR=$r1/wt-r1 expect_deny "f1: a path-keyed worker may not move its worktree" "$WORKER" \
  "$(bash_call "git -C $r1/wt-r1 worktree move $r1/wt-r1 $r1/moved")" PLAYBOOK_WORKER_REGISTRY="$r1w1"
GUARD_DIR=$r1/wt-r1 expect_allow "f1: a path-keyed worker may list worktrees" "$WORKER" \
  "$(bash_call "git -C $r1/wt-r1 worktree list")" PLAYBOOK_WORKER_REGISTRY="$r1w1"

# ── Finding 2: pushd, popd and cd - are refused; a thread stays bound wherever its shell is ──
GUARD_DIR=$r1/wt-r1 expect_deny "f2: pushd is refused" "$WORKER" \
  "$(bash_call "pushd $r1/wt-r1")" PLAYBOOK_WORKER_REGISTRY="$r1w1"
GUARD_DIR=$r1/wt-r1 expect_deny "f2: popd is refused" "$WORKER" \
  "$(bash_call "popd")" PLAYBOOK_WORKER_REGISTRY="$r1w1"
GUARD_DIR=$r1/wt-r1 expect_deny "f2: cd - is refused, it returns to an unchecked directory" "$WORKER" \
  "$(bash_call "cd -")" PLAYBOOK_WORKER_REGISTRY="$r1w1"

r1w2=$r1/w-f2b.json
echo '{}' >"$r1w2"
check "f2: worker add --branch registers feature/r1" r1reg worker "$r1w2" worker add --branch feature/r1
GUARD_DIR=$r1/wt-r1 expect_allow "f2: the first branch match binds the worktree and pins the thread" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$r1/wt-r1/a.txt\"}")" PLAYBOOK_WORKER_REGISTRY="$r1w2" T3CODE_THREAD_ID=pin-b
check "f2: the thread id is recorded as a pin on the worktree's entry" \
  jq -e --arg p "$(realpath "$r1/wt-r1")" '.["pin-b"].pinned_to == $p and .["pin-b"].branch_bound == true and .["pin-b"].worktree == $p' "$r1w2"
GUARD_DIR=$out expect_deny "f2: a pinned thread stays bound when its shell is outside the worktree" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/x\"}")" PLAYBOOK_WORKER_REGISTRY="$r1w2" T3CODE_THREAD_ID=pin-b
GUARD_DIR=$out expect_deny "f2: a pinned thread still may not switch its branch from elsewhere" "$WORKER" \
  "$(bash_call "git -C $r1/wt-r1 switch main")" PLAYBOOK_WORKER_REGISTRY="$r1w2" T3CODE_THREAD_ID=pin-b

r1w3=$r1/w-f2p.json
echo '{}' >"$r1w3"
check "f2: worker add --path registers wt-r2" r1reg worker "$r1w3" worker add --path "$r1/wt-r2" feature/r2
GUARD_DIR=$r1/wt-r2 expect_allow "f2: the first path match binds the worktree and pins the thread" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$r1/wt-r2/a.txt\"}")" PLAYBOOK_WORKER_REGISTRY="$r1w3" T3CODE_THREAD_ID=pin-p
GUARD_DIR=$out expect_deny "f2: a thread pinned by its path match stays bound from elsewhere" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/x\"}")" PLAYBOOK_WORKER_REGISTRY="$r1w3" T3CODE_THREAD_ID=pin-p

# Removal drops the pins with their keys, and nothing else (companions: green on 6db2a6b too).
check "f2: worker remove --branch drops the thread pin with the branch" \
  r1reg worker "$r1w2" worker remove --branch feature/r1
check "f2: the removed pin is gone" jq -e 'has("pin-b") | not' "$r1w2"
GUARD_DIR=$out expect_allow "f2: after removal the thread is unbound" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/x\"}")" PLAYBOOK_WORKER_REGISTRY="$r1w2" T3CODE_THREAD_ID=pin-b
check "f2: worker remove --path drops the pin of its path key" \
  r1reg worker "$r1w3" worker remove --path "$r1/wt-r2"
check "f2: the path-form pin is gone with its key" jq -e 'keys == []' "$r1w3"

# A sticky key of a removed worktree never blocks the new one (companion: green on 6db2a6b too).
r1w4=$r1/w-f9.json
echo '{}' >"$r1w4"
check "f9: worker add --branch registers feature/r1" r1reg worker "$r1w4" worker add --branch feature/r1
GUARD_DIR=$r1/wt-r1 expect_allow "f9: the old worktree binds, recording its path key" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$r1/wt-r1/a.txt\"}")" PLAYBOOK_WORKER_REGISTRY="$r1w4" T3CODE_THREAD_ID=old-t
check "f9: worker remove --branch clears the old worktree's keys" \
  r1reg worker "$r1w4" worker remove --branch feature/r1
check "f9: the old worktree's keys are all gone" jq -e 'keys == []' "$r1w4"
check "f9: then worker add --branch is not blocked by any leftover key" \
  r1reg worker "$r1w4" worker add --branch feature/r1
GUARD_DIR=$r1/wt-r1 expect_allow "f9: the relaunched thread binds the same worktree" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$r1/wt-r1/a.txt\"}")" PLAYBOOK_WORKER_REGISTRY="$r1w4" T3CODE_THREAD_ID=new-t

# ── Finding 3: a worker may not change the guard registries; a bound caller cannot write ──
r1w5=$r1/w-f3.json
cat >"$r1w5" <<JSON
{ "w-bound": { "worktree": "$r1/wt-r1", "branch": "feature/r1" }, "$(realpath "$r1/wt-r1")": { "worktree": "$(realpath "$r1/wt-r1")", "branch": "feature/r1" } }
JSON
GUARD_DIR=$r1/wt-r1 expect_deny "f3: a worker may not run worker remove --branch on the registry" "$WORKER" \
  "$(bash_call "playbook-registry.sh worker remove --branch feature/r1")" PLAYBOOK_WORKER_REGISTRY="$r1w5"
GUARD_DIR=$r1/wt-r1 expect_allow "f3: a worker may read the registry with show" "$WORKER" \
  "$(bash_call "playbook-registry.sh show worker")" PLAYBOOK_WORKER_REGISTRY="$r1w5"
GUARD_DIR=$r1/wt-r1 expect_allow "f3: a worker may read the registry status" "$WORKER" \
  "$(bash_call "playbook-registry.sh status")" PLAYBOOK_WORKER_REGISTRY="$r1w5"
check "f3: a bound worker cannot remove its own entry through the registry" \
  bash -c "! env -i PATH='$PATH' HOME='$home' PLAYBOOK_WORKER_REGISTRY='$r1w5' PLAYBOOK_REVIEW_REGISTRY='$r1/none-reviews.json' T3CODE_THREAD_ID=w-bound bash '$hooks/playbook-registry.sh' worker remove w-bound 2>/dev/null"
check "f3: the refused removal leaves the bound entry in place" jq -e 'has("w-bound")' "$r1w5"
check "f3: a bound worker cannot register a branch through the registry" \
  bash -c "! env -i PATH='$PATH' HOME='$home' PLAYBOOK_WORKER_REGISTRY='$r1w5' PLAYBOOK_REVIEW_REGISTRY='$r1/none-reviews.json' T3CODE_THREAD_ID=w-bound bash '$hooks/playbook-registry.sh' worker add --branch feature/zz 2>/dev/null"
check "f3: the refused branch was not registered" jq -e 'has("branch:feature/zz") | not' "$r1w5"
r1rv=$r1/r-f3.json
cat >"$r1rv" <<JSON
{ "rv-bound": { "snapshot_root": "$r1/snap-none", "package_id": "p" } }
JSON
check "f3: a bound reviewer cannot remove its own review entry" \
  bash -c "! env -i PATH='$PATH' HOME='$home' PLAYBOOK_WORKER_REGISTRY='$r1/none-workers.json' PLAYBOOK_REVIEW_REGISTRY='$r1rv' T3CODE_THREAD_ID=rv-bound bash '$hooks/playbook-registry.sh' review remove rv-bound 2>/dev/null"
check "f3: the review entry is still registered" jq -e 'has("rv-bound")' "$r1rv"

# ── Finding 4: a drain-time enrollment binds only with the marker; the successor is not blocked ──
r1d=$r1/drain.json
cat >"$r1d" <<'JSON'
{ "P-q": { "state": "active", "draining": false, "generation": 1, "started_at": "2020-01-01T00:00:00Z", "cancel_count": 0, "slice": "wave-q" } }
JSON
check "f4: P-q drains under M-Q" as_thread "$r1d" P-q drain M-Q
check "f4: an unmarked thread for another slice enrolls as active" as_thread "$r1d" N-other coordinator add N-other wave-r
check "f4: that thread is active" jq -e '.["N-other"].state == "active" and .["N-other"].slice == "wave-r"' "$r1d"
check "f4: an unmarked thread with no slice enrolls as active, not as the candidate" as_thread "$r1d" N-none coordinator add N-none
check "f4: N-none is active, with no slice" jq -e '.["N-none"].state == "active" and (.["N-none"] | has("slice") | not)' "$r1d"
check "f4: the successor carries the marker and is bound as the candidate" \
  as_thread "$r1d" S-q coordinator add S-q --marker M-Q
check "f4: the successor is the candidate of P-q under the marker" \
  jq -e '.["S-q"].state == "candidate" and .["S-q"].predecessor == "P-q" and .["P-q"].candidate == "S-q"' "$r1d"
r1d3=$r1/drain-same.json
cat >"$r1d3" <<'JSON'
{ "P-r": { "state": "active", "draining": false, "generation": 1, "started_at": "2020-01-01T00:00:00Z", "cancel_count": 0, "slice": "wave-q" } }
JSON
check "f4: P-r drains under M-R" as_thread "$r1d3" P-r drain M-R
refuses "f4: an unmarked thread for the draining slice is refused" as_thread "$r1d3" N-same coordinator add N-same wave-q
check "f4: the refusal names the marker it needs" grep -q -F -- '--marker' "$tmp/refuse-err"
check "f4: the refused thread is not registered, and P-r has no candidate" \
  jq -e '(has("N-same") | not) and ((.["P-r"] | has("candidate")) | not)' "$r1d3"
refuses "f4: a wrong marker is refused" as_thread "$r1d" N-bad coordinator add N-bad --marker WRONG
check "f4: the wrong marker leaves nothing behind" jq -e 'has("N-bad") | not' "$r1d"
r1d2=$r1/drain-none.json
echo '{}' >"$r1d2"
refuses "f4: a marker with no draining shift is refused" as_thread "$r1d2" X-1 coordinator add X-1 --marker M-NONE
check "f4: that thread is not registered" jq -e 'has("X-1") | not' "$r1d2"

# ── Finding 5: two active coordinators cannot own one slice ──
r1s=$r1/slice.json
echo '{}' >"$r1s"
check "f5: A1 enrolls as active for wave-u" as_thread "$r1s" A1 coordinator add A1 wave-u
refuses "f5: a second active coordinator for wave-u is refused" as_thread "$r1s" A2 coordinator add A2 wave-u
check "f5: the refused coordinator is not registered" jq -e 'has("A2") | not' "$r1s"
check "f5: A3 enrolls as active for another slice" as_thread "$r1s" A3 coordinator add A3 wave-v
check "f5: a re-run of A1 changes nothing" as_thread "$r1s" A1 coordinator add A1 wave-u
check "f5: A1 keeps its slice" jq -e '.A1.slice == "wave-u" and .A1.state == "active"' "$r1s"

# ── Finding 6: a stale lock is broken; a live owner's lock is kept ──
bash -c 'exit 0' &
dead=$!
wait "$dead" 2>/dev/null || true
now_s=$(date +%s)

r1l1=$r1/lock-dead.json
echo '{}' >"$r1l1"
mkdir "$r1l1.lock"
printf '%s %s\n' "$dead" "$now_s" >"$r1l1.lock/owner"
check "f6: a lock whose owner died is broken, and the enrollment goes through" \
  as_thread "$r1l1" L-dead coordinator add L-dead wave-l
check "f6: the broken lock is gone" test ! -e "$r1l1.lock"

r1l2=$r1/lock-old.json
echo '{}' >"$r1l2"
mkdir "$r1l2.lock"
printf '%s %s\n' "$$" "$((now_s - 3600))" >"$r1l2.lock/owner"
# Changed from main: a live owner's lock is never broken by its age (a lock is broken only when its
# owner is provably dead or its pid was reused). The waiter refuses after its tries.
refuses "f6: a lock older than 30 seconds held by a live owner is never broken" \
  as_thread "$r1l2" L-old coordinator add L-old wave-m
check "f6: the old lock of a live owner is still held" test -d "$r1l2.lock"
rm -rf "$r1l2.lock"

r1l3=$r1/lock-live.json
echo '{}' >"$r1l3"
mkdir "$r1l3.lock"
printf '%s %s\n' "$$" "$now_s" >"$r1l3.lock/owner"
refuses "f6: a fresh lock held by a live owner is never broken" as_thread "$r1l3" L-live coordinator add L-live wave-n
check "f6: the live owner's lock is still held" test -d "$r1l3.lock"
rm -rf "$r1l3.lock"

r1l4=$r1/w-f6.json
echo '{"branch:feature/r2": {"branch": "feature/r2"}}' >"$r1l4"
mkdir "$r1l4.lock"
printf '%s %s\n' "$dead" "$now_s" >"$r1l4.lock/owner"
GUARD_DIR=$r1/wt-r2 expect_allow "f6: a guard whose registry lock is stale binds the branch and records the worktree" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$r1/wt-r2/a.txt\"}")" PLAYBOOK_WORKER_REGISTRY="$r1l4"
check "f6: the stale lock was broken and the worktree recorded" \
  jq -e --arg p "$(realpath "$r1/wt-r2")" 'has($p)' "$r1l4"

# An abandoned break-lock (dead owner) is never removed: the registry refuses the write at once, names
# the break-lock in its message, and leaves both the primary lock and the break-lock in place.
r1l5=$r1/lock-abandoned.json
echo '{}' >"$r1l5"
mkdir "$r1l5.lock"
printf '%s %s\n' "$dead" "$now_s" >"$r1l5.lock/owner"
mkdir "$r1l5.lock.break"
printf '%s %s\n' "$dead" "$now_s" >"$r1l5.lock.break/owner"
refuses "f6: an abandoned break-lock refuses the registry write" \
  as_thread "$r1l5" L-aband coordinator add L-aband wave-q
check "f6: the refusal names the abandoned break-lock and the operator step" \
  grep -q -F -- "abandoned break-lock $r1l5.lock.break; operator: verify no live owner, then remove it" "$tmp/refuse-err"
check "f6: the abandoned break-lock is left in place" test -d "$r1l5.lock.break"
check "f6: the primary lock is left in place" test -d "$r1l5.lock"
check "f6: nothing is registered for the refused thread" jq -e 'has("L-aband") | not' "$r1l5"
rm -rf "$r1l5.lock" "$r1l5.lock.break"

# Stale locks are broken only under "<lock>.break" (guard-lib.sh, "Locks"). A judgment of a dead owner
# never removes a live replacement: the replacement lands between the judgment and the break.
lkd=$tmp/lockbreak
mkdir -p "$lkd"
lk=$lkd/reg.json
gl=$hooks/guard-lib.sh
bash -c 'exit 0' &
lk_dead=$!
wait "$lk_dead" 2>/dev/null || true
sleep 300 &
lk_live=$!
lk_start=$(bash -c 'source "$1"; proc_start "$2"' _ "$gl" "$lk_live")
lk_now=$(date +%s)
lk_dead_text="$lk_dead $lk_now"
lk_live_text="$lk_live $lk_now $lk_start"
mkdir "$lk.lock"
printf '%s\n' "$lk_dead_text" >"$lk.lock/owner"
lk_judged=$(cat "$lk.lock/owner")
rm -rf "$lk.lock"
mkdir "$lk.lock"
printf '%s\n' "$lk_live_text" >"$lk.lock/owner"
check "lock race: the replacement is a live owner, so it is not stale" \
  bash -c 'source "$1"; ! lock_stale "$2" "$(cat "$2/owner")"' _ "$gl" "$lk.lock"
check "lock race: a stale break from the old judgment leaves the live replacement" \
  bash -c 'source "$1"; lock_break "$2" "$3"' _ "$gl" "$lk.lock" "$lk_judged"
check "lock race: the live lock survives the stale break" test -d "$lk.lock"
check "lock race: the live lock still names its live owner" test "$(cat "$lk.lock/owner")" = "$lk_live_text"
check "lock race: no break-lock is left behind" test ! -e "$lk.lock.break"
check "lock race: a third process cannot take the live lock" \
  bash -c 'source "$1"; ! lock_acquire "$2" 3' _ "$gl" "$lk.lock"
check "lock race: the third process's refused acquire keeps the live owner" \
  test "$(cat "$lk.lock/owner")" = "$lk_live_text"

# A breaker holding the break-lock excludes another breaker: the judged stale lock stays until the
# break-lock is free, and the same judgment then breaks it.
rm -rf "$lk.lock"
mkdir "$lk.lock"
printf '%s\n' "$lk_dead_text" >"$lk.lock/owner"
mkdir "$lk.lock.break"
printf '%s\n' "$lk_live_text" >"$lk.lock.break/owner"
check "lock break: a judgment waits while another breaker holds the break-lock" \
  bash -c 'source "$1"; lock_break "$2" "$3"; test -d "$2" && test "$(cat "$2/owner")" = "$3"' _ "$gl" "$lk.lock" "$lk_dead_text"
rm -rf "$lk.lock.break"
check "lock break: once the break-lock is free, the same judgment breaks the dead lock" \
  bash -c 'source "$1"; lock_break "$2" "$3"; test ! -e "$2"' _ "$gl" "$lk.lock" "$lk_dead_text"

# An abandoned break-lock (its owner is dead) is never removed. The waiter refuses at once, its message
# names the break-lock path and the operator step, and neither lock is touched. The operator removes it.
mkdir "$lk.lock"
printf '%s\n' "$lk_dead_text" >"$lk.lock/owner"
mkdir "$lk.lock.break"
printf '%s\n' "$lk_dead_text" >"$lk.lock.break/owner"
check "lock break: an abandoned break-lock refuses the waiter" \
  bash -c 'source "$1"; ! lock_acquire "$2" 100 2>"$3"' _ "$gl" "$lk.lock" "$lkd/abandoned-err"
check "lock break: the refusal names the break-lock path and the operator step" \
  grep -q -F -- "abandoned break-lock $lk.lock.break; operator: verify no live owner, then remove it" "$lkd/abandoned-err"
check "lock break: the abandoned break-lock is still there, with its owner" \
  bash -c 'test "$(cat "$1/owner")" = "$2"' _ "$lk.lock.break" "$lk_dead_text"
check "lock break: the primary lock is untouched by the refusal" \
  bash -c 'test "$(cat "$1/owner")" = "$2"' _ "$lk.lock" "$lk_dead_text"
rm -rf "$lk.lock.break"
# A break-lock whose pid was reused is abandoned too, and an ownerless break-lock older than the
# stale window is abandoned: both are refused with nothing removed.
mkdir "$lk.lock.break"
printf '%s %s 1\n' "$lk_live" "$lk_now" >"$lk.lock.break/owner"
check "lock break: a break-lock whose pid was reused is refused and kept" \
  bash -c 'source "$1"; ! lock_acquire "$2" 100 2>/dev/null && test -d "$2.break"' _ "$gl" "$lk.lock"
rm -rf "$lk.lock.break"
mkdir "$lk.lock.break"
touch -d '1 hour ago' "$lk.lock.break"
check "lock break: an ownerless break-lock older than the stale window is refused and kept" \
  bash -c 'source "$1"; ! lock_acquire "$2" 100 2>/dev/null && test -d "$2.break"' _ "$gl" "$lk.lock"
rmdir "$lk.lock.break"
kill "$lk_live" 2>/dev/null || true
wait "$lk_live" 2>/dev/null || true
rm -rf "$lk.lock" "$lk.lock.break"

# ── Finding 7: a worker cannot write config; the coordinator's worktree add runs no hook ──
GUARD_DIR=$r1/wt-r1 expect_deny "f7: a worker may not write git config" "$WORKER" \
  "$(bash_call "git -C $r1/wt-r1 config core.hooksPath /x")" PLAYBOOK_WORKER_REGISTRY="$r1w1"
GUARD_DIR=$r1/wt-r1 expect_deny "f7: a worker may not unset git config" "$WORKER" \
  "$(bash_call "git -C $r1/wt-r1 config --unset core.hooksPath")" PLAYBOOK_WORKER_REGISTRY="$r1w1"
GUARD_DIR=$r1/wt-r1 expect_allow "f7: a worker may read git config (companion)" "$WORKER" \
  "$(bash_call "git -C $r1/wt-r1 config --get core.hooksPath")" PLAYBOOK_WORKER_REGISTRY="$r1w1"
expect_deny "f7: a coordinator's worktree add without core.hooksPath=/dev/null is refused" "$COORD" \
  "$(bash_call "git worktree add -b feature/r9 $wtroot/r9 origin/main")" "${WC_ACT[@]}"
expect_allow "f7: a coordinator's worktree add with core.hooksPath=/dev/null is allowed" "$COORD" \
  "$(bash_call "git -c core.hooksPath=/dev/null worktree add -b feature/r9 $wtroot/r9 origin/main")" "${WC_ACT[@]}"

r1hr=$r1/hookrepo
mkdir -p "$r1hr/hooks"
git -C "$r1hr" init -q -b main
git -C "$r1hr" config user.name fixture
git -C "$r1hr" config user.email fixture@example.invalid
git -C "$r1hr" config commit.gpgsign false
echo one >"$r1hr/a.txt"
git -C "$r1hr" add -A
git -C "$r1hr" commit -qm one
hbase=$(git -C "$r1hr" rev-parse HEAD)
echo two >"$r1hr/a.txt"
git -C "$r1hr" commit -qam two
hhead=$(git -C "$r1hr" rev-parse HEAD)
printf '#!/bin/sh\ntouch "%s"\n' "$r1/hook-ran" >"$r1hr/hooks/post-checkout"
printf '#!/bin/sh\ntouch "%s"\n' "$r1/hook-ran" >"$r1hr/hooks/post-merge"
chmod +x "$r1hr/hooks/post-checkout" "$r1hr/hooks/post-merge"
git -C "$r1hr" config core.hooksPath "$r1hr/hooks"
r1w6=$r1/w-f7.json
echo '{}' >"$r1w6"
r1reg_review=$r1/rv-f7.json
echo '{}' >"$r1reg_review"
check "f7: the coordinator builds a review worktree" \
  bash -c "cd '$tmp' && env -i PATH='$PATH' HOME='$home' PLAYBOOK_REVIEW_REGISTRY='$r1reg_review' PLAYBOOK_WORKER_REGISTRY='$r1w6' PLAYBOOK_WORKTREES_ROOT='$r1/worktrees' PLAYBOOK_COORDINATOR_REGISTRY='$r1/none-coords.json' bash '$hooks/playbook-registry.sh' review snapshot --worktree '$r1hr' '$hbase' '$hhead' >/dev/null 2>&1"
check "f7: no hook from the shared config ran during the worktree add" test ! -e "$r1/hook-ran"

# ── Finding 8: a predecessor with a pending candidate is not removed (see the drain section) ──
# ── Finding 9: the fix-round order is written in the orchestrate skill ──
skill=$here/../../skills/orchestrate/SKILL.md
check "f9: the fix round removes, re-adds, then relaunches, in that order" \
  awk '/Fix round/ { i = index($0, "worker remove --branch <branch>"); j = index($0, "worker add --branch <branch>"); k = index($0, "relaunch"); if (i > 0 && j > i && k > j) { ok = 1 } exit } END { exit (ok ? 0 : 1) }' "$skill"
check "f9: the orchestrate skill passes the handoff marker to the successor's enrollment" \
  grep -q -F -- 'coordinator add <its-own-thread-id> --marker <handoff-marker>' "$skill"

# ── Review convergence: the severity bar, the lanes and the round cap ──
# The verdict rule reads the policy's threshold, and no skill or template hard-codes "HIGH or MED".
bb=$here/../../skills/blind-review/SKILL.md
rf=$here/../../skills/rebase-and-fix/SKILL.md
pol=$here/../../skills/bootstrap-repo/references/review-policy.template.md
rev=$here/../../skills/bootstrap-repo/references/REVIEW.template.md
check "conv: the blocking threshold comes from the policy, with MED as the default" \
  grep -q -F -- 'is the lowest blocking severity' "$bb"
check "conv: the verdict rule no longer hard-codes HIGH or MED" \
  bash -c "! grep -q -F -- 'needs at least one \`HIGH\` or \`MED\`' '$bb' && ! grep -q -F -- 'needs a \`HIGH\` or \`MED\`' '$pol'"
check "conv: the policy template has a Severity bar line that names the threshold values" \
  grep -q -F -- 'Lowest blocking severity: `<HIGH|MED|LOW>`' "$pol"
check "conv: the code lane covers normative instructions whatever their extension" \
  grep -q -F -- 'whatever its extension' "$rf"
check "conv: a standalone NEEDS_REBASE is excluded from the round count" \
  grep -q -F -- 'A standalone rebase (`NEEDS_REBASE` with no `REQUEST_CHANGES`) is not a round' "$rf"
check "conv: the orchestrate skill checks the round cap before launching a fix child" \
  awk '/REQUEST_CHANGES` or `NEEDS_REBASE`/ { i = index($0, "check the round cap **before** launching"); j = index($0, "A standalone `NEEDS_REBASE`"); if (i > 0 && j > i) { ok = 1 } exit } END { exit (ok ? 0 : 1) }' "$skill"
check "conv: a fix round never weakens, skips or deletes a test" \
  grep -q -F -- 'Never weaken a test' "$rf"
check "conv: a test gap is fixed in test code or through a production-identical seam" \
  grep -q -F -- 'Test gaps change tests only' "$rf"
check "conv: a fix sweeps the sibling sites of the same defect class" \
  grep -q -F -- 'Sweep the defect class' "$rf"
check "conv: the doc lane after round 3 may only delete or downgrade claims" \
  grep -q -F -- 'may only delete or downgrade a claim' "$rf"
check "conv: a doc-lane fix round keeps the FULL_HEAD_RE_REVIEW re-review" \
  grep -q -F -- 'Its re-review stays `FULL_HEAD_RE_REVIEW`' "$rf"
check "conv: the code lane names the whole defect class from round 3" \
  grep -q -F -- 'From round 3, the fix brief names the whole defect class' "$rf"
check "conv: the brief carries the Severity bar line with its source" \
  grep -q -F -- 'Severity bar: <HIGH|MED|LOW> (source: <policy path@default-branch sha | owner decision id | default>)' "$bb"
check "conv: the severity bar is never read from the PR's own policy copy" \
  grep -q -F -- "never from the PR's own copy" "$bb"
check "conv: a reviewer applies the brief's bar and states it in the verdict" \
  grep -q -F -- '- **Severity bar:** `<HIGH|MED|LOW> (source: <source>)`, copied from the `Severity bar:` line in the brief' "$bb"
check "conv: a verdict without the Severity bar line is invalid (blind-review)" \
  grep -q -F -- 'without the `Reviewer:`, `Severity bar:` and `Read scope:` lines is invalid' "$bb"
check "conv: the REVIEW template carries the Severity bar line and its invalidity rule" \
  bash -c "grep -q -F -- '- **Severity bar:**' '$rev' && grep -q -F -- 'without the \`Reviewer:\`, \`Severity bar:\` and \`Read scope:\` lines is invalid' '$rev'"
check "conv: the orchestrate checklist resolves the Severity bar line into every brief and rejects a mismatched verdict" \
  bash -c "grep -q -F -- 'and the \`Severity bar:\` line from the default-branch policy or a recorded owner decision (\`default\` when neither sets one)' '$skill' && grep -q -F -- 'the returned \`Reviewer:\` and \`Severity bar:\` lines must each equal the one in the brief' '$skill'"
# ── Public Reviewer label: the launch route stays private (issue #34) ──
p34_pub=$here/../../skills/publish-pr/SKILL.md
p34_sr=$here/../../skills/orchestrate/references/shift-record.md
check "public34: the policy template's Reviewer example is the public label, with no route suffix" \
  bash -c "grep -q -F -- 'Reviewer: <provider> / <model> / <effort>' '$pol' && ! grep -q -E -- 'Reviewer: <provider> / <model> / <effort> [(]' '$pol' '$rev'"
check "public34: the policy template says the posted verdict carries the label with no route" \
  grep -q -F -- 'Each posted verdict carries the public label `Reviewer: <provider> / <model> / <effort>`, matching the row or the recorded substitute, with no route' "$pol"
check "public34: the REVIEW template returns the brief's Reviewer line with its route" \
  grep -q -F -- '**Reviewer (returned to the coordinator):** `<provider> / <model> / <effort> (<route>)`, copied verbatim from the `Reviewer:` line in the brief, launch route included.' "$rev"
check "public34: the REVIEW template's posted example has the public label and no route" \
  grep -q -x -F -- 'Reviewer: <provider> / <model> / <effort>' "$rev"
check "public34: blind-review says the launch route stays private" \
  grep -q -F -- 'The launch route is the provider instance or lane alias the reviewer runs on. It stays private' "$bb"
check "public34: blind-review never writes the route into a PR or issue comment" \
  grep -q -F -- 'the route is never written into a PR or issue comment' "$bb"
check "public34: blind-review removes the route when the verdict is posted" \
  grep -q -F -- '`playbook-registry.sh record verdict-comment` removes the parenthesised route before it posts' "$bb"
check "public34: publish-pr check 4 compares the public label with the policy row" \
  bash -c "grep -q -F -- 'Compare the public label. Its \`Reviewer:\` line is exactly \`Reviewer: <provider> / <model> / <effort>\`, the form that \`record verdict-comment\` posts' '$p34_pub' && grep -q -F -- 'The label equals the matching row of \`docs/review-policy.md\`' '$p34_pub'"
check "public34: publish-pr check 4 accepts one legacy route suffix and removes nothing else" \
  grep -q -F -- 'may carry one parenthesised launch route after that label: ` (<route>)`. Remove that one suffix, if present, and compare the rest. No other text is removed, and a second group or any other text fails.' "$p34_pub"
check "public34: the legacy migration edits the trusted comment in place, keeps its id and url, and never re-posts it" \
  bash -c "grep -q -F -- 'The operator edits a legacy trusted comment in place to the public form, removing the \` (<route>)\` suffix and changing nothing else.' '$p34_pub' && grep -q -F -- 'The comment keeps its \`id\` and \`url\`' '$p34_pub' && grep -q -F -- 'Never re-post the verdict as a new comment, which would publish the route again.' '$p34_pub'"
check "public34: a legacy-suffix source approval passes check 4 and so can source a carry-forward" \
  bash -c "grep -q -F -- 'passes check 4 by the legacy rule of that check, so it can be the source of a carry-forward' '$p34_pub' && grep -q -F -- 'the in-place migration keeps that \`url\`, so the link stays valid' '$p34_pub'"
check "public34: the manual-post fallback names the public form and never the returned line" \
  grep -q -F -- 'let the operator post it in its public form: the `Reviewer:` line is `Reviewer: <provider> / <model> / <effort>` with the launch route removed, never the reviewer'"'"'s returned line' "$skill"
check "public34: the shift record says the registry posts only the public label" \
  grep -q -F -- 'the registry posts only the public label, with the route removed (`blind-review` section 5)' "$p34_sr"
check "public34: publish-pr check 4 no longer compares a line with its route stripped" \
  bash -c "! grep -q -F -- 'without the parenthesised route, equals the matching row' '$p34_pub'"
check "public34: the shift record names a lane by an opaque key, never by its alias" \
  grep -q -F -- 'The shift record is an issue comment, so it never names a lane by its alias. Name the lane `<host> / <lane-key>` in every record' "$p34_sr"

# ── Safe-cleanup never deletes a branch with -D, directly or through the registry ──
# Every `review remove --branch` line in the skill keeps the branch with --keep-branch, and
# the skill names no `branch -D`, so the registry's own -D (for throwaway review branches)
# is never reached from safe-cleanup.
safe_skill=$here/../../skills/safe-cleanup/SKILL.md
check "safe-cleanup: every review remove --branch it documents passes --keep-branch" \
  bash -c "! grep -o -- 'review remove --branch[^\`]*' '$safe_skill' | grep -v -- '--keep-branch' | grep -q ."
check "safe-cleanup: the skill documents the keep-branch teardown" \
  grep -q -F -- 'review remove --branch review/<pr>-<short-head> --keep-branch' "$safe_skill"
check "safe-cleanup: it names no branch -D or --delete --force" \
  bash -c "! grep -E -- 'branch (-D|--delete --force)' '$safe_skill'"
# Standalone and detached worktrees get the same ancestor, live-state and skip checks as branches.
check "safe-cleanup: worktrees are checked by their actual HEAD" \
  grep -q -F -- 'git -C <path> rev-parse HEAD' "$safe_skill"
check "safe-cleanup: a detached worktree's HEAD must pass the ancestor or merged-PR check" \
  grep -q -F -- 'For a detached worktree, the HEAD replaces the branch tip' "$safe_skill"
check "safe-cleanup: a worktree whose HEAD fails a check is skipped and reported" \
  grep -q -F -- 'A worktree whose HEAD fails a check is skipped and reported' "$safe_skill"
check "safe-cleanup: worktree removal waits for the worktree checks" \
  grep -q -F -- 'only after the worktree checks above pass' "$safe_skill"
# A CLI review worktree is removed without --force: every review remove --path the skill names passes --no-force.
check "safe-cleanup: every review remove --path it documents passes --no-force" \
  bash -c "! grep -o -- 'review remove --path[^\`]*' '$safe_skill' | grep -v -- '--no-force' | grep -q ."
check "safe-cleanup: the skill documents the non-forcing worktree teardown" \
  grep -q -F -- 'review remove --path <worktree root> --no-force' "$safe_skill"
# The preflight exempts only the registry-owned snapshot, and verifies it against the registry first.
check "safe-cleanup: the preflight excludes only the .playbook-review snapshot path" \
  grep -q -F -- "':(exclude).playbook-review'" "$safe_skill"
check "safe-cleanup: the snapshot exemption is verified against the registry's snapshot_root" \
  bash -c "grep -q -F -- 'show review' '$safe_skill' && grep -q -F -- 'snapshot_root' '$safe_skill'"
# Tip binding: ticket-owned items match the lease SHA; items without a lease recheck the tip recorded at inventory.
check "safe-cleanup: a ticket-owned item must match its recorded lease SHA" \
  grep -q -F -- 'The tip must equal that recorded SHA' "$safe_skill"
check "safe-cleanup: an item without a lease records its verified tip at inventory" \
  grep -q -F -- 'record their verified tip at inventory' "$safe_skill"
check "safe-cleanup: an item without a lease rechecks its tip right before deletion" \
  grep -q -F -- 'delete only if it is unchanged' "$safe_skill"
check "safe-cleanup: the lease binding no longer blocks items that have no ticket" \
  bash -c "! grep -q -F -- 'recorded under the ticket' '$safe_skill'"

# ── Review convergence: the class walk, the proof gate, the trend stop and the sweep ──
# The default class list is written once in blind-review and once in the policy template. Both must match.
classes='data loss, secret or credential leak, fail-open guard, race or ordering, error handling, input validation and injection, interface or contract break, test weakening, acceptance-criteria gap'
check "conv: the default defect class list is the same in blind-review and the policy template" \
  bash -c "grep -q -F -- '$classes' '$bb' && grep -q -F -- '$classes' '$pol'"
check "conv: the policy template has a Defect classes line" \
  grep -q -F -- '- **Defect classes.**' "$pol"
check "conv: the brief carries the Defect classes line with its source" \
  grep -q -F -- 'Defect classes: <list> (source: <policy path@default-branch sha | default>)' "$bb"
check "conv: every full review walks each class, and a clean class needs a citation" \
  grep -q -F -- 'A `clean` without a citation is invalid' "$bb"
check "conv: the blind-review output has a class checklist line" \
  grep -q -F -- '- **Class checklist:**' "$bb"
check "conv: a HIGH or MED blocks only with evidence" \
  grep -q -F -- 'A `HIGH` or `MED` blocks only with evidence' "$bb"
check "conv: inferred is never evidence on its own" \
  grep -q -F -- '`inferred` is never evidence on its own' "$bb"
check "conv: an unproven finding is a non-blocking question that keeps its suspected severity" \
  grep -q -F -- 'A question never blocks and has no severity of its own' "$bb"
check "conv: pre-existing code outside a changed hunk never blocks" \
  grep -q -F -- 'A `pre-existing` finding never blocks, at any severity, unless its location is inside a changed hunk' "$bb"
check "conv: a defect the PR causes is not pre-existing" \
  grep -q -F -- 'A defect the PR causes is not pre-existing' "$bb"
check "conv: the REVIEW template states the proof gate and the question label" \
  grep -q -F -- 'A `HIGH` or `MED` blocks only with evidence' "$rev"
check "conv: a fix sweeps the whole tree, not only the cited instance" \
  grep -q -F -- 'sweep the whole tree, not only the cited instance' "$rf"
check "conv: a sibling hit outside the PR is listed as SWEPT, not fixed here" \
  grep -q -F -- 'do not fix it in this PR' "$rf"
check "conv: a class recurring across 3 PRs is proposed to the owner, never added silently" \
  grep -q -F -- 'No check is added without that decision' "$rf"
check "conv: the trend stop sets HOLD when the verdict pair shares a defect class" \
  grep -q -F -- 'When the two sets intersect in at least one class, launch no fix pass and set **HOLD**' "$rf"
check "conv: the trend pair is the verdict and the one posted immediately before it" \
  grep -q -F -- 'the verdict posted immediately before it' "$rf"
check "conv: any verdict between two REQUEST_CHANGES resets the trend pair, APPROVE included" \
  grep -q -F -- 'Any verdict between two `REQUEST_CHANGES` verdicts, of any kind (`APPROVE`, `BLOCKED` or `CARRY_FORWARD`), resets the pair' "$rf"
check "conv: the trend pair counts only when both verdicts are REQUEST_CHANGES" \
  grep -q -F -- 'The pair counts only when both are `REQUEST_CHANGES`' "$rf"
check "conv: the trend stop no longer pairs the last two REQUEST_CHANGES verdicts across an APPROVE" \
  bash -c "! grep -q -F -- 'compare the two most recent \`REQUEST_CHANGES\` verdicts' '$rf'"
check "conv: one shared class is enough to stop, and the escalation names every intersecting class" \
  bash -c "grep -q -F -- 'A single shared class is enough' '$rf' && grep -q -F -- 'name every intersecting class' '$rf'"
check "conv: a trend stop with disjoint classes lets the fix pass go ahead" \
  grep -q -F -- 'When the sets do not intersect, the fix pass goes ahead' "$rf"
check "conv: a LOW blocks by the bar alone, with no evidence gate" \
  grep -q -F -- 'A blocking `LOW` needs none: it blocks by the bar alone' "$bb"
check "conv: a blocking HIGH or MED also needs evidence under the proof gate" \
  grep -q -F -- 'A blocking `HIGH` or `MED` also needs evidence under the proof gate' "$bb"
check "conv: the proof gate covers only HIGH and MED" \
  grep -q -F -- 'The gate covers only `HIGH` and `MED`' "$bb"
check "conv: a LOW below the bar is listed as non-blocking, not every LOW" \
  grep -q -F -- 'a `LOW` below the bar' "$bb"
check "conv: the verdict no longer lists every LOW as non-blocking" \
  bash -c "! grep -q -F -- 'a \`pre-existing\` finding, a \`LOW\`, a \`NIT\` or a question' '$bb'"
check "conv: NIT never blocks, whatever the threshold" \
  grep -q -F -- '`NIT` never blocks, whatever the threshold' "$bb"
check "conv: the REVIEW template states that a LOW blocks only at a LOW bar and a NIT never blocks" \
  bash -c "grep -q -F -- 'A \`LOW\` needs no evidence and blocks only when the bar is \`LOW\`' '$rev' && grep -q -F -- 'A \`NIT\` never blocks' '$rev'"

# ── Council review: cycle count, precedence and the cap escalation ─────
cr=$here/../../skills/council-review/SKILL.md
check "council: the judge owns the cycle count and records it in the council record" \
  grep -q -F -- 'The judge owns the count and records it in the council record' "$cr"
check "council: the cycle count is cumulative per proposal across revisions and delta reviews" \
  grep -q -F -- 'cumulative for one proposal across all its revisions and delta reviews' "$cr"
check "council: a changed-sections review never restarts the count at cycle 1" \
  grep -q -F -- 'A changed-sections review never restarts at cycle 1, and a seat cannot set or reset the count' "$cr"
check "council: a changed-sections board is still a cycle (item 4 points to the count)" \
  grep -q -F -- 'but a changed-sections board is still a cycle and is counted under item 5' "$cr"
check "council: an owner decision overrides the review policy for the severity bar" \
  grep -q -F -- 'A recorded owner decision overrides the review policy' "$cr"
check "council: the default MED bar applies only when neither the decision nor the policy sets one" \
  grep -q -F -- 'the default `MED` applies only when neither sets one' "$cr"
check "council: an owner decision (E-id) overrides the policy cap, and 3 applies only when neither sets one" \
  grep -q -F -- 'the default 3 applies only when neither sets one' "$cr"
check "council: the cap escalation is a numbered list with one item per open finding" \
  grep -q -F -- 'a numbered decision list with one item per open finding at or above the bar' "$cr"
check "council: each cap-escalation item carries a fix, follow-up issue or accept disposition" \
  grep -q -F -- '`fix`, `follow-up issue` or `accept` (with a recorded reason)' "$cr"
check "council: a cap escalation holds when unanswered, also without a scope trade-off" \
  grep -q -F -- 'The default when unanswered is **HOLD**, also when no scope trade-off is involved' "$cr"
check "council: a cycle past the cap cites its owner decision id before it launches" \
  grep -q -F -- 'Any answer that launches a cycle past the cap cites its E-id, recorded before that cycle launches' "$cr"
check "council: the trade-off escalation is numbered, offers a (Recommended) option and holds until answered" \
  grep -q -F -- 'with a `(Recommended)` option for each item. An unanswered item stays HOLD' "$cr"
check "council: the seat-failure escalation is a numbered owner decision that holds" \
  grep -q -F -- '1. replace the seat, 2. accept a reduced quorum' "$cr"
check "council: the summary records the cumulative cycle count and the open E-ids or HOLD" \
  grep -q -F -- 'the cumulative cycle count and the cap (as recorded in the council record)' "$cr"
check "council: a HIGH cap disposition is fix, remove the affected scope or HOLD/close, never accept or follow-up issue" \
  grep -q -F -- 'For a HIGH finding it is `fix`, `remove the affected scope` or `HOLD/close` the proposal. The judge never recommends `accept` or `follow-up issue` for a HIGH.' "$cr"
check "council: the MED and LOW cap dispositions keep fix, follow-up issue or accept with a recorded reason" \
  grep -q -F -- 'For a MED or LOW finding the disposition is `fix`, `follow-up issue` or `accept` (with a recorded reason).' "$cr"
check "council: a HIGH closes only by a fresh cycle that verifies it or an E-id that accepts or defers it" \
  grep -q -F -- 'A HIGH closes only in one of two ways: (a) a fresh cycle (item 4) verifies its fix or its scope removal; (b) an explicit recorded owner decision id (E-id) accepts the named risk or defers it to a named follow-up issue.' "$cr"
check "council: an E-id that orders a fix or a scope cut keeps the HIGH open until verified" \
  grep -q -F -- 'An E-id that orders a fix or a scope cut does not close the HIGH: it stays open until a fresh cycle verifies the result under (a).' "$cr"
check "council: a HIGH stays open until route (a) or (b) applies" \
  grep -q -F -- 'Until (a) or (b) applies, a HIGH stays open.' "$cr"
check "council: a HIGH is kept as a known open risk only when accepted or deferred" \
  grep -q -F -- 'The record keeps an accepted or deferred HIGH as a known open risk, listed in the PR or proposal.' "$cr"
check "council: silence or a general sounds-good does not close a HIGH" \
  grep -q -F -- 'Silence, and a general "sounds good" to the list, do not close a HIGH.' "$cr"
check "council: a scope removal for a HIGH is a scope cut with its E-id recorded before the revision" \
  grep -q -F -- 'A scope removal is a scope cut, so its E-id is recorded before the revision, and the revision is verified by a new cycle (item 4).' "$cr"
check "council: a HIGH is never rejected as out of scope or speculative without refuting evidence" \
  grep -q -F -- 'A HIGH is never rejected as speculative or out of scope' "$cr"
check "council: a HIGH accepted or deferred by an E-id is excluded from consensus but still listed as a known open risk" \
  grep -q -F -- 'A HIGH that an E-id accepts or defers (section 3.5, item 5, route b) is closed for consensus and stays listed as a known open risk in the summary.' "$cr"
check "council: an E-id that only orders a fix or scope cut does not close consensus for a HIGH" \
  grep -q -F -- 'An E-id that only orders a fix or a scope cut does not close it: the HIGH blocks consensus until a fresh cycle verifies the result (route a).' "$cr"
check "council: the summary lists each accepted or deferred HIGH with its E-id, and every open HIGH" \
  grep -q -F -- 'the known open risks (each HIGH accepted or deferred by an E-id, with that id and any named follow-up issue, plus every HIGH still open)' "$cr"

# ── Review round 2 ─────────────────────────────────────────────────────
# One group per finding. Each regression case fails on 370639527 (the head of round 1) and
# passes after the fix. Fixtures are fresh per group; the round 1 worktrees are reused.
r2=$tmp/r2
mkdir -p "$r2"
REG="$hooks/playbook-registry.sh"

# r2reg <cwd> <thread-or-empty> <coordinator-registry> <worker-registry> [VAR=value ...] -- <args>:
# run the registry script from <cwd> as a thread (empty for none), with the given registries.
r2reg() {
  local dir=$1 th=$2 coords=$3 workers=$4 extra=()
  shift 4
  while [ $# -gt 0 ] && [ "$1" != -- ]; do
    extra+=("$1")
    shift
  done
  [ $# -gt 0 ] && shift
  (cd "$dir" && env -i PATH="$PATH" HOME="$home" PLAYBOOK_COORDINATOR_REGISTRY="$coords" \
    PLAYBOOK_WORKER_REGISTRY="$workers" PLAYBOOK_REVIEW_REGISTRY="$r2/none-reviews.json" \
    ${th:+T3CODE_THREAD_ID=$th} "${extra[@]}" bash "$REG" "$@")
}

# r2_fails <command...>: true when the command exits non-zero.
r2_fails() {
  if "$@" >/dev/null 2>&1; then return 1; fi
  return 0
}

r2coords=$r2/coords.json
cat >"$r2coords" <<'JSON'
{
  "coord-p": { "state": "active", "draining": false, "generation": 1, "started_at": "2020-01-01T00:00:00Z", "cancel_count": 0 },
  "coord-x": { "state": "active", "draining": false, "generation": 1, "started_at": "2020-01-01T00:00:00Z", "cancel_count": 0 },
  "coord-y": { "state": "active", "draining": false, "generation": 1, "started_at": "2020-01-01T00:00:00Z", "cancel_count": 0 },
  "coord-z": { "state": "active", "draining": false, "generation": 1, "started_at": "2020-01-01T00:00:00Z", "cancel_count": 0 }
}
JSON
r2wt1=$(realpath "$r1/wt-r1")
r2wt2=$(realpath "$r1/wt-r2")

# ── Finding 1: a worker cannot unregister itself through a wrapper, CDPATH or a shell ──
# The worker is bound by its worktree (PLAYBOOK_WORKER_WORKTREE). Each case below is a form the
# round 1 guard let through; each must now be denied. The first two are the report's example.
GUARD_DIR=$r1/wt-r1 expect_deny "f1: builtin cd out of the worktree, then the registry through bash, is denied" "$WORKER" \
  "$(bash_call "builtin cd /tmp && bash $REG worker remove --path $r2wt1")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_deny "f1: bash running the registry by basename is denied" "$WORKER" \
  "$(bash_call "bash $REG worker remove --path $r2wt1")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_deny "f1: sh running the registry by basename is denied" "$WORKER" \
  "$(bash_call "sh $REG worker remove --path $r2wt1")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_deny "f1: . (source) running the registry is denied" "$WORKER" \
  "$(bash_call ". $REG worker remove --path $r2wt1")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_deny "f1: builtin cd out of the worktree is denied" "$WORKER" \
  "$(bash_call "builtin cd /tmp")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_deny "f1: exec -a running rm outside the worktree is denied" "$WORKER" \
  "$(bash_call "exec -a x rm -f $out/secret.txt")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_deny "f1: command cd out of the worktree is denied" "$WORKER" \
  "$(bash_call "command cd /tmp")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_deny "f1: a CDPATH prefix is denied, even when the directory is inside" "$WORKER" \
  "$(bash_call "CDPATH=$out cd src")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_deny "f1: an empty CDPATH prefix is denied" "$WORKER" \
  "$(bash_call "CDPATH= cd src")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_deny "f1: CDPATH through env is denied" "$WORKER" \
  "$(bash_call "env CDPATH=$out cd src")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_allow "f1: companion: builtin cd inside the worktree is allowed" "$WORKER" \
  "$(bash_call "builtin cd src")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_allow "f1: companion: the registry may still be read through sh" "$WORKER" \
  "$(bash_call "sh $REG status")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"

# Registry level: a removal whose target is the caller's own worktree is refused, even when
# no binding matches the caller (no thread, and the path is not a key).
r2w1=$r2/w-f1.json
cat >"$r2w1" <<JSON
{ "tid-own": { "worktree": "$r2wt1", "branch": "feature/r1" } }
JSON
check "f1: a worker standing in its worktree cannot remove the entry of that worktree by thread id" \
  r2_fails r2reg "$r2wt1" "" "$r2coords" "$r2w1" -- worker remove tid-own
check "f1: the refused thread entry is still registered" jq -e 'has("tid-own")' "$r2w1"
check "f1: a session whose PLAYBOOK_WORKER_WORKTREE is the target cannot remove it by path" \
  r2_fails r2reg "$tmp" "" "$r2coords" "$r2w1" PLAYBOOK_WORKER_WORKTREE="$r2wt1" -- worker remove --path "$r2wt1"
mkdir -p "$r2wt1/sub"
check "f1: a subdirectory of the caller's worktree is refused as a path target" \
  r2_fails r2reg "$r2wt1" "" "$r2coords" "$r2w1" -- worker remove --path "$r2wt1/sub"
check "f1: a session on the target branch cannot remove that branch's entry" \
  r2_fails r2reg "$r2wt1" "" "$r2coords" "$r2w1" -- worker remove --branch feature/r1
check "f1: a coordinator outside the worktree may still remove that worktree's entry by path" \
  r2reg "$tmp" "" "$r2coords" "$r2w1" -- worker remove --path "$r2wt2"
check "f1: a coordinator on another branch may still remove a branch entry" \
  r2reg "$r1repo" "" "$r2coords" "$r2w1" -- worker remove --branch feature/r2

# ── Finding 3: a coordinator is never bound as a worker, and never pinned ──
# A coordinator standing in a registered worker worktree (by path, or by branch) is not that
# worker: the guard allows, and writes no pin for it.
r2f3p=$r2/w-f3-path.json
cat >"$r2f3p" <<JSON
{ "$r2wt2": { "worktree": "$r2wt2", "branch": "feature/r2" } }
JSON
GUARD_DIR=$r2wt2 expect_allow "f3: a coordinator in a registered worker worktree is not treated as that worker" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/secret.txt\"}")" PLAYBOOK_WORKER_REGISTRY="$r2f3p" \
  PLAYBOOK_COORDINATOR_REGISTRY="$r2coords" T3CODE_THREAD_ID=coord-x
check "f3: no pin was written for the coordinator by path" jq -e 'has("coord-x") | not' "$r2f3p"

r2f3b=$r2/w-f3-branch.json
cat >"$r2f3b" <<JSON
{ "branch:feature/r2": { "branch": "feature/r2" } }
JSON
GUARD_DIR=$r2wt2 expect_allow "f3: a coordinator on a registered worker branch is not treated as that worker" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/secret.txt\"}")" PLAYBOOK_WORKER_REGISTRY="$r2f3b" \
  PLAYBOOK_COORDINATOR_REGISTRY="$r2coords" T3CODE_THREAD_ID=coord-y
check "f3: no pin or worktree key was written for the coordinator by branch" \
  jq -e '(has("coord-y") | not) and (has("'"$r2wt2"'") | not)' "$r2f3b"

# A pin written before this rule (an old registry) does not bind the coordinator either.
r2f3o=$r2/w-f3-old.json
cat >"$r2f3o" <<JSON
{ "coord-z": { "worktree": "$r2wt1", "branch": "feature/r1", "branch_bound": true, "pinned_to": "$r2wt1" } }
JSON
expect_allow "f3: an old pin of a coordinator is inert" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/secret.txt\"}")" PLAYBOOK_WORKER_REGISTRY="$r2f3o" \
  PLAYBOOK_COORDINATOR_REGISTRY="$r2coords" T3CODE_THREAD_ID=coord-z

# An active coordinator's worker remove clears an existing pin of its own thread, and the
# worktree's key with it; the coordinator runs from outside the worktree.
r2f3r=$r2/w-f3-remove.json
cat >"$r2f3r" <<JSON
{ "$r2wt2": { "worktree": "$r2wt2", "branch": "feature/r2", "branch_bound": true },
  "coord-p": { "worktree": "$r2wt2", "branch": "feature/r2", "branch_bound": true, "pinned_to": "$r2wt2" } }
JSON
check "f3: an active coordinator with a pin can remove the worktree entry by path" \
  r2reg "$tmp" coord-p "$r2coords" "$r2f3r" -- worker remove --path "$r2wt2"
check "f3: that removal clears the key and the pin" jq -e '(has("coord-p") | not) and (has("'"$r2wt2"'") | not)' "$r2f3r"

r2f3s=$r2/w-f3-self.json
cat >"$r2f3s" <<JSON
{ "coord-p": { "worktree": "$r2wt2", "branch": "feature/r2", "branch_bound": true, "pinned_to": "$r2wt2" } }
JSON
check "f3: an active coordinator with a pin can remove its own pin by thread id" \
  r2reg "$tmp" coord-p "$r2coords" "$r2f3s" -- worker remove coord-p
check "f3: the pin is gone" jq -e 'has("coord-p") | not' "$r2f3s"

# ── Finding 4: no GIT_* variable and no CDPATH, by any form, for a worker ──
GUARD_DIR=$r1/wt-r1 expect_deny "f4: export GIT_DIR then git restore is denied" "$WORKER" \
  "$(bash_call "export GIT_DIR=$out; git -C . restore a.txt")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_deny "f4: a GIT_DIR prefix on git restore is denied" "$WORKER" \
  "$(bash_call "GIT_DIR=$out git -C . restore a.txt")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_deny "f4: env GIT_WORK_TREE then git restore is denied" "$WORKER" \
  "$(bash_call "env GIT_WORK_TREE=$out git -C . restore a.txt")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_deny "f4: declare -x GIT_DIR then git restore is denied" "$WORKER" \
  "$(bash_call "declare -x GIT_DIR=$out; git -C . restore a.txt")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_deny "f4: typeset -x GIT_DIR then git restore is denied" "$WORKER" \
  "$(bash_call "typeset -x GIT_DIR=$out; git -C . restore a.txt")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_deny "f4: set -a then git restore is denied" "$WORKER" \
  "$(bash_call "set -a; git -C . restore a.txt")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_deny "f4: a bare GIT_WORK_TREE assignment is denied" "$WORKER" \
  "$(bash_call "GIT_WORK_TREE=$out; git -C . restore a.txt")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_deny "f4: export GIT_INDEX_FILE is denied" "$WORKER" \
  "$(bash_call "export GIT_INDEX_FILE=$out/idx && git -C . status")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_deny "f4: export of a computed name is denied" "$WORKER" \
  "$(bash_call "export \"\$NAME\"=x; git -C . status")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_allow "f4: companion: a plain export of another name is allowed" "$WORKER" \
  "$(bash_call "export FOO=1; git -C . status")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_allow "f4: companion: set -eu and set +a are allowed" "$WORKER" \
  "$(bash_call "set -eu; set +a; git -C . status")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_allow "f4: companion: GIT_EDITOR=true on rebase --continue is allowed" "$WORKER" \
  "$(bash_call "GIT_EDITOR=true git -C . rebase --continue")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_allow "f4: companion: GIT_PAGER=cat on git log is allowed" "$WORKER" \
  "$(bash_call "GIT_PAGER=cat git -C . log -1")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_allow "f4: companion: GIT_TERMINAL_PROMPT=0 on fetch is allowed" "$WORKER" \
  "$(bash_call "GIT_TERMINAL_PROMPT=0 git -C . fetch origin")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_allow "f4: companion: export GIT_SEQUENCE_EDITOR is allowed" "$WORKER" \
  "$(bash_call "export GIT_SEQUENCE_EDITOR=:; git -C . status")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_deny "f4: a GIT_CONFIG_COUNT prefix is denied" "$WORKER" \
  "$(bash_call "GIT_CONFIG_COUNT=1 git -C . status")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"
GUARD_DIR=$r1/wt-r1 expect_deny "f4: export GIT_OBJECT_DIRECTORY is denied" "$WORKER" \
  "$(bash_call "export GIT_OBJECT_DIRECTORY=$out; git -C . status")" PLAYBOOK_WORKER_WORKTREE="$r2wt1"

# ── Finding 5: a stale lock is broken by one rename and never moved back ──
r2lk=$r2/lock-live.json
echo '{}' >"$r2lk"
mkdir "$r2lk.lock"
printf '%s %s\n' "$$" "$(date +%s)" >"$r2lk.lock/owner"
bash -c '. "$1"; lock_break "$2"' _ "$hooks/guard-lib.sh" "$r2lk.lock"
check "f5: lock_break renames the lock away once; it is not moved back" test ! -e "$r2lk.lock"
check "f5: no lock.stale or lock.broken leftover stays in the registry directory" \
  bash -c "! ls -d '$r2'/lock-live.json.* 2>/dev/null | grep -q ."
check "f5: a waiter that loses the rename (no lock) returns 0" \
  bash -c '. "$1"; lock_break "$2"' _ "$hooks/guard-lib.sh" "$r2/no-such.lock"
r2lk2=$r2/lock-dead.json
echo '{}' >"$r2lk2"
mkdir "$r2lk2.lock"
bash -c 'exit 0' &
r2dead=$!
wait "$r2dead" 2>/dev/null || true
printf '%s %s\n' "$r2dead" "$(date +%s)" >"$r2lk2.lock/owner"
check "f5: a lock whose owner died is broken by lock_acquire, and the enrollment goes through" \
  as_thread "$r2lk2" L2-dead coordinator add L2-dead wave-r2
check "f5: the broken lock is gone" test ! -e "$r2lk2.lock"

# A stale break removes only the lock it judged. A live writer that takes the path between the judgment
# and the rename leaves a live lock: lock_break reads the owner again and moves that lock back, so it is
# never removed. A lock still judged stale under the same owner is removed.
r2rc=$r2/lock-race.json
echo '{}' >"$r2rc"
mkdir "$r2rc.lock"
printf '%s %s\n' "$$" "$(date +%s)" >"$r2rc.lock/owner"
bash -c '. "$1"; lock_break "$2" "99999 1"' _ "$hooks/guard-lib.sh" "$r2rc.lock"
check "f5 race: a live lock whose owner differs from the judged one is moved back, not removed" test -d "$r2rc.lock"
check "f5 race: the live owner's pid is intact after the restore" \
  bash -c "[ \"\$(cut -d' ' -f1 '$r2rc.lock/owner')\" = '$$' ]"
check "f5 race: no renamed copy is left beside the restored lock" \
  bash -c "! ls -d '$r2rc.lock'.broken.* 2>/dev/null | grep -q ."
rm -rf "$r2rc.lock"
r2rc2=$r2/lock-judged.json
echo '{}' >"$r2rc2"
mkdir "$r2rc2.lock"
bash -c 'exit 0' &
r2judged=$!
wait "$r2judged" 2>/dev/null || true
printf '%s %s\n' "$r2judged" "$(date +%s)" >"$r2rc2.lock/owner"
r2judged_owner=$(cat "$r2rc2.lock/owner")
bash -c '. "$1"; lock_break "$2" "$3"' _ "$hooks/guard-lib.sh" "$r2rc2.lock" "$r2judged_owner"
check "f5 race: a lock still stale under the judged owner is removed" test ! -e "$r2rc2.lock"

# ── Finding 6: removing a candidate clears its predecessor's pointer; unsliced coordinators ──
r2c=$r2/cand.json
cat >"$r2c" <<'JSON'
{ "P-s": { "state": "draining", "draining": true, "handoff_marker": "M-S", "slice": "wave-s", "candidate": "C-s", "generation": 1, "cancel_count": 0, "started_at": "2020-01-01T00:00:00Z" },
  "C-s": { "state": "candidate", "draining": false, "predecessor": "P-s", "handoff_marker": "M-S", "slice": "wave-s", "generation": 1, "started_at": "2020-01-01T00:00:00Z" } }
JSON
check "f6: removing the candidate C-s is allowed" as_thread "$r2c" A-owner coordinator remove C-s
check "f6: the predecessor no longer names C-s as its candidate" jq -e '(.["P-s"] | has("candidate")) | not' "$r2c"
check "f6: a successor carrying the marker binds after the removal" as_thread "$r2c" C-new coordinator add C-new --marker M-S
check "f6: C-new is the candidate of P-s" jq -e '.["P-s"].candidate == "C-new" and .["C-new"].state == "candidate"' "$r2c"

r2u=$r2/unsliced.json
echo '{}' >"$r2u"
check "f6: an unsliced active coordinator enrolls" as_thread "$r2u" U-1 coordinator add U-1
check "f6: a second unsliced active coordinator also enrolls (several unsliced owners are allowed)" \
  as_thread "$r2u" U-2 coordinator add U-2
check "f6: both are active, with no slice" \
  jq -e '.["U-1"].state == "active" and .["U-2"].state == "active" and (.["U-2"] | has("slice") | not)' "$r2u"

# ── Guard friction F1: read-only text tools for a coordinator, with their write options refused ──
for c in 'grep -n -i -B2 TODO src/lib.rs' 'grep -rn "fn main" src' 'grep -c x a.txt | sort | uniq -c' \
  'grep foo a.txt 2>/dev/null' 'date +%F' 'date -d "2 days ago" +%F' 'date -u' 'sort -u a.txt' \
  'sort -k2,2 -rn a.txt' 'sort -t, -k1 a.csv' 'uniq -c a.txt' 'uniq -f 1 a.txt' 'uniq a.txt' \
  'diff a.txt b.txt' 'diff -u a.txt b.txt' 'echo abc | tr a-z A-Z' 'test -f a.txt' '[ -d src ]' \
  'sed -n 12p file.md' "sed -n '5,40p' file.md" "sed -n '\$p' file.md" 'diff a b | grep -c x' \
  'grep -n x a.txt | head -3' \
  "echo hello | sed -n '1p' -" 'sort -u -' 'uniq -c -' 'diff - b.txt' 'diff a.txt -' 'grep x -'; do
  expect_allow "coord: read-only text tool allowed: $c" "$COORD" "$(bash_call "$c")" "${COORD_ENV[@]}"
done
for c in 'sed -i s/a/b/ f.txt' "sed -i 's/a/b/' f.txt" "sed --in-place 's/a/b/' f.txt" \
  "sed -n '1p;w out.txt' f.txt" "sed -n 's/a/b/w out.txt' f.txt" "sed -n '1e date' f.txt" \
  "sed 's/a/b/' f.txt" "sed -n '1,3p' f.txt -i" "sed -n 1p -i f.txt" "sed -n '1p' > out.txt" \
  'sort -o out.txt in.txt' 'sort --output=out.txt in.txt' 'sort -ro out in' \
  'sort --compress-program=sh in' 'sort -T /tmp in' 'uniq a.txt out.txt' 'uniq -c a b' \
  'diff -l a b' 'diff --paginate a b' 'date -s 2020-01-01' 'date --set=2020-01-01' \
  'grep -n -i TODO a.txt > out.txt' 'grep x a.txt >> out.txt' 'tr a b < f' 'tee out.txt' \
  'echo x | tee out.txt' 'sed -n 1p f.txt > out.txt' \
  "sed -n '1p' -i f" "sed -n -i '1p' f" "sed -n '1p' - -i f" "sed -n '1p' -- f"; do
  expect_deny "coord: write option refused: $c" "$COORD" "$(bash_call "$c")" "${COORD_ENV[@]}"
done
expect_deny_with "coord: sed -i names the sed rule in its reason" "sed is allowed only as" \
  "$COORD" "$(bash_call "sed -i s/a/b/ f.txt")" "${COORD_ENV[@]}"
expect_deny_with "coord: a redirection to a file is refused by the parser" "output redirection" \
  "$COORD" "$(bash_call 'grep -n -i TODO a.txt > out.txt')" "${COORD_ENV[@]}"

# ── Coordinator MCP allowlist: one list per state, and the shell comment on the shift issue ──
# A registered coordinator may call only the MCP tools on its state's list (mcp_listed). A tool on no
# list is denied with its name. Comments are closed to it: its records go through `record`. Each
# state below has a pinned entry (m-act, m-drain, m-cand, m-ret) and one unpinned (m-nopin).
mcp_reg=$tmp/mcp-states.json
cat >"$mcp_reg" <<'JSON'
{
  "m-act": { "state": "active", "generation": 1, "slice": "M1", "record_host": "github.com", "record_repo": "o/r", "shift_issue": 3 },
  "m-nopin": { "state": "active", "generation": 1 },
  "m-drain": { "state": "draining", "draining": true, "handoff_marker": "HM-29", "candidate": "m-cand", "slice": "M1", "record_host": "github.com", "record_repo": "o/r", "shift_issue": 3 },
  "m-cand": { "state": "candidate", "predecessor": "m-drain", "handoff_marker": "HM-29", "slice": "M1", "record_host": "github.com", "record_repo": "o/r", "shift_issue": 3 },
  "m-ret": { "state": "retired", "retired_by": "retire", "slice": "M1", "record_host": "github.com", "record_repo": "o/r", "shift_issue": 3 }
}
JSON
mcp_act=(PLAYBOOK_COORDINATOR_REGISTRY="$mcp_reg" T3CODE_THREAD_ID=m-act)
mcp_nopin=(PLAYBOOK_COORDINATOR_REGISTRY="$mcp_reg" T3CODE_THREAD_ID=m-nopin)
mcp_drn=(PLAYBOOK_COORDINATOR_REGISTRY="$mcp_reg" T3CODE_THREAD_ID=m-drain)
mcp_cand=(PLAYBOOK_COORDINATOR_REGISTRY="$mcp_reg" T3CODE_THREAD_ID=m-cand)
mcp_ret=(PLAYBOOK_COORDINATOR_REGISTRY="$mcp_reg" T3CODE_THREAD_ID=m-ret)

# Active: reads, dispatch, scheduling, PR watch and link, cancel and settle. create_issue is not among them:
# it takes a project and no host or repo, so no coordinator issue can be bound to the pin (see below).
for t in t3_thread_read t3_thread_list list_thread_issues list_thread_pull_requests list_issues read_issue \
  pull_request_read pull_request_list ci_logs task_status list_scheduled_tasks t3_environment_links \
  orchestrator_capabilities read_pull_request_guide delegate_task invoke_subagent create_threads \
  t3_thread_launch run_scheduled_task_now t3_queue schedule_task delete_scheduled_task \
  watch_pull_request unwatch_pull_request link_pull_request link_pull_requests link_issue task_cancel \
  request_model_lane; do
  expect_allow "mcp active: $t is allowed" "$COORD" "$(tool_call "mcp__t3-code__$t" '{}')" "${mcp_act[@]}"
done
expect_deny_with "mcp active: create_issue is closed, and the reason names gh issue create -R with the pinned host" \
  "gh issue create -R" "$COORD" "$(tool_call mcp__t3-code__create_issue '{"title":"t"}')" "${mcp_act[@]}"
expect_deny "mcp active: create_issue with a project id is closed too" "$COORD" \
  "$(tool_call mcp__t3-code__create_issue '{"title":"t","projectId":"github.com/o/r"}')" "${mcp_act[@]}"
expect_allow "mcp active: a queued message to a child is allowed" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_send '{"threadId":"child-1","mode":"queue","message":"x"}')" "${mcp_act[@]}"
expect_allow "mcp active: an interrupt with stop cancels a child" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_interrupt '{"threadId":"child-1","stop":true}')" "${mcp_act[@]}"
expect_deny_with "mcp active: an interrupt without stop is refused" "stop: true" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_interrupt '{"threadId":"child-1"}')" "${mcp_act[@]}"
expect_allow "mcp active: organize with action settle settles a finished child" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_organize '{"threadId":"child-1","action":"settle"}')" "${mcp_act[@]}"
expect_deny_with "mcp active: organize with action archive is refused" "action settle" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_organize '{"threadId":"child-1","action":"archive"}')" "${mcp_act[@]}"
expect_deny_with "mcp active: organize with no action is refused" "action settle" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_organize '{"threadId":"child-1"}')" "${mcp_act[@]}"

# Active: comments, reviews, issue state, PR writes, deletes and archives, and every unlisted name are
# denied, each with a reason that names the tool or the rule.
expect_deny_with "mcp active: comment_on_issue is closed, and the reason names record" "playbook-registry.sh record" \
  "$COORD" "$(tool_call mcp__t3-code__comment_on_issue '{"number":3,"body":"x"}')" "${mcp_act[@]}"
expect_deny_with "mcp active: pull_request_respond is closed, and the reason names record" "playbook-registry.sh record" \
  "$COORD" "$(tool_call mcp__t3-code__pull_request_respond '{"number":3,"body":"x"}')" "${mcp_act[@]}"
expect_deny_with "mcp active: pull_request_review cannot approve" "approve or submit a review" \
  "$COORD" "$(tool_call mcp__t3-code__pull_request_review '{"number":3,"event":"APPROVE"}')" "${mcp_act[@]}"
expect_deny_with "mcp active: set_issue_state cannot close an issue" "close or reopen an issue" \
  "$COORD" "$(tool_call mcp__t3-code__set_issue_state '{"number":3,"state":"closed"}')" "${mcp_act[@]}"
for t in pull_request_create pull_request_update; do
  expect_deny_with "mcp active: $t cannot write a PR" "create or change a PR" "$COORD" \
    "$(tool_call "mcp__t3-code__$t" '{"number":3}')" "${mcp_act[@]}"
done
expect_deny_with "mcp active: t3_project_delete is denied" "delete or archive" "$COORD" \
  "$(tool_call mcp__t3-code__t3_project_delete '{"projectId":"p"}')" "${mcp_act[@]}"
expect_deny_with "mcp active: a thread delete is denied" "delete or archive" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_delete '{"threadId":"child-1"}')" "${mcp_act[@]}"
for t in t3_environment_unlink t3_thread_update t3_thread_send_attachments ci_rerun write_pull_request_guides \
  made_up_tool; do
  expect_deny_with "mcp active: $t is not on the active list, and the reason names it" "mcp__t3-code__$t" \
    "$COORD" "$(tool_call "mcp__t3-code__$t" '{}')" "${mcp_act[@]}"
done
expect_deny_with "mcp active: an unknown forge tool is denied by name" "mcp__github__made_up_write" \
  "$COORD" "$(tool_call mcp__github__made_up_write '{}')" "${mcp_act[@]}"

# Candidate: reads, scheduling and PR watch and link for the takeover checks. Nothing that dispatches,
# sends, cancels, settles, comments or creates.
for t in t3_thread_read list_issues read_issue pull_request_read list_scheduled_tasks schedule_task \
  delete_scheduled_task watch_pull_request unwatch_pull_request link_issue; do
  expect_allow "mcp candidate: $t is allowed" "$COORD" "$(tool_call "mcp__t3-code__$t" '{}')" "${mcp_cand[@]}"
done
for t in delegate_task invoke_subagent create_threads t3_thread_launch run_scheduled_task_now t3_queue \
  t3_thread_send task_cancel create_issue request_model_lane comment_on_issue pull_request_review \
  set_issue_state t3_project_delete made_up_tool; do
  expect_deny "mcp candidate: $t is denied" "$COORD" "$(tool_call "mcp__t3-code__$t" '{}')" "${mcp_cand[@]}"
done
expect_deny "mcp candidate: an interrupt with stop is still denied" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_interrupt '{"threadId":"child-1","stop":true}')" "${mcp_cand[@]}"
expect_deny "mcp candidate: organize settle is still denied" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_organize '{"threadId":"child-1","action":"settle"}')" "${mcp_cand[@]}"

# Draining: reads, the marked launch, the one-shot schedule with the marker, messages to the bound
# candidate, cancel and settle, and PR watch and link. Dispatch, comments and deletes are denied.
for t in t3_thread_read list_issues read_issue list_scheduled_tasks delete_scheduled_task \
  watch_pull_request unwatch_pull_request link_pull_request task_cancel; do
  expect_allow "mcp draining: $t is allowed" "$COORD" "$(tool_call "mcp__t3-code__$t" '{}')" "${mcp_drn[@]}"
done
expect_allow "mcp draining: the successor launch carrying the marker is allowed" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_launch '{"prompt":"successor HM-29"}')" "${mcp_drn[@]}"
expect_deny "mcp draining: a launch without the marker is denied" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_launch '{"prompt":"new work"}')" "${mcp_drn[@]}"
expect_allow "mcp draining: a one-shot schedule carrying the marker is allowed" "$COORD" \
  "$(tool_call mcp__t3-code__schedule_task '{"schedule":{"type":"once","at":"2030-01-01T00:00:00Z"},"prompt":"resume HM-29"}')" "${mcp_drn[@]}"
expect_deny "mcp draining: a recurring schedule is denied" "$COORD" \
  "$(tool_call mcp__t3-code__schedule_task '{"schedule":{"type":"cron","expr":"0 * * * *"},"prompt":"HM-29"}')" "${mcp_drn[@]}"
expect_allow "mcp draining: a message to the bound candidate is allowed" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_send '{"threadId":"m-cand","message":"take over"}')" "${mcp_drn[@]}"
expect_deny "mcp draining: a message to another thread is denied" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_send '{"threadId":"child-1","message":"x"}')" "${mcp_drn[@]}"
expect_allow "mcp draining: an interrupt with stop cancels a child" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_interrupt '{"threadId":"child-1","stop":true}')" "${mcp_drn[@]}"
expect_deny "mcp draining: an interrupt without stop is denied" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_interrupt '{"threadId":"child-1"}')" "${mcp_drn[@]}"
expect_allow "mcp draining: organize with action settle settles a finished child" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_organize '{"threadId":"child-1","action":"settle"}')" "${mcp_drn[@]}"
expect_deny "mcp draining: organize without settle is denied" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_organize '{"threadId":"child-1"}')" "${mcp_drn[@]}"
for t in delegate_task invoke_subagent create_threads run_scheduled_task_now t3_queue create_issue \
  request_model_lane comment_on_issue pull_request_review set_issue_state t3_project_delete made_up_tool; do
  expect_deny "mcp draining: $t is denied" "$COORD" "$(tool_call "mcp__t3-code__$t" '{}')" "${mcp_drn[@]}"
done

# Retired: teardown and reads only. Everything else is denied, including the reads the active list has.
for t in unwatch_pull_request delete_scheduled_task pull_request_read t3_thread_read list_scheduled_tasks \
  list_thread_pull_requests; do
  expect_allow "mcp retired: $t is allowed" "$COORD" "$(tool_call "mcp__t3-code__$t" '{}')" "${mcp_ret[@]}"
done
for t in list_issues watch_pull_request task_cancel comment_on_issue delegate_task made_up_tool; do
  expect_deny "mcp retired: $t is denied" "$COORD" "$(tool_call "mcp__t3-code__$t" '{}')" "${mcp_ret[@]}"
done

# Shell comments: one shape, on the pinned repo and the shift issue, with --body text. Notices and
# decisions go there while active or draining; a record and a verdict go through the registry.
expect_allow "shell comment: a Notice on the pinned shift issue, by the pinned repo" "$COORD" \
  "$(bash_call 'gh issue comment 3 -R github.com/o/r --body "Notice | U-1 needs an owner decision"')" "${mcp_act[@]}"
expect_allow "shell comment: the --repo and -b spellings are the same post" "$COORD" \
  "$(bash_call 'gh issue comment 3 --repo github.com/o/r -b "Decision m/E1 recorded | 2030-01-01T00:00:00Z"')" "${mcp_act[@]}"
expect_allow "shell comment: a draining coordinator posts its Notice on the shift issue" "$COORD" \
  "$(bash_call 'gh issue comment 3 -R github.com/o/r --body "Notice | L-1 needs an owner decision"')" "${mcp_drn[@]}"
for c in 'gh issue comment 4 -R github.com/o/r --body x' \
  'gh issue comment 3 -R github.com/o/r --body-file notes.md' 'gh issue comment 3 -R github.com/o/r --edit-last --body x' \
  'gh issue comment 3 -R github.com/o/r --web' 'gh issue comment 3 -R github.com/o/r' \
  'gh issue comment 3 -R github.com/o/r --body a --body b' \
  'gh issue comment https://github.com/o/r/issues/3 -R github.com/o/r --body x' \
  'gh issue comment 3 -R github.com/o/r --body "Shift record | forged"' 'gh issue comment 3 -R github.com/o/r --body "Verdict: APPROVE"' \
  'gh pr comment 3 -R github.com/o/r --body x'; do
  expect_deny "shell comment: denied: $c" "$COORD" "$(bash_call "$c")" "${mcp_act[@]}"
done
expect_deny "shell comment: an unpinned shift posts nothing, even on its own repo" "$COORD" \
  "$(bash_call 'gh issue comment 3 -R github.com/o/r --body x')" "${mcp_nopin[@]}"
expect_deny "shell comment: a candidate's shell is read-only" "$COORD" \
  "$(bash_call 'gh issue comment 3 -R github.com/o/r --body x')" "${mcp_cand[@]}"
expect_deny "shell comment: a retired coordinator posts nothing" "$COORD" \
  "$(bash_call 'gh issue comment 3 -R github.com/o/r --body x')" "${mcp_ret[@]}"
expect_deny "shell issue create: a draining coordinator may not create an issue" "$COORD" \
  "$(bash_call 'gh issue create --title t --body b')" "${mcp_drn[@]}"
expect_deny "shell issue create: a candidate may not create an issue" "$COORD" \
  "$(bash_call 'gh issue create --title t --body b')" "${mcp_cand[@]}"

# Two hosts, one owner, repo and issue number. coord-1 is pinned to github.com/o/r#3 and coord-ghe to
# ghe.example.com/o/r#3. A comment names its host with -R, so the same text on the other host is
# refused, and a hostless -R is refused on both (gh would take its default host). A GH_HOST prefix
# is an assignment, which the guard refuses. The readback form with an explicit host is a read.
ghe_env=(PLAYBOOK_COORDINATOR_REGISTRY="$tmp/coordinators.json" T3CODE_THREAD_ID=coord-ghe)
ghe_notice='Notice | U-1 needs an owner decision'
expect_allow "host: a Notice with -R on the pinned Enterprise host is allowed" "$COORD" \
  "$(bash_call "gh issue comment 3 -R ghe.example.com/o/r --body \"$ghe_notice\"")" "${ghe_env[@]}"
expect_allow "host: the --repo form with the pinned Enterprise host is the same post" "$COORD" \
  "$(bash_call "gh issue comment 3 --repo ghe.example.com/o/r -b \"$ghe_notice\"")" "${ghe_env[@]}"
expect_deny "host: the github.com host is refused on a coordinator pinned to ghe.example.com" "$COORD" \
  "$(bash_call "gh issue comment 3 -R github.com/o/r --body \"$ghe_notice\"")" "${ghe_env[@]}"
expect_deny "host: a hostless -R is refused on a coordinator pinned to ghe.example.com" "$COORD" \
  "$(bash_call "gh issue comment 3 -R o/r --body \"$ghe_notice\"")" "${ghe_env[@]}"
expect_deny "host: the Enterprise host is refused on a coordinator pinned to github.com" "$COORD" \
  "$(bash_call "gh issue comment 3 -R ghe.example.com/o/r --body \"$ghe_notice\"")" "${COORD_ENV[@]}"
expect_deny "host: a hostless -R is refused on a coordinator pinned to github.com" "$COORD" \
  "$(bash_call "gh issue comment 3 -R o/r --body \"$ghe_notice\"")" "${COORD_ENV[@]}"
expect_allow "host: the github.com form is the post of a coordinator pinned to github.com" "$COORD" \
  "$(bash_call "gh issue comment 3 -R github.com/o/r --body \"$ghe_notice\"")" "${COORD_ENV[@]}"
expect_deny "host: a GH_HOST prefix is refused; the host is named with -R" "$COORD" \
  "$(bash_call "GH_HOST=ghe.example.com gh issue comment 3 -R ghe.example.com/o/r --body \"$ghe_notice\"")" "${ghe_env[@]}"
expect_allow "host: a readback with the pinned Enterprise host is a read" "$COORD" \
  "$(bash_call 'gh pr view 5 -R ghe.example.com/o/r --json comments')" "${ghe_env[@]}"
expect_allow "host: the record target with the pinned Enterprise host is allowed" "$COORD" \
  "$(bash_call 'playbook-registry.sh record shift-comment ghe.example.com/o/r#3')" "${ghe_env[@]}"
expect_deny "host: a record hostless target is github.com, refused on the Enterprise pin" "$COORD" \
  "$(bash_call 'playbook-registry.sh record shift-comment o/r#3')" "${ghe_env[@]}"
expect_deny "host: a record target on github.com is refused on the Enterprise pin" "$COORD" \
  "$(bash_call 'playbook-registry.sh record shift-comment github.com/o/r#3')" "${ghe_env[@]}"
expect_deny "host: a record target on the Enterprise host is refused on a github.com pin" "$COORD" \
  "$(bash_call 'playbook-registry.sh record shift-comment ghe.example.com/o/r#3')" "${COORD_ENV[@]}"

# Legacy pins: a coordinator pinned before hosts were recorded has a repo and an issue but no
# record_host. It posts nothing, on any host, until the operator confirms the host (the registry
# refuses the same records). A confirmed github.com pin then posts as before.
legacy_reg=$tmp/coordinators-legacy.json
cat >"$legacy_reg" <<'JSON'
{ "coord-legacy": { "draining": false, "record_repo": "o/r", "shift_issue": 3, "slice": "M1" } }
JSON
# Two hosts share o/r and the number 3: coord-1 is pinned to github.com/o/r, coord-ghe to ghe.example.com/o/r.
# Each shell write a coordinator may make names its pinned host and repo: the wrong host is refused, the
# pinned host is allowed, and the hostless form is refused, whatever the shell's default host is.
expect_allow "issue create: the pinned Enterprise host is allowed" "$COORD" \
  "$(bash_call 'gh issue create -R ghe.example.com/o/r --title t --body b')" "${ghe_env[@]}"
expect_allow "issue create: the --repo form with the pinned Enterprise host is allowed" "$COORD" \
  "$(bash_call 'gh issue create --repo=ghe.example.com/o/r --title t --body b')" "${ghe_env[@]}"
expect_deny "issue create: github.com is refused for an Enterprise-pinned shift" "$COORD" \
  "$(bash_call 'gh issue create -R github.com/o/r --title t --body b')" "${ghe_env[@]}"
expect_deny "issue create: a hostless -R is refused for an Enterprise-pinned shift" "$COORD" \
  "$(bash_call 'gh issue create -R o/r --title t --body b')" "${ghe_env[@]}"
expect_allow "issue create: the pinned github.com host is allowed" "$COORD" \
  "$(bash_call 'gh issue create -R github.com/o/r --title t --body b')" "${COORD_ENV[@]}"
expect_deny "issue create: the Enterprise host is refused for a github.com-pinned shift" "$COORD" \
  "$(bash_call 'gh issue create -R ghe.example.com/o/r --title t --body b')" "${COORD_ENV[@]}"
expect_deny "issue create: a hostless -R is refused for a github.com-pinned shift" "$COORD" \
  "$(bash_call 'gh issue create -R o/r --title t --body b')" "${COORD_ENV[@]}"
expect_deny "issue create: with no -R, the shell's default host and repo are never used" "$COORD" \
  "$(bash_call 'gh issue create --title t --body b')" "${COORD_ENV[@]}"
expect_deny "issue create: a second -R is refused" "$COORD" \
  "$(bash_call 'gh issue create -R github.com/o/r -R github.com/o/r --title t --body b')" "${COORD_ENV[@]}"
expect_deny "issue create: -R before the command is refused" "$COORD" \
  "$(bash_call 'gh -R github.com/o/r issue create --title t --body b')" "${COORD_ENV[@]}"
expect_deny "issue create: a body file is refused, since it is read from disk" "$COORD" \
  "$(bash_call 'gh issue create -R github.com/o/r --title t --body-file notes.md')" "${COORD_ENV[@]}"
expect_deny "issue create: --web is refused" "$COORD" \
  "$(bash_call 'gh issue create -R github.com/o/r --web')" "${COORD_ENV[@]}"
expect_deny "issue create: a positional repo is refused" "$COORD" \
  "$(bash_call 'gh issue create github.com/o/other --title t --body b')" "${COORD_ENV[@]}"
expect_deny "issue create: an unpinned shift creates nothing" "$COORD" \
  "$(bash_call 'gh issue create -R github.com/o/r --title t --body b')" "${mcp_nopin[@]}"
expect_deny "issue create: a draining shift creates nothing" "$COORD" \
  "$(bash_call 'gh issue create -R github.com/o/r --title t --body b')" "${mcp_drn[@]}"
expect_deny "issue create: a GH_HOST prefix is refused; the host is named with -R" "$COORD" \
  "$(bash_call 'GH_HOST=ghe.example.com gh issue create -R ghe.example.com/o/r --title t --body b')" "${ghe_env[@]}"
# Non-GET gh api is a write in every host form, so it is refused whatever host it names.
for c in 'gh api --hostname ghe.example.com -X POST repos/o/r/issues' \
  'gh api --hostname github.com -X PATCH repos/o/r/issues/3' 'gh api -H x -X DELETE repos/o/r/issues/3'; do
  expect_deny "api write: $c is refused on either host" "$COORD" "$(bash_call "$c")" "${COORD_ENV[@]}"
done

# No self-registered review, at the guard: an active coordinator may not register a PR review, in either
# form, for itself or for another coordinator. Its reviews without --pr, which guard a reviewer, stay allowed.
expect_deny_with "self-registration: a coordinator's review snapshot --pr is refused, and the reason says so" \
  "never registers a review for a PR" "$COORD" \
  "$(bash_call 'playbook-registry.sh review snapshot --pr github.com/o/r#5 --for coord-1 rev-x /src aaaa bbbb')" "${COORD_ENV[@]}"
expect_deny_with "self-registration: a coordinator's review add --pr is refused" \
  "never registers a review for a PR" "$COORD" \
  "$(bash_call 'playbook-registry.sh review add rev-x /src --pr github.com/o/r#5 --for coord-1')" "${COORD_ENV[@]}"
expect_deny "self-registration: a review add --pr naming another coordinator is refused too" "$COORD" \
  "$(bash_call 'playbook-registry.sh review add rev-x /src --pr github.com/o/r#5 --for coord-other')" "${COORD_ENV[@]}"
expect_deny "self-registration: a draining coordinator cannot register a PR review" "$COORD" \
  "$(bash_call 'playbook-registry.sh review add rev-x /src --pr github.com/o/r#5 --for coord-drain')" "${drain_env[@]}"
expect_allow "self-registration: a coordinator's review add without --pr still guards a reviewer" "$COORD" \
  "$(bash_call 'playbook-registry.sh review add rev-x /src')" "${COORD_ENV[@]}"

legacy_env=(PLAYBOOK_COORDINATOR_REGISTRY="$legacy_reg" T3CODE_THREAD_ID=coord-legacy)
legacy_notice='Notice | U-1 needs an owner decision'
expect_deny "legacy guard: a comment on a legacy pin is refused, and no host is assumed" "$COORD" \
  "$(bash_call "gh issue comment 3 -R github.com/o/r --body \"$legacy_notice\"")" "${legacy_env[@]}"
expect_deny "legacy guard: a comment on a legacy pin is refused on the Enterprise host too" "$COORD" \
  "$(bash_call "gh issue comment 3 -R ghe.example.com/o/r --body \"$legacy_notice\"")" "${legacy_env[@]}"
expect_deny "legacy guard: a record on a legacy pin is refused" "$COORD" \
  "$(bash_call "echo 'Shift record | slice M1 | written 2026-11-29T14:20:00+01:00' | playbook-registry.sh record shift-comment o/r#3")" "${legacy_env[@]}"
jq '.["coord-legacy"].record_host = "github.com"' "$legacy_reg" >"$legacy_reg.confirmed"
legacy_ok=(PLAYBOOK_COORDINATOR_REGISTRY="$legacy_reg.confirmed" T3CODE_THREAD_ID=coord-legacy)
expect_allow "legacy guard: once the operator confirms github.com, the same comment is allowed" "$COORD" \
  "$(bash_call "gh issue comment 3 -R github.com/o/r --body \"$legacy_notice\"")" "${legacy_ok[@]}"
expect_deny "legacy guard: the confirmed github.com pin refuses the Enterprise host" "$COORD" \
  "$(bash_call "gh issue comment 3 -R ghe.example.com/o/r --body \"$legacy_notice\"")" "${legacy_ok[@]}"

# ── Coordinator allowlists: exact option names only, for sort, uniq, diff, date and sed ──
# GNU getopt accepts unambiguous abbreviations of long options, so an abbreviated write option
# (--out=, --outp, --temp-d, --compress-p, --pag) must be refused like its full name.
for c in 'uniq' 'uniq -c a.txt' 'uniq -- a.txt' 'uniq -' 'uniq -f 1 -c a.txt' \
  'uniq --count --ignore-case a.txt' 'uniq -cdi a.txt' \
  'sort -nr a.txt' 'sort -k 2,2 -t , a.csv' 'sort --numeric-sort --reverse a.txt' \
  'sort --key=2,2 --field-separator=, a.csv' 'sort -s -V a.txt' 'sort -- -odd-name' \
  'diff -U 3 a.txt b.txt' 'diff -U3 a.txt b.txt' 'diff -C2 a b' 'diff --unified=5 a b' \
  'diff --unified a b' 'diff --color=always a b' 'diff --brief a b' 'diff -r src1 src2' \
  'diff -w -B a b' 'diff -y a b' \
  'date -Iseconds' 'date -I +%F' 'date --iso-8601=seconds' 'date --rfc-3339=seconds' \
  'date --rfc-3339 seconds' 'date -uR' 'date --utc --date="2 days ago" +%F' \
  'date -d "next monday" +%F' 'date -d 112912002026 +%F'; do
  expect_allow "coord: allowlisted read-only use: $c" "$COORD" "$(bash_call "$c")" "${COORD_ENV[@]}"
done
for c in 'uniq - out.txt' 'uniq in out' 'uniq --unknown' 'uniq --cou a.txt' 'uniq -f' 'uniq -cx a.txt' \
  'uniq a b c' 'uniq -c - out' \
  'sort --out=x in' 'sort --outp=x in' 'sort --output x in' 'sort --output=x in' \
  'sort --temp-d=/tmp in' 'sort --temporary-directory=/tmp in' 'sort --compress-p=sh in' \
  'sort --compress-program=sh in' 'sort --files0-f=x' 'sort --files0-from=x' \
  'sort --random-s=x in' 'sort --random-source=x in' 'sort -no out in' 'sort -nro in' \
  'sort -ro in.txt' 'sort -n -o out in' 'sort -oT in' 'sort -S 1G in' \
  'diff --pag a b' 'diff --pa a b' 'diff -ul a b' 'diff -ql a b' 'diff --color=always --pag a b' \
  'date 112912002026' 'date +%F 112912002026' 'date -I 112912002026' 'date --iso-8601 112912002026' \
  'date --se=x' 'date --set x' 'date -f file' 'date --file=file' 'date -r file' 'date --reference=file' \
  'date -us' 'date --da=2 +%F' 'date -' 'date --utc=x' \
  "sed -ni 1p f.txt" "sed --expression=1p f.txt"; do
  expect_deny "coord: allowlist refuses: $c" "$COORD" "$(bash_call "$c")" "${COORD_ENV[@]}"
done
expect_deny_with "coord: a date operand that sets the clock names the rule" "would set the clock" \
  "$COORD" "$(bash_call 'date 112912002026')" "${COORD_ENV[@]}"
expect_deny_with "coord: a second uniq operand names the output file rule" "takes one input" \
  "$COORD" "$(bash_call 'uniq - out.txt')" "${COORD_ENV[@]}"

# ── Guard friction F5: an active coordinator may not steer or restart a child ──
for mode in steer restart; do
  expect_deny_with "coord: active coordinator: send with mode $mode is denied" "may not $mode a child" \
    "$COORD" "$(tool_call mcp__t3-code__t3_thread_send "{\"threadId\":\"child-1\",\"mode\":\"$mode\",\"message\":\"x\"}")" \
    "${COORD_ENV[@]}"
done
for mode in queue auto; do
  expect_allow "coord: active coordinator: send with mode $mode is allowed" "$COORD" \
    "$(tool_call mcp__t3-code__t3_thread_send "{\"threadId\":\"child-1\",\"mode\":\"$mode\",\"message\":\"x\"}")" \
    "${COORD_ENV[@]}"
done
expect_allow "coord: active coordinator: send without a mode is allowed (queue by default)" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_send '{"threadId":"child-1","message":"x"}')" "${COORD_ENV[@]}"
expect_deny "coord: active coordinator: steer on the attachments send is denied too" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_send_attachments '{"threadId":"child-1","mode":"steer"}')" "${COORD_ENV[@]}"

# ── Guard friction F8: GIT_CONFIG* by env is denied; commit identity goes by GIT_AUTHOR_* ──
expect_deny "f8: env GIT_CONFIG_GLOBAL=... then git is denied" "$WORKER" \
  "$(bash_call "env GIT_CONFIG_GLOBAL=$out/gitconfig git -C $wt status")" "${WORKER_ENV[@]}"
expect_deny "f8: a GIT_CONFIG_GLOBAL prefix on git commit is denied" "$WORKER" \
  "$(bash_call "GIT_CONFIG_GLOBAL=$out/gitconfig git -C $wt commit --allow-empty -m m")" "${WORKER_ENV[@]}"
# Current behavior, pinned: `git -c user.name=... commit` is refused (-c cannot be analyzed),
# and the reason names the environment route.
expect_deny_with "f8: git -c user.name/-c user.email commit is refused; the reason names GIT_AUTHOR_NAME" \
  "GIT_AUTHOR_NAME" "$WORKER" \
  "$(bash_call "git -c user.name=x -c user.email=y -C $wt commit --allow-empty -m m")" "${WORKER_ENV[@]}"
expect_allow "f8: the sanctioned route: GIT_AUTHOR_*/GIT_COMMITTER_* in the environment, then git commit" "$WORKER" \
  "$(bash_call "GIT_AUTHOR_NAME=x GIT_AUTHOR_EMAIL=y GIT_COMMITTER_NAME=x GIT_COMMITTER_EMAIL=y git -C $wt commit --allow-empty -m m")" \
  "${WORKER_ENV[@]}"

# ── Guard friction F7: a relaunch on the same branch after worker remove --branch ──
# The first child binds its worktree on a branch with a thread id, so the thread is pinned.
# The orchestrator then runs worker remove --branch, removes that worktree and adds a fresh
# one on the same branch. The second registration must bind, under a new thread id, too.
rl=$tmp/relaunch
rlreg=$rl/workers.json
rlrepo=$rl/repo
mkdir -p "$rl"
echo '{}' >"$rlreg"
git init -q -b main "$rlrepo"
git -C "$rlrepo" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m base

# rl_run <args...>: playbook-registry.sh with the relaunch registries.
rl_run() {
  (cd "$tmp" && env -i PATH="$PATH" HOME="$home" PLAYBOOK_WORKER_REGISTRY="$rlreg" \
    PLAYBOOK_REVIEW_REGISTRY="$rl/reviews.json" PLAYBOOK_COORDINATOR_REGISTRY="$tmp/coordinators.json" \
    PLAYBOOK_WORKTREES_ROOT="$rl/worktrees" bash "$hooks/playbook-registry.sh" "$@")
}

check "f7: worker add --branch registers feature/rl for the first child" rl_run worker add --branch feature/rl
git -C "$rlrepo" worktree add -q -b feature/rl "$rl/wt-a" main
GUARD_DIR=$rl/wt-a expect_allow "f7: the first child binds its worktree and pins its thread" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$rl/wt-a/a.rs\"}")" PLAYBOOK_WORKER_REGISTRY="$rlreg" T3CODE_THREAD_ID=child-rl1
check "f7: the thread is pinned to the first worktree" jq -e --arg t child-rl1 'has($t)' "$rlreg"
check "f7: worker remove --branch feature/rl unregisters the branch" rl_run worker remove --branch feature/rl
check "f7: no key of the removed branch remains, pins included" jq -e 'keys == []' "$rlreg"
git -C "$rlrepo" worktree remove --force "$rl/wt-a"
git -C "$rlrepo" worktree add -q "$rl/wt-b" feature/rl
check "f7: worker add --branch registers the same branch again" rl_run worker add --branch feature/rl
GUARD_DIR=$rl/wt-b expect_allow "f7: a fresh worktree on the same branch binds under a new thread" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$rl/wt-b/a.rs\"}")" PLAYBOOK_WORKER_REGISTRY="$rlreg" T3CODE_THREAD_ID=child-rl2
GUARD_DIR=$rl/wt-b expect_deny "f7: the fresh worktree stays guarded after binding" "$WORKER" \
  "$(tool_call Edit "{\"file_path\":\"$out/x\"}")" PLAYBOOK_WORKER_REGISTRY="$rlreg" T3CODE_THREAD_ID=child-rl2
# Intentional refusal, kept: while wt-b still holds the branch binding, a second worktree on
# the same branch is denied, and the reason tells the agent how to proceed.
git -C "$rlrepo" worktree add -q -f "$rl/wt-c" feature/rl
GUARD_DIR=$rl/wt-c expect_deny_with "f7: a second worktree while the branch is still bound is refused, and the reason names the way out" \
  "use a new branch name" "$WORKER" "$(tool_call Edit "{\"file_path\":\"$rl/wt-c/a.rs\"}")" \
  PLAYBOOK_WORKER_REGISTRY="$rlreg" T3CODE_THREAD_ID=child-rl3

# ── Unquoted expansion in the screened text tools ──────────────────────
# The shell expands an unquoted glob, brace, ~ or $ before the program runs, so the argv can
# differ from the words the guard read. The screened tools refuse such an argument. Quoted and
# backslash-escaped characters are literal and stay allowed.
check "expansion fixture: unquoted *.txt expands to two operands in the fixture directory" \
  bash -c 'cd "$1" && set -- *.txt && [ "$#" -eq 2 ]' _ "$glob"
EXP_REASON="unquoted expansion; quote the argument or list files explicitly"
for c in 'uniq *.txt' 'uniq -c a.txt b*' 'sort *.txt' 'sort $X' 'sort "$X"' 'sort $OPT a.txt' \
  'diff {a.txt,b.txt}' 'diff a.txt {b,c}.txt' 'date -d ~ +%F' 'date -d ~/x +%F' \
  'test -f *' '[ -d src* ]' 'grep -n [ab].txt' 'sed -n 1p *.txt' 'sed -n 1p f?.txt' 'tr a-z A-Z $X'; do
  GUARD_DIR=$glob expect_deny_with "coord: unquoted expansion is refused: $c" "$EXP_REASON" \
    "$COORD" "$(bash_call "$c")" "${COORD_ENV[@]}"
done
for c in "uniq '*.txt'" 'uniq "*.txt"' 'uniq \*.txt' "sort 'a{b,c}'" "date -d '~' +%F" \
  "test -f 'a*'" "[ -d '\$HOME' ]" "echo abc | tr '[:lower:]' '[:upper:]'" 'sort "a b" a.txt' \
  "sed -n '1,3p' 'a*.txt'" 'uniq -c "a.txt"' '[ -f a.txt ]'; do
  GUARD_DIR=$glob expect_allow "coord: quoted or escaped literal is allowed: $c" "$COORD" \
    "$(bash_call "$c")" "${COORD_ENV[@]}"
done
# A $ that starts no expansion is literal, and so is an ANSI-C $'…' string: the shell passes its
# decoded text as one quoted word, so the decoded argument is what the option checks see.
for c in "sort \$'literal*'" "grep \$'it\\'s' file" 'grep "$" input.txt' \
  "grep 'a\$' f" 'grep "a$" f' 'grep a\$ f' "grep \$'\\x41' f" 'grep "$" -' 'grep "$ " f'; do
  GUARD_DIR=$glob expect_allow "coord: a literal \$ or ANSI-C string is allowed: $c" "$COORD" \
    "$(bash_call "$c")" "${COORD_ENV[@]}"
done
# Bash also expands an unquoted ~ after an = or : in an assignment-shaped word, arguments included:
# `grep x=~ f` passes x=/home/… . Such a ~ is refused; a quoted ~ and a revision such as HEAD~1 are
# literal and allowed.
for c in 'grep x=~ input' 'grep x=~/a input' 'grep PATH=a:~/b input' 'grep --opt=~ input' \
  'grep a:~ input'; do
  GUARD_DIR=$glob expect_deny_with "coord: an unquoted ~ after = or : is refused: $c" "$EXP_REASON" \
    "$COORD" "$(bash_call "$c")" "${COORD_ENV[@]}"
done
for c in "grep 'x=~' input" 'grep "x=~" input' "grep 'a:~/b' input" 'grep HEAD~1 input' \
  'grep main~3 input' 'grep "HEAD~1" input'; do
  GUARD_DIR=$glob expect_allow "coord: a quoted ~ or a revision is allowed: $c" "$COORD" \
    "$(bash_call "$c")" "${COORD_ENV[@]}"
done
# A line continuation that is not inside a word separates arguments, as the shell reads it.
GUARD_DIR=$glob expect_allow "coord: a continuation between arguments is allowed" "$COORD" \
  "$(bash_call "$(printf 'grep a \\\n f')")" "${COORD_ENV[@]}"
# A decoded argument is screened as the words the shell passes, not as the source spelling.
for c in "sort \$'-o' x" "sort \$'\\x2do' x" "sort \$'\\055o' x"; do
  GUARD_DIR=$glob expect_deny_with "coord: an ANSI-C string that decodes to a refused option is denied by the option rule: $c" \
    "is not on the read-only allowlist" "$COORD" "$(bash_call "$c")" "${COORD_ENV[@]}"
done
for c in 'grep "$1" f' 'grep $1 f' 'grep "${X}" f' 'grep "$X" f' 'grep "a$X" f' 'grep "$@" f' \
  'grep "$(id)" f' 'grep $"$X" f'; do
  GUARD_DIR=$glob expect_deny "coord: a \$ that starts an expansion is refused: $c" "$COORD" \
    "$(bash_call "$c")" "${COORD_ENV[@]}"
done
# A line continuation (backslash-newline) is removed by the shell before it reads an expansion, so
# `$\<newline>HOME` expands while the parser reads a literal $. The word is refused, unquoted and
# inside double quotes; the reason tells the agent to put the argument on one line.
CONT_REASON="line continuation inside an argument; put the argument on one line"
for c in $'grep $\\\nHOME f' $'grep "$\\\nHOME" f' $'grep $\\\n"HOME" f' $'sort $\\\n\'-o\' x' \
  $'grep a\\\nb f' $'grep "a\\\nb" f'; do
  label=${c//$'\n'/<nl>}
  GUARD_DIR=$glob expect_deny_with "coord: a line continuation inside an argument is refused: $label" \
    "$CONT_REASON" "$COORD" "$(bash_call "$c")" "${COORD_ENV[@]}"
done
# A $"…" locale string is translated by the shell, so the text it runs can differ from the text the
# guard read. It is refused with its own reason, and an option hidden in it is refused too.
for c in 'grep $"a*" f' 'grep $"HOME" f' 'sort $"-o" x' 'grep a$"b" f' 'uniq $"-c" a.txt'; do
  GUARD_DIR=$glob expect_deny_with "coord: a locale string \$\"…\" is refused: $c" "locale string" \
    "$COORD" "$(bash_call "$c")" "${COORD_ENV[@]}"
done
expect_deny_with "coord: a locale string names the plain-quotes fix in its reason" \
  "use plain quotes" "$COORD" "$(bash_call 'grep $"a" f')" "${COORD_ENV[@]}"
expect_deny_with "coord: an ANSI-C \\u escape is not modelled and is refused with a reason" \
  "unsupported ANSI-C escape" "$COORD" "$(bash_call "grep \$'\\u0041' f")" "${COORD_ENV[@]}"
expect_deny_with "coord: an ANSI-C escape that decodes to NUL is refused with a reason" \
  "NUL" "$COORD" "$(bash_call "grep \$'a\\x00b' f")" "${COORD_ENV[@]}"
expect_deny_with "coord: an ANSI-C escape that decodes to a US or RS byte is refused" \
  "control byte" "$COORD" "$(bash_call "grep \$'a\\x1fb' f")" "${COORD_ENV[@]}"
expect_deny "coord: a backtick in a screened tool is refused by the parser" "$COORD" \
  "$(bash_call 'sort `echo a`')" "${COORD_ENV[@]}"
expect_deny "coord: process substitution in a screened tool is refused by the parser" "$COORD" \
  "$(bash_call 'diff <(echo a) b')" "${COORD_ENV[@]}"
# A control byte would split a word differently in the guard than in the shell.
expect_deny_with "coord: a US (0x1f) byte in the command is refused; the reason names the bytes" \
  "control bytes" "$COORD" "$(bash_call "$(printf 'sort x\x1f-o\x1fout in')")" "${COORD_ENV[@]}"
expect_deny_with "coord: an RS (0x1e) byte in the command is refused" \
  "control bytes" "$COORD" "$(bash_call "$(printf 'uniq a\x1eb')")" "${COORD_ENV[@]}"

# ── Fix round 2 for PR #15: heartbeat gate, renewal fields, rotation result, verdict readback ──
hb=$here/../../skills/bootstrap-repo/references/heartbeat.template.md
rot=$here/../../skills/orchestrate/references/rotation.md
readme=$here/../../README.md
# f1: the shared gate runs on every scheduled run; a heartbeat is not found by its prompt prefix.
check "pr15 f1: the template runs the shared stale-prompt gate on every scheduled run, whatever the first line" \
  grep -q -F -- 'runs on every scheduled run, whatever the first line of the prompt says' "$hb"
check "pr15 f1: the template's gate names the v3 step names it checks" \
  grep -q -F -- '"Stale check and shift record", "Rotation first", "Shift-end and handoff gate" and "Wakeup pass"' "$hb"
check "pr15 f1: the shared gate identifies a heartbeat by its scheduled event, not its first line" \
  grep -q -F -- 'judge it by that event, never by the prompt' "$skill"
check "pr15 f1: the shared gate no longer identifies heartbeats by the prompt prefix" \
  bash -c "! grep -q -F -- 'its prompt begins \`Heartbeat for orchestrator thread\`' '$skill'"
# f2: all three renewal fields are checked before generic validation, on both paths.
check "pr15 f2: the template checks all three renewal fields before validation" \
  grep -q -F -- 'no `Generation:` line, no `Generation started:` line or no `Baseline:` line' "$hb"
check "pr15 f2: the template no longer checks only two renewal fields" \
  bash -c "! grep -q -F -- 'If the body has no \`Generation started:\` line' '$hb'"
check "pr15 f2: the rotation pass checks the three renewal fields before validation" \
  grep -q -F -- 'Check its three renewal fields (`Generation`, `Generation started` and `Baseline`) before any other validation' "$rot"
# f3: rotation returns PROCEED or STOP, and both callers act only on that result.
check "pr15 f3: the rotation pass defines the PROCEED and STOP result" \
  grep -q -F -- '**Result.** Each pass returns exactly one result' "$rot"
check "pr15 f3: an in-flight renewal under 20 minutes returns STOP, never PROCEED" \
  grep -q -F -- 'otherwise: return `STOP`. The packet is still in flight' "$rot"
check "pr15 f3: an unreadable record returns STOP" \
  grep -q -F -- 'If it is unreadable, return `STOP`' "$rot"
check "pr15 f3: the heartbeat continues only on PROCEED" \
  grep -q -F -- 'Only `PROCEED` continues, and a read that failed is never `PROCEED`' "$hb"
check "pr15 f3: the wakeup pass continues only on PROCEED" \
  grep -q -F -- 'Only `PROCEED` continues.' "$skill"
check "pr15 f3: the old retired-or-renewal-sent continue rule is gone from the heartbeat" \
  bash -c "! grep -q -F -- 'If the pass retired the coordinator or sent a renewal' '$hb'"
check "pr15 f3: the old retired-or-renewal-sent continue rule is gone from the wakeup pass" \
  bash -c "! grep -q -F -- 'If it retires the coordinator or sends a renewal' '$skill'"
# f4: the shared skill names the capability, not a provider's tool; the README maps it with repo and number.
check "pr15 f4: no skill names a provider tool (mcp__ prefix)" \
  bash -c "! grep -rq -F -- 'mcp__' '$here/../../skills'"
check "pr15 f4: the shared skill asks for the PR comment with the repository and PR number" \
  grep -q -F -- 'through the host'"'"'s PR comment capability, with the repository `<owner>/<repo>` and the PR number `<n>`' "$skill"
check "pr15 f4: the README host mapping gives the concrete call with repository and number" \
  grep -q -F -- 'with `repository` `<owner>/<repo>`, `number` the PR number' "$readme"
# f5: the readback needs a trusted author and the exact verdict lines; the returned comment is verified.
check "pr15 f5: the readback accepts only a comment by a trusted author" \
  grep -q -F -- 'a comment by a trusted author (a login on the handbook' "$skill"
check "pr15 f5: a comment from any other login never counts" \
  grep -q -F -- 'A comment from any other login never counts' "$skill"
check "pr15 f5: the readback needs an APPROVE record that publish-pr section 3A accepts for this tuple" \
  grep -q -F -- 'is an `APPROVE` verdict record for this tuple that `publish-pr` section 3A accepts, checks 2 and 3 (its `Verdict:` and `Tuple:` lines)' "$skill"
check "pr15 f5: the verdict post and readback use the publish-pr section 3A schema (blind-review section 5)" \
  grep -q -F -- 'That record schema is the one of `blind-review` section 5, the same schema the post below uses and `publish-pr` section 3A validates' "$skill"
check "pr15 f5: no skill names the old Reviewed Tuple or VERDICT verdict fields" \
  bash -c "! grep -rq -F -e 'Reviewed Tuple' -e '**VERDICT:**' -e '\`VERDICT\` line' '$here/../../skills'"
check "pr15 f5: the returned comment is verified before enqueue" \
  grep -q -F -- 'verify the returned comment by the same trusted-author and exact-line test' "$skill"
check "pr15 f5: the returned comment is looked up and verified in one pinned sentence" \
  grep -q -F -- 'find the one comment whose `id` or `url` equals the identity the post returned, and verify the returned comment by the same trusted-author and exact-line test' "$skill"
check "pr15 f5: the old unfiltered tuple-only readback is gone" \
  bash -c "! grep -q -F -- 'confirm one contains the tuple' '$skill'"
check "pr15 f5: the APPROVE dedup and readback apply newest-verdict precedence (publish-pr section 3A, check 7)" \
  grep -q -F -- 'The APPROVE must also be the newest verdict for the tuple (`publish-pr` section 3A, check 7)' "$skill"

# Verdict readback is status-neutral: it runs for APPROVE, REQUEST_CHANGES and BLOCKED alike, and the
# newest-verdict check belongs only to the decision to publish an APPROVE (publish-pr section 3A).
check "readback: every verdict is read back by its id or URL and checked against the posted Verdict line" \
  grep -q -F -- 'The post is read back, for every verdict: fetch the returned comment by its id or URL, verify the returned comment by the same trusted-author and exact-line test, and check that its `Verdict:` line equals the verdict that was posted (`APPROVE`, `REQUEST_CHANGES` or `BLOCKED`).' "$skill"
check "readback: a REQUEST_CHANGES verdict is read back the same way, status-neutral" \
  grep -q -F -- 'The readback is status-neutral: a `REQUEST_CHANGES` or `BLOCKED` verdict is read back the same way' "$skill"
check "readback: the readback does not ask for the newest verdict" \
  grep -q -F -- 'the readback does not ask whether the verdict is the newest for its tuple' "$skill"
check "readback: the newest-verdict check applies only when deciding to publish an APPROVE" \
  grep -q -F -- 'The newest-verdict check (`publish-pr` section 3A, check 7) applies only when deciding to publish an APPROVE.' "$skill"
check "readback: the old readback that required the newest verdict is gone" \
  bash -c "! grep -q -F -- 'and check that it is now the newest verdict for the tuple' '$skill'"

# ── Fix round 3 for PR #15: legacy schedules, unknown registry state, failed reads ──
hbref=$here/../../skills/orchestrate/references/heartbeat.md
shr=$here/../../skills/orchestrate/references/shift-record.md
# f6: the gate checks the stored prompt before any of its steps runs; a legacy schedule runs none of them.
check "pr15 f6: the gate checks the stored prompt before any step of that text is read or run" \
  grep -q -F -- 'before any step of that text is read as an instruction or run, whatever the stored text says' "$skill"
check "pr15 f6: a legacy scheduled prompt runs none of its own steps, including retire, teardown, post or dispatch" \
  grep -q -F -- 'It runs none of its own steps, including a step that retires, tears down, posts or dispatches' "$skill"
check "pr15 f6: the rollout deletes or rewrites every legacy heartbeat before v3 is adopted" \
  grep -q -F -- 'every legacy heartbeat bound to this thread (one whose prompt lacks `Template version: 3`) is deleted or rewritten' "$skill"
check "pr15 f6: the startup deletes a legacy heartbeat before the record repair" \
  grep -q -F -- 'deletes it first, before the record repair' "$skill"
check "pr15 f6: the migration deletes the legacy heartbeat as its first step" \
  grep -q -F -- '1. **Delete the legacy heartbeat first.**' "$hbref"
check "pr15 f6: the migration no longer claims a legacy heartbeat stops itself" \
  bash -c "! grep -q -F -- 'If the old heartbeat runs before step 1' '$hbref'"
check "pr15 f6: the startup no longer replaces a legacy heartbeat after the migration" \
  bash -c "! grep -q -F -- 'replaces it, after the migration' '$skill'"
# f7: an unknown registry state returns STOP wherever it is read; only a confirmed condition is a refusal.
check "pr15 f7: a failed retire is unknown and returns STOP, not a refusal" \
  grep -q -F -- 'Any other failure, including an unreadable registry' "$rot"
check "pr15 f7: an unreadable registry is no longer listed among the refusals" \
  bash -c "! grep -q -F -- 'or an unreadable registry): the shift is not over' '$rot'"
check "pr15 f7: a refused retire is limited to the confirmed conditions" \
  grep -q -F -- 'with a message that names one of these confirmed conditions' "$rot"
check "pr15 f7: a confirmed unregistered thread continues the pass" \
  grep -q -F -- 'A confirmed unregistered thread continues this pass' "$rot"
check "pr15 f7: an unknown registry state on the pass itself returns STOP" \
  grep -q -F -- 'An unknown result, including a failed read, returns `STOP`' "$rot"
check "pr15 f7: a failed completeness read returns STOP" \
  grep -q -F -- 'A read that fails makes completeness unknown, and the pass returns `STOP`' "$rot"
check "pr15 f7: only a confirmed incomplete slice lets the pass continue" \
  grep -q -F -- 'or a confirmed incomplete slice, does not end the pass' "$rot"
check "pr15 f7: the old incomplete-slice continue rule is gone" \
  bash -c "! grep -q -F -- 'or a slice that is not complete, does not end the pass' '$rot'"
check "pr15 f7: a failed final record stops the pass before the retire runs" \
  grep -q -F -- 'If it cannot be posted, return `STOP` before the retire runs' "$rot"
check "pr15 f7: a failed correcting record stops the pass" \
  grep -q -F -- 'If that record cannot be posted, return `STOP`' "$rot"
check "pr15 f7: a failed post of the pending record stops the pass before the packet" \
  grep -q -F -- 'A failed post stops the pass before the packet is sent' "$rot"
check "pr15 f7: a commit record that cannot be posted stops the fresh context" \
  grep -q -F -- 'If the commit record cannot be posted, stop.' "$rot"
check "pr15 f7: a failed read is not an unknown count" \
  grep -q -F -- 'A failed read (a tool error, a timeout or a value that does not parse) is not `unknown`' "$rot"
check "pr15 f7: a count the host does not report fires nothing, and shift age still applies" \
  grep -q -F -- 'its trigger fires nothing, and shift age still applies' "$rot"
check "pr15 f7: PROCEED requires the header and the completeness reads" \
  grep -q -F -- 'the thread header were all read, the completeness reads succeeded' "$rot"
check "pr15 f7: a lookup that prints null is no record, and a pass treats it as unreadable" \
  grep -q -F -- 'a successful lookup that finds no record (it prints `null`), are both unreadable here' "$rot"
check "pr15 f7: a renewal, takeover or retire that cannot read the registry returns STOP" \
  grep -q -F -- 'cannot read the registry is unknown, and the pass that sees it returns `STOP`' "$rot"
check "pr15 f7: the shift record separates a failed lookup from a successful empty one" \
  grep -q -F -- 'A failed lookup is never read as no record.' "$shr"
check "pr15 f7: the shift record reads a null lookup as no record" \
  grep -q -F -- 'prints `null` (jq' "$shr"
check "pr15 f7: a successor stops when its read-back lookup fails" \
  grep -q -F -- 'A failed lookup, or a record that does not validate, stops the successor' "$shr"
check "pr15 f7: a successor schedules no heartbeat blind when the listing fails" \
  grep -q -F -- 'schedule nothing blind' "$shr"
check "pr15 f7: the heartbeat template treats a failed lookup or null output as unreadable" \
  grep -q -F -- 'fails (non-zero exit), or prints nothing or `null`' "$hb"
check "pr15 f7: the heartbeat template never reads a failed header read as PROCEED" \
  grep -q -F -- 'a failed header read is a failed read, and it is never `PROCEED`' "$hb"
check "pr15 f7: the heartbeat template refill launches nothing when the child listing fails" \
  grep -q -F -- 'so the refill launches nothing in this run' "$hb"
check "pr15 f7: the heartbeat template reports a failed child listing as unknown, not empty" \
  grep -q -F -- 'report the child state as unknown, not as empty' "$hb"
check "pr15 f7: the skill refill needs this run's child listing" \
  grep -q -F -- 'launch nothing in this run' "$skill"

# ── Fix round 4 (final) for PR #15: one read of each registry, and the legacy-schedule order ──
# status_unknown <name> <registry>: status must exit 1 with the unreadable message, print nothing
# on stdout, and never say the thread is not registered.
status_unknown() {
  local name=$1 reg=$2 rc=0
  as_thread "$reg" T-9 status >"$tmp/unknown-out" 2>"$tmp/unknown-err" || rc=$?
  if [ "$rc" -eq 1 ] && grep -q -F -- 'cannot read or parse the coordinator registry' "$tmp/unknown-err" \
    && ! grep -q -F -- 'not registered' "$tmp/unknown-err" && [ ! -s "$tmp/unknown-out" ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    echo "FAIL: $name -- exit $rc: $(cat "$tmp/unknown-err")"
  fi
}
printf '{"T-9": ' >"$tmp/f8-truncated.json"
status_unknown "status: a truncated registry is unknown, not not-registered" "$tmp/f8-truncated.json"
printf '[]\n' >"$tmp/f8-array.json"
status_unknown "status: a registry that is a JSON array is unknown, not not-registered" "$tmp/f8-array.json"
printf 'null\n' >"$tmp/f8-null.json"
status_unknown "status: a registry that is null is unknown, not not-registered" "$tmp/f8-null.json"
printf '' >"$tmp/f8-empty.json"
status_unknown "status: an empty registry file is unknown, not not-registered" "$tmp/f8-empty.json"
printf '{"T-9": "not-an-entry"}\n' >"$tmp/f8-scalar-entry.json"
status_unknown "status: an entry that is not an object is unknown, with no partial report" "$tmp/f8-scalar-entry.json"
# A missing key is the only "not registered": the registry is valid and has no T-9.
as_thread "$ren" T-9 status >/dev/null 2>"$tmp/f8-missing-err" || true
check "status: a valid registry without the key says not registered" grep -q -F -- 'thread T-9 is not registered' "$tmp/f8-missing-err"
check "status: a missing key is never reported as unreadable" bash -c "! grep -q -F -- 'cannot read' '$tmp/f8-missing-err'"
# A review or worker registry that does not parse is refused, and nothing in it changes.
f8_bad_reviews=$tmp/f8-bad-reviews.json
printf '{"rev-1": ' >"$f8_bad_reviews"
cp -- "$f8_bad_reviews" "$tmp/f8-bad-reviews.before"
rc=0
env -i PATH="$PATH" HOME="$home" PLAYBOOK_COORDINATOR_REGISTRY="$ren" PLAYBOOK_REVIEW_REGISTRY="$f8_bad_reviews" \
  T3CODE_THREAD_ID=L-1 bash "$hooks/playbook-registry.sh" review remove rev-1 >/dev/null 2>"$tmp/f8-review-err" || rc=$?
check "review remove: a malformed review registry is refused" test "$rc" -ne 0
check "review remove: a malformed review registry is left as it was" cmp -s -- "$tmp/f8-bad-reviews.before" "$f8_bad_reviews"
check "review remove: the refusal does not claim the key is absent" bash -c "! grep -q -F -- 'no review registration' '$tmp/f8-review-err'"
f8_bad_workers=$tmp/f8-bad-workers.json
printf '{"branch:old": ' >"$f8_bad_workers"
cp -- "$f8_bad_workers" "$tmp/f8-bad-workers.before"
rc=0
env -i PATH="$PATH" HOME="$home" PLAYBOOK_COORDINATOR_REGISTRY="$ren" PLAYBOOK_WORKER_REGISTRY="$f8_bad_workers" \
  PLAYBOOK_REVIEW_REGISTRY="$reviews_reg" T3CODE_THREAD_ID=L-1 bash "$hooks/playbook-registry.sh" worker add --branch feature/f8 \
  >/dev/null 2>"$tmp/f8-worker-err" || rc=$?
check "worker add --branch: a malformed worker registry is refused" test "$rc" -ne 0
check "worker add --branch: a malformed worker registry is left as it was" cmp -s -- "$tmp/f8-bad-workers.before" "$f8_bad_workers"
# Each command reads its registry once: the subcommands name the file only in their one read.
hreg=$hooks/playbook-registry.sh
check "f8: status reads the coordinator registry into one copy" \
  grep -q -F -- 'doc=$(cat -- "$coordinators" 2>/dev/null) || doc=""' "$hreg"
check "f8: status has no validate-then-read jq call" \
  bash -c "! sed -n '/^status() {/,/^}/p' '$hreg' | grep -q -F -- 'jq -e'"
check "f8: review removal reads each registry into one copy" \
  grep -q -F -- 'doc=$(cat -- "$reviews" 2>/dev/null) || doc=""' "$hreg"
check "f8: no registry read falls back to an empty value (realpath lookups are not registry reads)" \
  bash -c "! grep -F -- '|| root=\"\"' '$hreg' | grep -q -v -F -- realpath && ! grep -q -F -- '|| entry_wt=\"\"' '$hreg' && ! grep -q -F -- '|| entry_br=\"\"' '$hreg'"
check "f8: the own-entry guard refuses an unreadable file instead of skipping it" \
  bash -c "! grep -q -F -- '[ -r \"\$file\" ]' '$hreg'"
check "f8: the branch check no longer skips an unreadable registry" \
  bash -c "! grep -q -F -- 'if [ -r \"\$1\" ] && jq' '$hreg'"
check "f8: the coordinator retire reads each child registry in one call" \
  grep -q -F -- 'jq -r -s '"'"'if length == 1 and (.[0] | type) == "object" then .[0] | keys | join(", ") else error("not one object") end'"'"' "$f"' "$hreg"
# The startup: the legacy-schedule step runs before the shift record, and the record before the heartbeat.
l5=$(grep -n -F -- '5. **Legacy schedules, before the shift record.**' "$skill" | cut -d: -f1)
l6=$(grep -n -F -- '6. **Shift record.**' "$skill" | cut -d: -f1)
l7=$(grep -n -F -- '7. Ensure a **thread-bound 20-minute heartbeat**' "$skill" | cut -d: -f1)
check "f8 order: the legacy-schedule step is step 5" test -n "$l5"
check "f8 order: the shift record is step 6, after the legacy step" test -n "$l6" -a -n "$l5" -a "$l5" -lt "$l6"
check "f8 order: the heartbeat is step 7, after the shift record" test -n "$l7" -a -n "$l6" -a "$l6" -lt "$l7"
check "f8 order: the legacy step does not read or validate the record until no legacy schedule is left" \
  grep -q -F -- 'do not read, repair or validate the record, and do not schedule anything, until none is left' "$skill"
check "f8 order: the legacy step stops the startup when it cannot delete or disable a legacy schedule" \
  grep -q -F -- 'If it cannot be deleted or disabled, or the listing fails, stop this startup' "$skill"
check "f8 order: a legacy record is repaired only after step 5" \
  grep -q -F -- 'repair it only after step 5 has finished' "$skill"
check "f8 order: the heartbeat step follows the valid record" \
  grep -q -F -- 'after step 6 so its first run finds a valid record' "$skill"
check "f8 order: the heartbeat step relies on the startup having removed legacy schedules" \
  grep -q -F -- 'Step 5 has already removed every legacy heartbeat bound to this thread, so this step schedules only the v3 one.' "$skill"
check "f8 order: the record reference names step 6" \
  grep -q -F -- 'section 1, step 6, and section 5).' "$shr"
check "f8 order: the heartbeat reference names step 7" \
  grep -q -F -- 'Read this when you schedule the heartbeat (`SKILL.md` section 1, step 7)' "$hbref"
check "f8 order: the heartbeat migration deletes the legacy schedule in the startup, before the record" \
  grep -q -F -- 'The startup does this in its step 5' "$hbref"
check "f8 order: rotation states that a legacy prompt never reaches a pass" \
  grep -q -F -- 'A legacy scheduled prompt (one without `Template version: 3`) never reaches these passes' "$rot"
check "f8 order: rotation names the startup's legacy step" \
  grep -q -F -- 'the startup deletes it before the record is read (`SKILL.md`, section 1, step 5)' "$rot"
check "f8: rotation says status reads the registry once" \
  grep -q -F -- '`status` reads the registry once and checks membership and reports from that same copy' "$rot"
check "f8: rotation says only an explicit missing key is unregistered" \
  grep -q -F -- 'Only an explicit missing key is unregistered.' "$rot"
# ── Coordinator discipline: role lanes, owner decisions, status evidence, review briefs ──
# Text-match cases for the rules written in the orchestrate, council-review, browser-verify,
# blind-review, rebase-and-fix and bootstrap-repo skills. Each phrase is the exact wording of
# its rule, so a rule that is reworded fails here until its case is updated on purpose.
cd_skill=$here/../../skills/orchestrate/SKILL.md
cd_dec=$here/../../skills/orchestrate/references/owner-decisions.md
cd_dc=$here/../../skills/orchestrate/references/decisions-chat.md
cd_pol=$here/../../skills/bootstrap-repo/references/review-policy.template.md
cd_orch=$here/../../skills/bootstrap-repo/references/orchestration.template.md
cd_council=$here/../../skills/council-review/SKILL.md
cd_bv=$here/../../skills/browser-verify/SKILL.md
cd_bb=$here/../../skills/blind-review/SKILL.md
cd_rf=$here/../../skills/rebase-and-fix/SKILL.md
# #20: role lanes. The coordinator reads the table and never writes it; a costlier lane needs an E-id.
check "c20: the policy has a role table with coordinator, implementer, reviewer, judge and seat rows" \
  bash -c "grep -q -F -- '## Role lanes' '$cd_pol' && grep -q -F -- '| Coordinator |' '$cd_pol' && grep -q -F -- '| Implementer |' '$cd_pol' && grep -q -F -- '| Reviewer |' '$cd_pol' && grep -q -F -- '| Council judge |' '$cd_pol' && grep -q -F -- '| Council seat, default |' '$cd_pol'"
check "c20: the coordinator reads the role table and never writes it" \
  grep -q -F -- 'Reads this table and never writes it.' "$cd_pol"
check "c20: a costlier lane needs an owner E-id that names the role, the model, the effort and the scope" \
  grep -q -F -- 'each need an owner E-id that names the role, the model, the effort and the scope' "$cd_pol"
check "c20: an E-id never carries over to another PR" \
  grep -q -F -- 'An E-id never carries over to another PR.' "$cd_pol"
check "c20: a quota shortage is a HOLD that never moves a role up" \
  grep -q -F -- 'HOLD and ask the owner. Never move a role up to a costlier lane.' "$cd_pol"
check "c20: the default council is exactly one top-tier seat at medium effort" \
  grep -q -F -- 'Exactly one seat on the top-tier model at `medium` effort.' "$cd_pol"
check "c20: the role table names the council seat default" \
  grep -q -F -- '`<top-tier model id>` for exactly one seat; the reviewer lane for every other seat' "$cd_pol"
check "c20: the orchestrate role boundary carries the role lanes and the costlier-lane E-id rule" \
  bash -c "grep -q -F -- '**Role lanes.**' '$cd_skill' && grep -q -F -- 'the coordinator never writes that table' '$cd_skill' && grep -q -F -- 'needs an owner E-id that names the role, the model, the effort and the scope' '$cd_skill' && grep -q -F -- 'it never moves a role up to a costlier lane' '$cd_skill'"
check "c20: a council record lists each seat's model, effort, lane and authorizing row or E-id" \
  grep -q -F -- '<seat>: <model> / <effort> / <lane> (authorized by <policy row or E-id>)' "$cd_council"
check "c20: the council default is exactly one top-tier seat at medium effort" \
  grep -q -F -- 'exactly one seat on the top-tier model at `medium` effort' "$cd_council"
check "c20: a council is not silently extended: a costlier seat needs an E-id for this PR" \
  grep -q -F -- 'that names this PR, the role, the model, the effort and the scope' "$cd_council"
check "c20: the review brief carries the Defect classes line from the same policy read" \
  grep -q -F -- 'The brief also carries the policy' "$cd_skill"
check "c20: the policy template defines the Defect classes line as the review checklist" \
  grep -q -F -- '**Defect classes.** The checklist that every full review walks' "$cd_pol"
check "c20: a fix child launch checks the trend stop first" \
  grep -q -F -- 'Also check the trend stop in that section before launching a fix child' "$cd_skill"
# #21: status lines cite a record, UI verdicts need browser evidence, verdicts are not acceptance.
check "c21: a status line cites its record, and reads unknown without one" \
  bash -c "grep -q -F -- '**Status lines cite a record.**' '$cd_skill' && grep -q -F -- 'write \`unknown\`, never \`running\` or \`done\`' '$cd_skill'"
check "c21: a reviewer, council or UI verdict is never reported as owner acceptance (orchestrate)" \
  grep -q -F -- 'is never reported as owner acceptance' "$cd_skill"
check "c21: a reviewer, council or UI verdict is not owner acceptance (owner-decisions)" \
  grep -q -F -- 'A reviewer verdict, a council verdict and a UI verdict are not owner acceptance.' "$cd_dec"
check "c21: a UI verdict counts only with browser evidence on the exact candidate build" \
  grep -q -F -- 'A UI verdict counts only with this evidence on the exact candidate build: the build SHA, the routes checked, and screenshot paths or a recording.' "$cd_bv"
check "c21: a headless curl or an HTTP 200 is not UI evidence (browser-verify)" \
  grep -q -F -- 'A headless `curl` or an HTTP 200 is not evidence.' "$cd_bv"
check "c21: a headless curl or an HTTP 200 is not UI evidence (council-review)" \
  grep -q -F -- 'A headless `curl` or an HTTP 200 is not evidence.' "$cd_council"
check "c21: the council evidence for UI is the browser-verify evidence on the build SHA" \
  grep -q -F -- 'is the `browser-verify` evidence on the exact build SHA' "$cd_council"
check "c21: a council verdict is never presented as owner acceptance (council-review)" \
  grep -q -F -- 'A council verdict is never presented as owner acceptance.' "$cd_council"
check "c21: an option lists the capabilities and risks it gains or loses, each with its source" \
  bash -c "grep -q -F -- 'For each option, list the capabilities it gains and the risks it carries or removes.' '$cd_dec' && grep -q -F -- 'Each item cites its source' '$cd_dec'"
check "c21: a risk is reported at the size its source shows" \
  grep -q -F -- 'Report each risk at the size the source shows.' "$cd_dec"
check "c21: a question states its capabilities and risks with sources (decisions-chat)" \
  grep -q -F -- 'each with its source (`owner-decisions.md`, section 7)' "$cd_dc"
# #22: owner words are quoted with their source, and an interpretation is not applied.
check "c22: a relayed decision is the owner's quoted words with their source" \
  grep -q -F -- 'exact words in double quotes, then its source' "$cd_dec"
check "c22: the side chat quotes the owner's words with their source (decisions-chat)" \
  grep -q -F -- 'it quotes the words in double quotes with their source' "$cd_dc"
check "c22: a reading the owner did not say is marked Interpretation (unconfirmed)" \
  grep -q -F -- 'Interpretation (unconfirmed):' "$cd_dec"
check "c22: an unconfirmed interpretation is not applied as a rule" \
  grep -q -F -- 'An unconfirmed interpretation is not applied as a rule.' "$cd_dec"
check "c22: the quote rule binds helper and side-chat agents too" \
  grep -q -F -- 'This applies to every agent that relays a decision' "$cd_dec"
check "c22: the orchestrate brief example quotes the owner with its source" \
  grep -q -F -- 'Quote an owner decision verbatim with its E-id and its source' "$cd_skill"
# #23: ask only real decisions, silence is not consent, no manual owner work, one E-number sequence.
check "c23: the owner is asked only real decisions; a source that answers it is cited instead" \
  grep -q -F -- 'If one of them answers the question, decide it yourself and cite the source' "$cd_dec"
check "c23: silence is not consent: an unanswered change stays on HOLD" \
  grep -q -F -- 'An unanswered change stays on HOLD.' "$cd_dec"
check "c23: no skill takes the recommendation on a change when the owner is silent" \
  bash -c "! grep -rqF -- 'without an answer I take the recommendation' '$here/../../skills'"
check "c23: council-review no longer takes a (Recommended) default on silence" \
  bash -c "! grep -qF -- 'with a \`(Recommended)\` default for each item' '$cd_council' && grep -q -F -- 'An unanswered item stays HOLD' '$cd_council'"
check "c23: manual owner work is never offered as an option" \
  grep -q -F -- 'Never offer manual owner work' "$cd_dec"
check "c23: E-ids are namespaced per shift; a shift's side chat allocates only in its own namespace" \
  grep -q -F -- 'allocates ids only in its own namespace' "$cd_dec"
check "c23: the ledger line format carries the namespaced id, and an assigned id is never reused" \
  bash -c "grep -q -F -- 'E-ledger | E-<shift>-<n> | shift <shift-id>' '$cd_dec' && grep -q -F -- 'An id that was once assigned is never reused.' '$cd_dec'"
check "c23: the handbook names the project-wide decision ledger" \
  grep -q -F -- 'Decision ledger:' "$cd_orch"
check "c23: E-ids are unique across the project in the side-chat reference" \
  grep -q -F -- 'unique across the project' "$cd_dc"
check "c23: the orchestrate skill points to the owner-decisions rules before it asks, relays or assigns" \
  grep -q -F -- 'Read it before you ask, relay or assign.' "$cd_skill"
# (a) blind-review: the evidence field is required for HIGH and MED, optional for LOW.
check "a: a blind-review finding's evidence part is required for HIGH and MED and optional for LOW" \
  grep -q -F -- 'The evidence part is required for `HIGH` and `MED` and optional for `LOW` (section 4b).' "$cd_bb"
# (b) MED accept: one rule in rebase-and-fix and in council-review.
check "b: rebase-and-fix accepts a MED only with a recorded reason and an owner E-id" \
  grep -q -F -- 'accept a remaining `MED` only with a recorded reason and an owner E-id' "$cd_rf"
check "b: council-review accepts a MED only with a recorded reason and an owner E-id" \
  grep -q -F -- 'accepted only with a recorded reason and an owner E-id' "$cd_council"
# (c) the brief checklist: the Defect classes line is copied, and the trend stop is checked before a fix child.
check "c: the brief carries the policy's Defect classes line" \
  grep -q -F -- 'carries the policy'"'"'s `Defect classes:` line' "$cd_skill"

# ── Fix round 1 of #25: one allocator, role binding, trend wording, accept, classes, follow-up ──
cd_pub=$here/../../skills/publish-pr/SKILL.md
cd_bs=$here/../../skills/bootstrap-repo/SKILL.md
# 1. One E-number allocator: the side chat assigns every id, and no post-then-reread yield remains.
check "alloc: the side chat allocates ids only in its own namespace (owner-decisions)" \
  grep -q -F -- 'allocates ids only in its own namespace' "$cd_dec"
check "alloc: the post-then-reread yield step is removed (owner-decisions)" \
  bash -c "! grep -q -F -- 'Read the list again' '$cd_dec' && ! grep -q -F -- 'your number yields' '$cd_dec'"
check "alloc: the side chat returns a reserved id only after its ledger line is posted" \
  grep -q -F -- 'Only after that comment is posted, return the reserved id to the requester.' "$cd_dec"
check "alloc: a requester posts no E-id question until the reserved id is returned to it" \
  grep -q -F -- 'The requester posts no question that carries an E-id until the reserved id is returned to it' "$cd_dec"
check "alloc: only the side chat posts ledger lines, for its own namespace (owner-decisions)" \
  grep -q -F -- 'Only the side chat posts ledger lines for its namespace.' "$cd_dec"
check "alloc: decisions-chat has an Allocation section with the Allocate request and the reserved reply" \
  bash -c "grep -q -F -- '## Allocation' '$cd_dc' && grep -q -F -- 'Allocate <request-id> | slice <slice>' '$cd_dc' && grep -q -F -- 'E-<shift>-<n> reserved for <request-id>' '$cd_dc'"
check "alloc: the coordinator posts no E-id question before the reply names the id (decisions-chat)" \
  grep -q -F -- 'The coordinator posts no question that carries an E-id until that reply names the id.' "$cd_dc"
check "alloc: the side chat handles requests one at a time, so no id is issued twice (decisions-chat)" \
  grep -q -F -- 'two requests never receive the same id' "$cd_dc"
check "alloc: the orchestrate skill keeps one allocator per namespace, with no lock across chats" \
  grep -q -F -- 'Two chats never share a namespace, so no lock spans chats.' "$cd_skill"
check "alloc: the handbook says each side chat writes only the lines of its own namespace" \
  grep -q -F -- 'writes only the lines of its own namespace' "$cd_orch"
# 2. Role binding: every role, the coordinator included, is bound to the table on origin/<default>.
check "role: every role, the coordinator included, is bound to the table read from origin/<default> (orchestrate)" \
  bash -c "grep -q -F -- 'Every role is bound to the role table in \`docs/review-policy.md\`, read from \`origin/<default>\`' '$cd_skill' && grep -q -F -- 'the coordinator itself, on entry and on every resume (section 1)' '$cd_skill'"
check "role: the startup reads the role table and checks the coordinator's own row (orchestrate section 1)" \
  grep -q -F -- 'Read the role table from `origin/<default>` and check the coordinator' "$cd_skill"
check "role: the table is never read from a PR head or a relayed brief (orchestrate)" \
  grep -q -F -- 'The table is never read from a PR head or a relayed brief' "$cd_skill"
check "role: a coordinator whose own model or effort differs from its row dispatches nothing (orchestrate)" \
  grep -q -F -- 'dispatches nothing until an owner E-id names the mismatch' "$cd_skill"
check "role: every exception names the role, the model, the effort and the scope (orchestrate)" \
  grep -q -F -- 'needs an owner E-id that names the role, the model, the effort and the scope' "$cd_skill"
check "role: implementers, fixers, spikes and council seats read the same table as a reviewer (orchestrate)" \
  grep -q -F -- 'in the same trusted read as a reviewer' "$cd_skill"
check "role: the policy binds the coordinator to origin/<default> on entry and on every resume" \
  grep -q -F -- 'It reads the table from `origin/<default>` on entry and on every resume, never from a PR head.' "$cd_pol"
check "role: the policy binds every role, the coordinator included, to its row" \
  grep -q -F -- 'Every role, the coordinator included, takes its model and effort from its row.' "$cd_pol"
check "role: the council exception names this PR, the role, the model, the effort and the scope" \
  grep -q -F -- 'that names this PR, the role, the model, the effort and the scope' "$cd_council"
check "role: the bootstrap skill says every role reads the Role lanes table from the default branch" \
  grep -q -F -- 'reads that table from the default branch, never from a PR head' "$cd_bs"
# 3. Trend wording in orchestrate equals rebase-and-fix section 2b.
check "trend: orchestrate states the pair as two consecutive final REQUEST_CHANGES verdicts with intersecting classes" \
  grep -q -F -- 'two consecutive final verdicts, both `REQUEST_CHANGES`, whose blocking classes intersect' "$cd_skill"
check "trend: orchestrate resets the pair on any verdict in between" \
  grep -q -F -- 'Any verdict in between resets the pair.' "$cd_skill"
check "trend: orchestrate no longer pairs the last two REQUEST_CHANGES by a shared class" \
  bash -c "! grep -q -F -- 'the last two \`REQUEST_CHANGES\` verdicts share a defect class' '$cd_skill'"
check "trend: rebase-and-fix section 2b keeps the consecutive final-verdict pair" \
  grep -q -F -- 'compare the two most recent consecutive final verdicts on the PR' "$cd_rf"
# 4. An accept is a recorded disposition, never a gate override; publish-pr section 3A agrees.
check "accept: an accept is a recorded disposition, not a gate override (rebase-and-fix)" \
  grep -q -F -- 'Accepting a finding is a recorded disposition, not a gate override.' "$cd_rf"
check "accept: a blocking finding at the effective bar still needs a fresh final verdict (rebase-and-fix)" \
  grep -q -F -- 'still needs a fresh final verdict under the bar the owner authorized' "$cd_rf"
check "accept: a bar change is a separate recorded decision (rebase-and-fix)" \
  grep -q -F -- 'If the owner changes the bar, that is a separate recorded decision (E-id) that names the new value.' "$cd_rf"
check "accept: an accept never turns a REQUEST_CHANGES into an approval (publish-pr section 3A)" \
  grep -q -F -- 'accept of a finding never turns a `REQUEST_CHANGES` into an approval' "$cd_pub"
check "accept: an accepted finding is not a bar change (publish-pr section 3A)" \
  grep -q -F -- 'Accepting an individual finding (`rebase-and-fix` section 2b) is not a bar change' "$cd_pub"
# 5. One severity scale: blind-review's HIGH, MED, LOW and NIT, with no MEDIUM label anywhere in skills.
check "severity: council-review names no CRITICAL or MEDIUM label" \
  bash -c "! grep -q -F -- 'MEDIUM' '$cd_council' && ! grep -q -F -- 'CRITICAL' '$cd_council'"
check "severity: no skill uses the MEDIUM label" \
  bash -c "! grep -rqF -- 'MEDIUM' '$here/../../skills'"
# 6. The proof gate applies to council findings too.
check "proof: a council HIGH or MED blocks only with a probe, a failing test or a named call path" \
  grep -q -F -- 'A `HIGH` or `MED` blocks only with a probe, a failing test or a named call path' "$cd_council"
check "proof: a council finding without proof is a non-blocking question that keeps its suspected severity" \
  grep -q -F -- 'Without one it is a non-blocking question, `[Q, suspected HIGH|MED]`, which keeps its suspected severity and never blocks.' "$cd_council"
# 7. The brief carries the Defect classes line; full cycles return a cited class checklist.
check "classes: the council brief carries the Defect classes line with its source" \
  grep -q -F -- 'the line `Defect classes: <list> (source: <policy path@default-branch sha | default>)`' "$cd_council"
check "classes: every full council cycle returns a class checklist" \
  grep -q -F -- 'Each full cycle (the whole artifact, as cycle 1 always is) returns a class checklist' "$cd_council"
check "classes: a clean class without a citation is invalid (council)" \
  grep -q -F -- 'A `clean` without a citation is invalid.' "$cd_council"
check "classes: every blocking council finding names its class" \
  grep -q -F -- 'Every blocking finding names its class.' "$cd_council"
check "classes: the council class sweep uses the classes the blocking findings name" \
  grep -q -F -- 'The sweep uses the classes that the prior blocking findings name' "$cd_council"
check "classes: findings under other never match in the council trend stop" \
  grep -q -F -- 'Findings under `other` never match.' "$cd_council"
# 8. The council trend stop runs before every fix pass, independently of the cap.
check "trend: the council trend stop runs before every fix pass" \
  grep -q -F -- 'Trend stop, before every fix pass.' "$cd_council"
check "trend: the council trend stop runs independently of the cap" \
  grep -q -F -- 'This check runs independently of the cap (item 5)' "$cd_council"
check "trend: two cycles with intersecting blocking classes lead to HOLD" \
  grep -q -F -- 'When the two sets intersect in at least one class, launch no fix pass and set **HOLD**, whatever the cycle count is.' "$cd_council"
check "trend: the council escalation names the intersecting classes, both cycles and the finding IDs" \
  grep -q -F -- 'Escalate to the owner with the intersecting classes, both cycle numbers and the finding IDs in those classes.' "$cd_council"
check "trend: the council pair first exists from cycle 2" \
  grep -q -F -- 'The pair exists from cycle 2 on' "$cd_council"
# Follow-up: the side chat keeps each unacknowledged quote's source and re-sends it.
check "follow-up: an unacknowledged answer is stored with the owner's words, the quote's source and the record issue" \
  grep -q -F -- "stores the owner's exact words, the quote's source (the side-chat thread id and message position) and the record issue." "$cd_dc"
check "follow-up: an answer enters Unacked with its source before it relays" \
  grep -q -F -- 'their source, before it relays anything' "$cd_dc"
check "follow-up: a re-send keeps the E-id, the exact words and their source" \
  grep -q -F -- 'with its E-id, its exact words and their source' "$cd_dc"
check "follow-up: the Unacked line keeps the record issue and the quote's source" \
  grep -q -F -- "with the record issue and the quote's source for each" "$cd_dc"
check "follow-up: the durable Decision comment carries the E-id's exact words and their source" \
  grep -q -F -- 'and their source (the side-chat thread id and message position, or the comment URL)' "$cd_dc"

# ── Fix round 2 of #25: namespaced E-ids, judge row check, legacy lanes, bar change, trend release ──
cd_bs2=$here/../../skills/bootstrap-repo/SKILL.md
cd_orch2=$here/../../skills/bootstrap-repo/references/orchestration.template.md
cd_sr=$here/../../skills/orchestrate/references/shift-record.md
# 1. E-ids are namespaced per shift: E-<shift>-<n>, one chat per namespace, legacy E<n> stays valid.
check "ns: a new E-id is E-<shift>-<n>, where <shift> is the shift id (owner-decisions)" \
  grep -q -F -- 'allocates ids only in its own namespace: `E-<shift>-<n>`' "$cd_dec"
check "ns: <n> counts from 1 within the chat" \
  grep -q -F -- 'counts from 1 within that chat' "$cd_dec"
check "ns: two chats never share a namespace, so no cross-chat lock is needed" \
  grep -q -F -- 'Two chats never share a namespace, so two chats can never produce the same id and no cross-chat lock is needed.' "$cd_dec"
check "ns: requests within one chat are served one at a time (owner-decisions)" \
  grep -q -F -- 'Within one chat, requests are served one at a time.' "$cd_dec"
check "ns: bare E<n> ids from before the change are legacy ids, stay valid and are never newly assigned" \
  grep -q -F -- 'Bare `E<n>` ids assigned before this change are legacy ids. They stay valid and keep their meaning, and no new bare id is assigned.' "$cd_dec"
check "ns: the project ledger lists the ids of every namespace, legacy ids included" \
  grep -q -F -- 'lists the ids of every namespace, legacy ids included' "$cd_dec"
check "ns: the allocator counts only its own namespace; legacy ids and other namespaces do not count" \
  grep -q -F -- 'Legacy ids and other namespaces do not count.' "$cd_dec"
check "ns: the ledger line reserves E-<shift>-<n> with its shift id (owner-decisions step 3)" \
  grep -q -F -- 'Post one comment: `E-ledger | E-<shift>-<n> | shift <shift-id> | <ISO 8601 with offset>`.' "$cd_dec"
check "ns: the record key stays <shift-id>/<E-id>, so records from before the change still match" \
  grep -q -F -- 'The record key for a decision stays `<shift-id>/<E-id>`' "$cd_dec"
check "ns: decisions-chat questions use the namespaced id, unique across the project" \
  grep -q -F -- 'Each question has an id in this chat'"'"'s namespace, `E-<shift>-<n>`, unique across the project' "$cd_dc"
check "ns: the orchestrate question id is the namespaced E-<shift>-<n> (orchestrate 4a)" \
  grep -q -F -- 'Each question has an id in its shift'"'"'s namespace, `E-<shift>-<n>`' "$cd_skill"
check "ns: the handbook keys questions E-<shift>-<n> and keeps legacy ids valid" \
  grep -q -F -- 'questions keyed `E-<shift>-<n>` in the shift' "$cd_orch2"
check "ns: the old single-allocator wording is gone from every skill" \
  bash -c "! grep -rqF -- 'only allocator' '$here/../../skills' && ! grep -rqF -- 'one sequence for the whole project' '$here/../../skills' && ! grep -rqF -- 'highest \`E<n>\` seen' '$here/../../skills'"
# 2. Role binding: the judge reads its own row on entry and on every resume, and validates each seat.
check "judge: council-review reads its own Council judge row from origin/<default> before any launch" \
  grep -q -F -- 'the judge reads its own `Council judge` row from the `Role lanes` table in `docs/review-policy.md` on `origin/<default>`' "$cd_council"
check "judge: the row check runs on entry and on every resume, including a re-run after a blocked seat" \
  grep -q -F -- 'On entry and on every resume, including a re-run after a blocked seat' "$cd_council"
check "judge: a standalone council with no coordinator does the same read" \
  grep -q -F -- 'A standalone council with no coordinator does the same read.' "$cd_council"
check "judge: on a mismatch the judge launches no seat and asks for an E-id naming role, model, effort and scope" \
  grep -q -F -- 'On a mismatch the judge launches no seat. It asks the owner for an E-id that names the role, the model, the effort and the scope' "$cd_council"
check "judge: each seat is validated against its own row by the same trusted read before launch" \
  grep -q -F -- 'Each seat is validated against its own row by the same trusted read before its launch' "$cd_council"
check "judge: the top-tier seat is checked against the council seat row, the others against the reviewer rows" \
  grep -q -F -- 'the top-tier seat against the `Council seat, default` row, and every other seat against the reviewer rows' "$cd_council"
check "judge: a seat whose model or effort differs is not launched" \
  grep -q -F -- 'A seat whose model or effort differs is not launched' "$cd_council"
check "judge: the council record states the judge row check or the legacy marker" \
  grep -q -F -- 'The record also states the judge' "$cd_council"
check "judge: orchestrate says a council judge runs the same check on entry and every resume" \
  grep -q -F -- 'A council judge, standalone or not, runs the same check on entry and on every resume' "$cd_skill"
check "judge: the policy template binds the council judge to its row on entry and every resume" \
  grep -q -F -- 'The council judge, standalone or not, reads its own `Council judge` row the same way' "$cd_pol"
check "judge: the handbook says its Role lanes table binds the council judge too" \
  grep -q -F -- 'binds every role, the coordinator and the council judge included' "$cd_orch2"
# 3. A policy with no Role lanes table is legacy: lanes in effect, a marker in the record, no upgrade, one ask.
check "legacy: a missing table means the lanes in effect are used and the shift record says missing (legacy)" \
  grep -q -F -- 'records `Role lanes: missing (legacy)` in the shift record' "$cd_skill"
check "legacy: the coordinator does not upgrade any model or effort while the table is missing" \
  grep -q -F -- 'does not upgrade any model or effort' "$cd_skill"
check "legacy: the coordinator asks the owner once for an approved table, with a pre-filled proposal" \
  grep -q -F -- 'It asks the owner once, through the side chat, to approve a table, and offers a pre-filled proposal' "$cd_skill"
check "legacy: the proposal changes nothing until it is approved and merged on the default branch" \
  grep -q -F -- 'The proposal changes nothing until the owner approves it and it is merged on the default branch.' "$cd_skill"
check "legacy: the shift record validation allows the Role lanes line before any pending line" \
  grep -q -F -- 'Role lanes: missing (legacy)` (optional, at most once, before any pending line)' "$cd_sr"
check "legacy: the shift record copies the Role lanes line only while the table is missing" \
  grep -q -F -- 'drops it once an owner-approved table is merged there' "$cd_sr"
check "legacy: the startup writes the Role lanes marker into the record while the table is missing" \
  grep -q -F -- 'the record also carries `Role lanes: missing (legacy)` after them' "$cd_skill"
check "legacy: bootstrap has a migration note for an existing policy with no Role lanes table" \
  grep -q -F -- '**Migration (an existing policy with no `Role lanes` table):**' "$cd_bs2"
check "legacy: the bootstrap migration note upgrades nothing" \
  grep -q -F -- 'The proposal upgrades nothing.' "$cd_bs2"
check "legacy: the council record names the legacy marker when the table is missing" \
  grep -q -F -- 'or `Role lanes: missing (legacy)`' "$cd_council"
# 4. A bar change needs a fresh final APPROVE on the current exact tuple under the authorized bar.
check "bar: a bar change requires a fresh final APPROVE on the current exact tuple under the authorized bar" \
  grep -q -F -- 'A bar change requires a fresh final `APPROVE` on the current exact tuple under the authorized bar' "$cd_rf"
check "bar: publish-pr check 5 refuses an approval issued before a bar change" \
  grep -q -F -- 'an approval issued before the change does not count' "$cd_pub"
check "bar: publish-pr check 5 matches the approval's bar value and source to the bar resolved now" \
  grep -q -F -- 'Its `Severity bar:` line has the value and source that publish-pr resolves now' "$cd_pub"
check "bar: no skill, doc or site page says new tuple" \
  bash -c "! grep -rqF -- 'new tuple' '$here/../../skills' && ! grep -qF -- 'new tuple' '$here/../../docs/universal-blueprint.md' && ! grep -qF -- 'new tuple' '$here/../../site/index.html'"
# 5. A trend HOLD is released for exactly one fix pass by a recorded owner E-id; the cap still applies.
check "release: rebase-and-fix releases a trend HOLD for exactly one fix pass by a recorded owner E-id" \
  grep -q -F -- 'A recorded owner E-id that names this fix pass releases the HOLD for exactly that one pass.' "$cd_rf"
check "release: the released pass still answers to the cap and yields a new final verdict" \
  grep -q -F -- 'The cap still applies, and the pass' "$cd_rf"
check "release: the next trend check counts from the first final verdict posted after that pass" \
  grep -q -F -- 'The next trend check counts from the first final verdict posted after that pass' "$cd_rf"
check "release: orchestrate releases a trend HOLD for that one pass only, and the cap still applies" \
  grep -q -F -- 'A recorded owner E-id that names the fix pass releases that one pass only, and the cap still applies' "$cd_skill"
check "release: council-review releases a trend HOLD for exactly one fix pass by a recorded owner E-id" \
  grep -q -F -- 'A recorded owner E-id that names the fix pass releases the HOLD for exactly that one pass.' "$cd_council"
check "release: council-review keeps the cap and the verification cycle after a release" \
  grep -q -F -- 'The cap (item 5) and the verification cycle (item 4) still apply to it.' "$cd_council"
check "release: council-review counts the next trend check from the first cycle after that pass" \
  grep -q -F -- 'The next trend check counts from the first cycle after that pass.' "$cd_council"
# ── Soft handoff scope cut: the orchestrate references state the cut rules ──
# Scheduled tasks are recreated by the successor at takeover, read back, and only then the old
# one is deleted; a conflict is held for the owner. Drain children match their launch intents one
# to one by launch key; the recovery gate reads show coordinator.
ho=$here/../../skills/orchestrate
sr=$ho/references/shift-record.md
hf=$ho/references/handoff.md
rt=$ho/references/rotation.md
sk=$ho/SKILL.md
# lacks <regex> <file...>: true when no file matches the extended regex.
lacks() {
  local pat=$1
  shift
  ! grep -q -E -- "$pat" "$@"
}

check "cut: the takeover recreates the predecessor's scheduled tasks, then verifies and deletes" \
  grep -q -F 'Recreate, verify, then delete the scheduled tasks' "$sr"
check "cut: the successor recreates each task bound to its own thread with the same prompt and schedule" \
  grep -q -F 'Create a task bound to the successor'"'"'s own thread, with the same title, prompt and schedule.' "$sr"
check "cut: the readback must match title, prompt, schedule and the successor's thread" \
  grep -q -F 'it must show the same title, prompt and schedule, bound to the successor.' "$sr"
check "cut: the old task is deleted only after its readback passes" \
  grep -q -F 'Only after b passes, delete the old task.' "$sr"
check "cut: old and new scheduled tasks are matched by title, with no other identity" \
  grep -q -F 'Old and new tasks are matched by title, and no other identity is kept.' "$sr"
check "cut: a duplicate title, readback mismatch or failure holds the task" \
  grep -q -F 'A duplicate title (more than one task with that title in a listing), a readback mismatch or failure, or a create or delete failure holds that task.' "$sr"
check "cut: a conflict leaves the old task in place and is not retried" \
  grep -q -F 'The successor leaves the old task in place, does not retry it' "$sr"
check "cut: a held task line records both ids and the held state" \
  grep -q -F 'writes `task | <old-id> -> <new-id> | <title> | held`' "$sr"
check "cut: a recreated task line records the old id, the new id, the title and the state" \
  grep -q -F 'task | <old-id> -> <new-id> | <title> | recreated' "$sr"
check "cut: the side chat notice names each task line and asks the owner once about a held line" \
  grep -q -F 'ask the owner once about each `held` line' "$sr"
check "cut: the handoff reference recreates, verifies, deletes, and holds a conflict for the owner" \
  grep -q -F 'recreates each of the predecessor' "$hf"
check "cut: the handoff reference holds a conflict for the owner and leaves the old task" \
  grep -q -F 'A conflict holds that task for the owner, and the old task stays in place.' "$hf"
check "cut: the retire deletes no task held at takeover" \
  grep -q -F 'except the heartbeat and any task held at takeover' "$rt"
check "cut: the old list-for-owner and never-delete rules are gone" \
  lacks 'List each scheduled task bound to the predecessor|listed or deleted|ask the owner what to do with each|never creates, adopts, rebinds|Nothing is replaced or deleted automatically|task \| <task-id> \| <title> \| <bound thread> \| <listed' "$sr" "$hf" "$rt" "$sk"
check "cut: no replacement, source-task identity or pending state survives in the references" \
  lacks 'source-task|pending, created|replacement task|adopt it as the replacement|created \| <replacement' "$sr" "$hf" "$rt" "$sk"

check "drain: the launch key is the clientRequestId each launch call carried" \
  grep -q -F 'the `clientRequestId` each launch call carried' "$hf"
check "drain: a launching line carries its launch key before the task id is known" \
  grep -q -F 'child | none | <launch key> | <ticket> | <host>' "$sr"
check "drain: a launch key on two tasks, or no key in the listing, is reported, not guessed" \
  grep -q -F 'a listing that does not show launch keys, matches nothing' "$hf"
check "drain: a listed task no line matches is unmatched and not adopted" \
  grep -q -F 'It is not adopted.' "$hf"
check "drain: a live unmatched task keeps the drain open" \
  grep -q -F 'A live `unmatched` task keeps the drain open' "$hf"
check "drain: the complete condition counts unmatched lines as live" \
  grep -q -F '`launching`, `running`, `unmatched` or `done`' "$hf"
check "drain: no launch is matched to a task by its ticket" \
  lacks 'by its ticket|matched to a listed task by its ticket' "$hf" "$sr" "$sk"

check "recovery: the handoff roles read the exact entries from show coordinator" \
  grep -q -F 'Read the exact entries from `playbook-registry.sh show coordinator`' "$hf"
check "recovery: the handoff roles never decide from status" \
  grep -q -F 'Every role decision uses these entries, never `status`.' "$hf"
check "recovery: the unfinished-takeover gate reads this thread's exact entry from show coordinator" \
  grep -q -F 'this thread'"'"'s exact entry in `playbook-registry.sh show coordinator` is `active`' "$sk"
check "recovery: the unfinished-takeover gate has no task-line condition" \
  lacks 'any `task \|` line is' "$sk"

# ── Resumable handoff and unambiguous matching ──
# Every drain and takeover step is keyed, so a process that stops between any two steps resumes
# at the first step that is not done. Each owner question has a key and an Asked line. A task is
# matched only by its launch key or by its intent line, never by its title alone.
# before FILE FIRST SECOND: the first line holding FIRST comes before the first line holding SECOND.
before() {
  local a b
  a=$(grep -n -F -m1 -- "$2" "$1" | cut -d: -f1)
  b=$(grep -n -F -m1 -- "$3" "$1" | cut -d: -f1)
  [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]
}
readme=$here/../../README.md

check "resume: a task's key is its old id and its title" \
  grep -q -F -- 'The key of each task is its old id and its title.' "$sr"
check "resume: the intent line names the old id, a pending new id and the title" \
  grep -q -F -- 'task | <old-id> -> pending | <title> | recreating' "$sr"
check "resume: the intent line is written before the create" \
  awk '/A fresh key first writes its intent line/ { i = index($0, "A fresh key first writes its intent line"); j = index($0, "Create a task bound to the successor'"'"'s own thread"); if (i > 0 && j > i) { ok = 1 } } END { exit (ok ? 0 : 1) }' "$sr"
check "resume: an intent line is the durable proof that this run started the create" \
  grep -q -F -- 'it is the durable proof that this run started the create' "$sr"
check "resume: a create that never ran is run again" \
  grep -q -F -- 'the create never ran' "$sr"
check "resume: a create that ran but whose delete did not resumes at the delete" \
  grep -q -F -- 'the create ran and the delete did not. Run b, then c.' "$sr"
check "resume: a delete that ran writes the recreated line from the listing" \
  grep -q -F -- 'the delete ran. Write the `recreated` line' "$sr"
check "resume: a rerun skips only a key whose line is recreated or held" \
  grep -q -F -- 'A rerun of this check skips any task whose line is `recreated` or `held`' "$sr"
check "resume: the old and new pair of an interrupted run is not a duplicate-title hold" \
  grep -q -F -- 'The old and new pair under an intent line is the expected shape of an interrupted run' "$sr"
check "resume: a crash is no longer a duplicate-title hold on rerun" \
  lacks 'a crash between a and c shows as a duplicate title' "$sr"
check "resume: a held line names the successor-bound id, which retire then keeps" \
  grep -q -F -- 'The retire passes both ids to the registry as `--keep-task`, and the teardown never deletes them' "$sr"
check "resume: retire excludes both ids of an unresolved hold" \
  grep -q -F -- 'excluded by both of its ids, its old id and any new id' "$rt"
check "resume: retire reads the listing before it deletes" \
  before "$rt" "then the host's scheduled-task listing." 'Delete each listed task bound to this thread'
check "resume: a pending key is verified against the still-listed old task before it is persisted, and only a third same-title task holds it" \
  awk '/On a `pending` key the replacement is not yet on the line/ { i = index($0, "On a `pending` key"); p = index($0, "The expected old and new pair, the old task bound to the predecessor and the new task bound to the successor, is not a duplicate."); t = index($0, "Only a third task with that title, beyond that pair, is a duplicate, and it holds the key."); j = index($0, "Then update the key'"'"'s intent line"); if (i > 0 && p > i && t > p && j > t) { ok = 1 } } END { exit (ok ? 0 : 1) }' "$sr"
check "resume: the expected old and new pair of a pending key is not a duplicate" \
  grep -q -F -- 'The expected old and new pair, the old task bound to the predecessor and the new task bound to the successor, is not a duplicate.' "$sr"
check "resume: the pending path no longer calls any two same-title tasks a duplicate" \
  lacks 'Two tasks with that title are a duplicate' "$sr"
check "resume: a pending key has no id or fingerprint, so the old task is its only check" \
  grep -q -F -- 'A `pending` line has no id or fingerprint yet' "$sr"
check "resume: retire counts a task the listing no longer shows as deleted" \
  grep -q -F -- 'A task the listing no longer shows counts as deleted' "$rt"
check "resume: the heartbeat replacement is keyed by the template" \
  grep -q -F -- 'schedule the current one only when none is on the template, then delete each legacy one' "$hf"
check "resume: an active record with an open drain reruns Start steps 2 to 4" \
  grep -q -F -- 'If the registry still reads `active`, run Start steps 2 to 4 again.' "$hf"
check "resume: the successor launch key is derived from the marker (handoff)" \
  grep -q -F -- 'with the launch key `handoff-<marker>` as its `clientRequestId`' "$hf"
check "resume: the successor launch key is derived from the marker (orchestrate)" \
  grep -q -F -- 'with the launch key `handoff-<marker>` as its `clientRequestId`' "$sk"
check "resume: an open drain with no candidate reruns the launch with the same key" \
  grep -q -F -- 'If it reads `draining` and no candidate is bound, run Start step 4 again with the same launch key.' "$hf"
check "resume: a fenced cancel batch records its count before the registry call" \
  before "$hf" 'post one record with `Cancel: <marker> | <n>`' 'run `playbook-registry.sh drain <marker> --cancelled`'
check "resume: the fenced call moves the count from n to n+1 and nothing else" \
  grep -q -F -- 'moves the count from `n` to `n+1` and changes nothing else' "$hf"
check "resume: a cancel that fails never runs drain again" \
  grep -q -F -- 'It never runs drain again.' "$hf"
check "resume: the Cancel and Asked lines are copied with the ledger" \
  grep -q -F -- 'every `Holds`, `Lanes`, `Decisions`, `Cancel` and `Asked` line' "$sr"
check "resume: the Cancel line is in the validated record" \
  grep -q -F -- 'Cancel: <handoff-marker> | <cancel_count before the batch>' "$sr"

check "owner question: each kind of question has its own key" \
  bash -c "grep -q -F -- '\`H-<old-id>\`' '$sr' && grep -q -F -- '\`U-<task-id>\`' '$sr' && grep -q -F -- '\`L-<launch key>\`' '$sr'"
check "owner question: the Asked line is part of the validated record" \
  grep -q -F -- 'Asked: <question key> | <ISO 8601 with offset>' "$sr"
check "owner question: an unnotified question is asked again with the same key" \
  grep -q -F -- 'asks each unnotified question again with the same key' "$sr"
check "owner question: the hold and its notice are tracked apart" \
  grep -q -F -- 'so the line is the hold and `Asked:` is only the notice' "$sr"
check "owner question: an Asked record keeps Handoff and Shift ended" \
  grep -q -F -- 'copies `Handoff` and `Shift ended`' "$sr"
check "owner question: check 5 records Asked once the held notice is queued" \
  grep -q -F -- 'Record its `Asked:` line once the notice is queued.' "$sr"
check "owner question: every wake asks unnotified questions before it takes a branch" \
  grep -q -F -- 'first ask again each owner question in the newest record that has no `Asked:` line' "$sk"
check "owner question: a candidate never asks, because it is read-only" \
  grep -q -F -- 'A candidate asks nothing, because it is read-only.' "$sk"

check "match: the title is checked before any create" \
  grep -q -F -- 'Before any create, list the tasks with that title.' "$sr"
check "match: a successor task on a fresh run is a conflict, never adopted" \
  grep -q -F -- 'including a successor-bound task with that title and no intent line (a fresh run did not create it): conflict.' "$sr"
check "match: a conflict names the successor-bound id, so retire keeps it" \
  grep -q -F -- 'is the id of the successor-bound task with that title if the listing shows one' "$sr"
check "match: drain settles matched children only" \
  grep -q -F -- '**Matched tasks only.**' "$hf"
check "match: an unmatched task is never settled or cancelled" \
  grep -q -F -- 'Never settle or cancel an unmatched task.' "$hf"
check "match: a terminal unmatched task is reported, not adopted, and stops blocking" \
  grep -q -F -- 'set its line to `reported`, which is finished and no longer blocks step d' "$hf"
check "match: an unmatched line counts only while its task is live" \
  grep -q -F -- 'An `unmatched` line counts only while its task is live.' "$hf"
check "match: a reported line is finished" \
  grep -q -F -- 'A line in `closed`, `cancelled` or `reported` is finished.' "$sr"

check "notice: a drain blocker is asked by a Notice comment on the shift issue" \
  grep -q -F -- 'ask the owner with a `Notice |` comment on `<shift-issue>`' "$hf"
check "notice: a draining coordinator names the question in its wakeup report" \
  grep -q -F -- 'it posts a `Notice |` comment on `<shift-issue>` and names the question in its wakeup report' "$sr"
check "notice: the reason is the draining guard's refusal of side-chat sends" \
  grep -q -F -- 'A draining coordinator cannot send to the side chat (the draining guard refuses it)' "$sr"
check "notice: no handoff text sends a blocker to the side chat" \
  lacks 'report it to the owner in the side chat|name it to the owner in the side chat|name the task and its title in the side chat' "$hf" "$sr"
check "fix dispatch: the trend stop is checked before a fix launch, next to the round cap" \
  grep -q -F -- 'check the round cap **before** launching, and the trend stop as well' "$sk"
check "readme: a slice-retirement teardown deletes every listed bound task but the heartbeat and the kept tasks, heartbeat last" \
  grep -q -F -- 'at a slice-retirement teardown, every listed task bound to the thread except the heartbeat and the `kept_tasks` of the registry entry, then the heartbeat last' "$readme"
check "readme: the retire row documents --keep-task and the retired_by marker" \
  grep -q -F -- '`coordinator retire <own-thread-id> [--keep-task <task-id>]...' "$readme"
check "readme: the old mapping that deleted held tasks at retire is gone" \
  lacks 'the heartbeat and held tasks at retire' "$readme"

# The guard permits each call the handoff text makes while draining: the Notice comment, the
# registry reads and drain, and the successor launch that carries its marker key. A side-chat send is refused.
expect_allow "handoff: a draining coordinator may post its Notice comment on the shift issue" "$COORD" \
  "$(bash_call 'gh issue comment 10 -R github.com/o/r --body "Notice | U-task-1 needs an owner decision"')" "${drain_env[@]}"
expect_allow "handoff: a draining coordinator may read its own registry entry" "$COORD" \
  "$(bash_call 'playbook-registry.sh show coordinator')" "${drain_env[@]}"
expect_allow "handoff: a draining coordinator may run the fenced drain" "$COORD" \
  "$(bash_call 'playbook-registry.sh drain HANDOFF-42 --cancelled')" "${drain_env[@]}"
expect_allow "handoff: a successor launch keyed by the marker passes while draining" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_launch '{"clientRequestId":"handoff-HANDOFF-42","prompt":"Handoff HANDOFF-42"}')" "${drain_env[@]}"
expect_deny "handoff: a draining coordinator may not send a notice to the side chat" "$COORD" \
  "$(tool_call mcp__t3-code__t3_thread_send '{"threadId":"side-chat-1","message":"U-task-1"}')" "${drain_env[@]}"

# ── PR #10 class fix: fail closed on retire, route a drain to the handoff gate, mark takeovers complete ──
# Finding 1: the retire plans its deletes; the teardown deletes them only after the registry accepts the retire.
check "pr10 f1: the retire step plans and deletes nothing" \
  grep -q -F -- 'a. **Plan, delete nothing.**' "$rt"
check "pr10 f1: the plan is one planned line per remaining task" \
  grep -q -F -- '| <bound thread> | planned` line for each remaining task' "$rt"
check "pr10 f1: nothing is deleted until the registry accepts the retire" \
  grep -q -F -- 'Nothing is deleted until the registry accepts the retire.' "$rt"
check "pr10 f1: the refused-retire text no longer says deleted tasks stay deleted" \
  lacks 'Deleted tasks stay deleted' "$rt"
check "pr10 f1: no deleted task line is written at retire" \
  lacks '[|] deleted`' "$rt" "$sr"
check "pr10 f1: the planned line is written only in the final record" \
  grep -q -F -- 'a retire plan line, written only in the final record' "$sr"
check "pr10 f1: the teardown reads the registry entry and the listing, never the record" \
  grep -q -F -- 'It makes no registry write and reads no shift record.' "$rt"
check "pr10 f1: an entry with no retirement kind keeps every task and reports it" \
  grep -q -F -- 'teardown incomplete: retirement kind unknown' "$rt"
check "pr10 f1: the teardown no longer depends on the planned lines of the record" \
  lacks 'teardown incomplete: the planned tasks in the final shift record need the operator|then delete each remaining task of the planned lines' "$rt"
check "pr10 f1: the heartbeat is deleted after the slice-retirement deletes" \
  before "$rt" 'except the heartbeat and every id in the entry' '   d. Delete the heartbeat, last:'
check "pr10 f1: a refused retire from the complete-slice branch continues at Each pass, step 5" \
  grep -q -F -- 'invoked from the complete-slice branch (step 4), the pass continues at "Each pass", step 5.' "$rt"
check "pr10 f1: a retire invoked from the shift-end step returns STOP" \
  grep -q -F -- 'A retire invoked from step 3 (`Shift ended`) returns `STOP`' "$rt"
check "pr10 f1: a refused retire leaves every scheduled task in place" \
  grep -q -F -- 'so the refusal leaves every scheduled task in place' "$rt"
expect_allow "pr10 f1: a retired coordinator may list its scheduled tasks at teardown" "$COORD" \
  "$(tool_call mcp__t3-code__list_scheduled_tasks '{}')" "${rend_env[@]}"
expect_deny "pr10 f1: a retired coordinator may not read the shift record, so a resumed teardown reads the registry and the listing" "$COORD" \
  "$(bash_call 'gh issue view 7 --json comments')" "${rend_env[@]}"
# Finding 2: an open handoff returns HANDOFF before any completeness read, retire or renewal.
check "pr10 f2: HANDOFF is a defined result that runs the gate alone" \
  grep -q -F -- '- `HANDOFF`: the handoff gate runs and nothing else.' "$rt"
check "pr10 f2: an open handoff returns HANDOFF before any completeness read, retire or renewal" \
  grep -q -F -- 'return `HANDOFF` now, so no completeness read, retire or renewal runs in this pass' "$rt"
check "pr10 f2: the open-handoff conditions are the Handoff line, the draining or candidate state, and the takeover" \
  grep -q -F -- 'the newest record has a `Handoff` line; the registry state from step 1 is `draining` or `candidate`' "$rt"
check "pr10 f2: a stuck renewal starts the fenced handoff and sends no second packet" \
  grep -q -F -- 'and no second packet is sent' "$rt"
check "pr10 f2: PROCEED requires that no handoff is open" \
  grep -q -F -- 'no handoff is open (step 3)' "$rt"
check "pr10 f2: the rotation never resends a packet while a handoff is open" \
  grep -q -F -- 'Step 3 has already returned for an open handoff, so none is open here.' "$rt"
check "pr10 f2: the wakeup pass runs the gate alone on HANDOFF" \
  grep -q -F -- 'On `HANDOFF`, run step 2 and stop the turn after it.' "$skill"
check "pr10 f2: the heartbeat runs step 3 alone on HANDOFF" \
  grep -q -F -- 'On `HANDOFF`, run step 3 only, then stop the turn.' "$hb"
check "pr10 f2: the stuck-renewal fallback no longer uses the old STOP route" \
  lacks 'use the fenced rotation' "$rt"
# Finding 3: a takeover is complete only after its Takeover complete line, which is written last.
check "pr10 f3: an unfinished takeover includes a record with no Takeover complete line" \
  grep -q -F -- 'the newest record either does not name this thread as Active coordinator or has no `Takeover complete: <this thread id> <ISO 8601 with offset>` line' "$skill"
check "pr10 f3: a heartbeat or a watch alone no longer finishes the takeover condition" \
  lacks 'no heartbeat is bound to this thread' "$skill"
check "pr10 f3: the successor's last check writes the Takeover complete line" \
  grep -q -F -- '6. **Takeover complete.** Last, after check 5' "$sr"
check "pr10 f3: the Takeover complete line is in the validated record" \
  grep -q -F -- 'at most one `Takeover complete: <thread-id> <ISO 8601 with offset>` line may follow' "$sr"
check "pr10 f3: every later record copies the Takeover complete line" \
  grep -q -F -- 'the `Handoff` and `Takeover complete` lines' "$sr"
check "pr10 f3: the handoff takeover writes the marker last, then runs the normal startup" \
  grep -q -F -- 'and its last check writes `Takeover complete: <this thread id> <time>`. Only then does it run the normal startup' "$hf"
check "pr10 f3: the rotation's unfinished-takeover test reads the marker too" \
  grep -q -F -- 'has no `Takeover complete: <this thread id> <ISO 8601 with offset>` line' "$rt"
# Finding 4: a recreate persists the verified replacement and its fingerprint before the old task is deleted.
check "pr10 f4: the fingerprint is the SHA-256 of the old prompt, a newline and its schedule" \
  grep -q -F -- 'The fingerprint is `sha256:` followed by the SHA-256 of the old task'"'"'s prompt, a newline and its schedule' "$sr"
check "pr10 f4: the verified line is posted before the old task is deleted" \
  before "$sr" 'update the key'"'"'s intent line to' 'Only after b passes, delete the old task.'
check "pr10 f4: a resume checks the new task against the fingerprint on its line" \
  grep -q -F -- 'Check the new task against the fingerprint on its line, then run c.' "$sr"
check "pr10 f4: a verified line with only the new task is recreated once its fingerprint matches" \
  grep -q -F -- 'once its readback matches the fingerprint on its line' "$sr"
check "pr10 f4: a verified fingerprint that does not match is a conflict" \
  grep -q -F -- 'A `verified` line whose fingerprint does not match the new task is a conflict as well.' "$sr"
check "pr10 f4: a pending line with the new task and no old one is a conflict, with no fingerprint to compare" \
  grep -q -F -- 'A `pending` line with the new task and no old one is a conflict too.' "$sr"
check "pr10 f4: a rerun after the delete can still check the new task" \
  grep -q -F -- 'so a rerun after this delete can still check the new task.' "$sr"
check "pr10 f4: the verified line is a listed task state" \
  grep -q -F -- 'verified <fingerprint>`: the verified replacement' "$sr"
# Finding 5: the heartbeat template is v3, requires the gate step name, and a v2 prompt is stale.
check "pr10 f5: the template's version line is Template version: 3" \
  grep -q -x -F -- 'Template version: 3' "$hb"
check "pr10 f5: no reference to Template version: 2 is left in the changed files" \
  lacks 'Template version: 2' "$hb" "$skill" "$rt" "$hbref" "$sr"
check "pr10 f5: the gate requires the Shift-end and handoff gate step name" \
  grep -q -F -- 'the step names "Stale check and shift record", "Rotation first", "Shift-end and handoff gate" and "Wakeup pass"' "$hb"
check "pr10 f5: the wakeup gate requires the v3 skeleton and the same four step names" \
  grep -q -F -- 'the exact line `Template version: 3` and the step names of the v3 skeleton' "$skill"
check "pr10 f5: a v2 prompt is stale and is deleted and recreated under Migration" \
  grep -q -F -- 'That includes every v2 prompt, which is stale now.' "$skill"
check "pr10 f5: the migration names a v2 prompt as a legacy heartbeat" \
  grep -q -F -- 'or a v2 prompt) runs without the current gate' "$hbref"
# Finding 6: the cross-references name the step they mean after the renumbering.
check "pr10 f6: the refused retire from the complete-slice branch names the branch and continues at step 5" \
  grep -q -F -- 'When this retire was invoked from the complete-slice branch (step 4), the pass continues at "Each pass", step 5.' "$rt"
check "pr10 f6: the dangling 'its step 4' continuation is gone" \
  bash -c "! grep -q -F -- 'This pass then continues (its step 4)' '$rt'"
check "pr10 f6: the owner-question reference names the Successor checks section" \
  grep -q -F -- 'check 2 and check 5 of "Successor checks after takeover", below' "$sr"
check "pr10 f6: the dangling 'check 2 and check 5 above' reference is gone" \
  lacks 'check 2 and check 5 above' "$sr"
check "pr10 f6: the fenced handoff in the stuck fallback names its section and step" \
  grep -q -F -- '`SKILL.md` section 5, Handoff, step 1' "$rt"

# ── PR #10 round 2: marker bound to its thread, self-teardown after a handoff, v3 migration ──
# Registry: a retire records retired_by and the held ids it must keep; a takeover and an abort
# record their own kind, so the teardown can tell the retirements apart without the record.
kt=$tmp/keep-task.json
cat >"$kt" <<'JSON'
{ "K-1": { "state": "active", "draining": false, "generation": 1, "started_at": "2020-01-01T00:00:00Z", "cancel_count": 0, "slice": "wave-k" },
  "K-2": { "state": "active", "draining": false, "generation": 1, "started_at": "2020-01-01T00:00:00Z", "cancel_count": 0, "slice": "wave-k2" } }
JSON
kw=$tmp/keep-workers.json
kr=$tmp/keep-reviews.json
echo '{}' >"$kw"
echo '{}' >"$kr"
refuses "round2 retire: --keep-task without a task id is refused" \
  retire_as "$kt" "$kw" "$kr" K-1 coordinator retire K-1 --keep-task --confirm-no-children --confirm-no-publishes
refuses "round2 retire: a kept id with a space is refused" \
  retire_as "$kt" "$kw" "$kr" K-1 coordinator retire K-1 --keep-task "task 1" --confirm-no-children --confirm-no-publishes
check "round2 retire: two --keep-task ids are stored as kept_tasks" \
  retire_as "$kt" "$kw" "$kr" K-1 coordinator retire K-1 --keep-task task-held-2 --keep-task task-held-1 --confirm-no-children --confirm-no-publishes
check "round2 retire: the entry records retired_by retire and the kept ids, sorted" \
  jq -e '.["K-1"].state == "retired" and .["K-1"].retired_by == "retire" and .["K-1"].kept_tasks == ["task-held-1","task-held-2"]' "$kt"
check "round2 retire: a retire with no kept id stores an empty kept_tasks" \
  retire_as "$kt" "$kw" "$kr" K-2 coordinator retire K-2 --confirm-no-children --confirm-no-publishes
check "round2 retire: the empty list is recorded with retired_by retire" \
  jq -e '.["K-2"].retired_by == "retire" and .["K-2"].kept_tasks == []' "$kt"
# A legacy entry (retired before retired_by existed) stays without retired_by: a retire on it is a
# no-op, so the teardown reads its kind as unknown rather than inferring one from successor.
lg=$tmp/legacy-coord.json
cat >"$lg" <<'JSON'
{ "L-1": { "state": "retired", "draining": true, "generation": 1, "started_at": "2020-01-01T00:00:00Z", "cancel_count": 0, "successor": "C" } }
JSON
check "legacy: a retire on a legacy retired entry is accepted as a no-op" \
  retire_as "$lg" "$kw" "$kr" L-1 coordinator retire L-1 --confirm-no-children --confirm-no-publishes
check "legacy: the entry keeps its successor and gains no retired_by" \
  jq -e '.["L-1"].successor == "C" and (.["L-1"] | has("retired_by") | not)' "$lg"
check "round2 takeover: the predecessor records retired_by takeover" \
  jq -e '.P.retired_by == "takeover" and .P.successor == "C"' "$flow"
check "round2 abort: the bound candidate records retired_by abort" \
  jq -e '.R.retired_by == "abort" and .R.state == "retired"' "$ab"
expect_allow "round2 retire guard: an active coordinator may retire with kept task ids" "$COORD" \
  "$(bash_call 'playbook-registry.sh coordinator retire T-1 --keep-task task-held-1 --confirm-no-children --confirm-no-publishes')" \
  "${rg_t1[@]}"
# Finding 1: the takeover record never carries a Takeover complete line, and the line names its thread.
check "round2 f1: the takeover record never carries a Takeover complete line" \
  grep -q -F -- 'This record never carries a `Takeover complete` line' "$sr"
check "round2 f1: a Takeover complete line that names another thread makes the record invalid" \
  grep -q -F -- 'a line that names another thread makes the record invalid' "$sr"
check "round2 f1: the successor's last check writes the marker with its own thread id" \
  grep -q -F -- 'adds `Takeover complete: <this thread id> <ISO 8601 with offset>`' "$sr"
check "round2 f1: a repair that names another Active coordinator drops the marker" \
  grep -q -F -- 'A repair that names another Active coordinator also removes any `Takeover complete` line' "$sr"
check "round2 f1: a marker naming a predecessor never finishes this thread's takeover" \
  grep -q -F -- "a marker that names a predecessor never finishes this thread's takeover" "$sk"
check "round2 f1: no bare Takeover complete marker without a thread id is left" \
  lacks 'Takeover complete:`' "$sr" "$hf" "$rt" "$sk"
# Finding 3: recovery visits every unfinished ledger key, so a key whose old task is already gone resumes.
check "round2 f3: recovery visits the listed tasks and every unfinished ledger key" \
  grep -q -F -- 'The keys a run visits are the union of two sets' "$sr"
check "round2 f3: an interrupted delete is found through its verified line" \
  grep -q -F -- 'stopped before its `recreated` line no longer lists that task' "$sr"
check "round2 f3: a verified key whose replacement is not listed is a conflict" \
  grep -q -F -- 'and the recorded `<new-id>` is not listed, with or without the old task: conflict.' "$sr"
check "round2 f3: a pending key whose old task is gone is a conflict, never a create" \
  grep -q -F -- 'and the old task is not listed: conflict.' "$sr"
check "round2 f3: the replacement is checked for id, binding, title and fingerprint" \
  grep -q -F -- 'covers its `<new-id>` from the line, its binding to the successor, its title, and the fingerprint on the line' "$sr"
# Finding 2: the teardown reads retired_by and kept_tasks, deletes by kind, and never needs the record.
check "round2 f2: the kind of retirement is read from retired_by" \
  grep -q -F -- "The entry's \`retired_by\` gives the kind of retirement" "$rt"
check "round2 f2: a takeover is a takeover retirement that deletes nothing" \
  grep -q -F -- '`takeover` is a **takeover retirement**' "$rt"
check "round2 f2: an aborted candidate is not a takeover retirement and moved no task" \
  grep -q -F -- '`abort` is an **aborted candidate**. It never took over, so no successor check ran for it and it moved no scheduled task' "$rt"
check "round2 f2: the abort wording no longer says the candidate moved this thread's tasks" \
  lacks "aborted handoff's candidate, has already moved" "$rt"
check "round2 f2: a takeover retirement reports leftover tasks and deletes none" \
  grep -q -F -- 'Delete nothing here. Report each task still bound to this thread as `leftover`' "$rt"
check "round2 f2: retire is a slice retirement that deletes by listing and kept ids" \
  grep -q -F -- '`retire` is a **slice retirement**' "$rt"
check "round2 f2: a slice teardown keeps every kept task" \
  grep -q -F -- "except the heartbeat and every id in the entry's \`kept_tasks\`" "$rt"
check "round2 f2: an unregistered thread takes its kept ids from its final record" \
  grep -q -F -- "its \`kept_tasks\` are the held ids of its final record in this run's context" "$rt"
check "round2 f2: an ambiguous listed task is kept and reported" \
  grep -q -F -- 'A listed task with no readable id or binding is ambiguous: keep it and report it.' "$rt"
check "round2 f2: a retire with neither retired_by nor successor is unknown, so nothing is deleted" \
  grep -q -F -- 'An entry with neither `retired_by` nor `successor` was retired before that field existed' "$rt"
check "legacy: an entry with successor but no retired_by is unknown, and the teardown keeps every task" \
  grep -q -F -- 'including a legacy entry such as `{"state":"retired","successor":"C"}`: its `successor` does not name the kind' "$rt"
check "legacy: any missing or unrecognized retired_by is unknown, not only a missing one" \
  grep -q -F -- 'is missing or is not `retire`, `takeover` or `abort`' "$rt"
check "legacy: an unknown kind keeps the heartbeat and stops before step d" \
  grep -q -F -- 'For any unknown kind, delete nothing, keep every task including the heartbeat, report `teardown incomplete: retirement kind unknown`, and stop before step d.' "$rt"
check "kept heartbeat: a kept heartbeat is not deleted and is reported as intentionally kept" \
  grep -q -F -- 'A kept heartbeat is not deleted, and the report says it is intentionally kept.' "$rt"
check "kept heartbeat: the heartbeat delete skips the kept ids of step c" \
  grep -q -F -- 'unless its id is one of the kept ids named in step c' "$rt"
check "round2 f2: the retire passes the held ids as --keep-task" \
  grep -q -F -- '--keep-task <id> ... --confirm-no-children --confirm-no-publishes' "$rt"
check "round2 f2: the teardown makes no registry write and reads no shift record" \
  grep -q -F -- 'It makes no registry write and reads no shift record.' "$rt"
check "round2 f2: the final delta is reported in the reply, since a retired shell cannot post it" \
  grep -q -F -- "Give the final delta report in this turn's reply. A retired shell cannot post it." "$rt"
check "round2 f2: the README teardown row names the takeover case too" \
  grep -q -F -- 'a takeover-retirement teardown deletes only the heartbeat' "$readme"
# Finding 4: the migration installs v3 with the gate step, and the rollout names v3.
check "round2 f4: the migration schedules the heartbeat from the v3 template" \
  grep -q -F -- '3. The operator schedules a new heartbeat from the v3 template' "$hbref"
check "round2 f4: the migrated prompt must carry the Shift-end and handoff gate step" \
  grep -q -F -- 'A prompt without the "Shift-end and handoff gate" step is not v3' "$hbref"
check "round2 f4: the wakeup rollout names v3" \
  grep -q -F -- 'removes every legacy schedule before v3 is adopted' "$skill"
check "round2 f4: no migration or rollout text installs or adopts v2" \
  lacks 'from the v2 template|before v2 is adopted' "$hbref" "$skill" "$rt"
# Abort: the abort record drops a pending renewal too, so the 60-minute fallback cannot reopen the handoff.
check "round2 abort: the abort record drops any Rotation pending line" \
  grep -q -F -- 'Post the record without the `Handoff` line and without any `Rotation pending` line' "$hf"
check "round2 abort: the record rules list the abort record's removals" \
  grep -q -F -- 'An **abort record** (`handoff.md`, Abort, step 3) removes the `Handoff` line and any `Rotation pending` line' "$sr"

# ── Fix round of #26: shift tokens, seat self-check, carry-forward after a bar change, dedup ──
# Text-match cases for the four gaps that #25's review left open. Each phrase is the exact wording
# of its rule, so a rule that is reworded fails here until its case is updated on purpose.
cd_blueprint=$here/../../docs/universal-blueprint.md
# 1. Shift id: a short token derived from the Generation 1 thread id, never the start time.
check "s26: the shift id is 12 lowercase hex characters derived from the thread id with sha256sum" \
  grep -q -F -- 'the first 12 lowercase hex characters of the SHA-256 of that thread id' "$cd_sr"
check "s26: the derivation command is sha256sum cut to 12 characters" \
  grep -q -F -- 'sha256sum | cut -c1-12' "$cd_sr"
check "s26: the start time is Generation started, not part of the shift id" \
  grep -q -F -- 'The start time is not in the id. It is `Generation started`' "$cd_sr"
check "s26: two shifts that start at the same moment get different tokens" \
  grep -q -F -- 'two shifts that start at the same moment get different tokens' "$cd_sr"
check "s26: the shift id is no longer the written timestamp of the first record" \
  lacks 'The \*\*shift id\*\* is the `written` timestamp' "$cd_sr"
check "s26: a reader validates the shift id by its form, with the legacy timestamp id still valid" \
  grep -q -F -- 'A reader validates the shift id by its form: 12 lowercase hex characters, or a legacy id' "$cd_sr"
check "s26: a legacy id is the written timestamp of a shift started before the change, unchanged" \
  grep -q -F -- 'a legacy id, which is the `written` timestamp of a shift started before this change and stays valid unchanged' "$cd_sr"
check "s26: the validation rule for the shift id names the two valid forms" \
  grep -q -F -- 'the shift id is either 12 lowercase hex characters or a legacy timestamp' "$cd_sr"
check "s26: the startup writes the token into the Shift line, not the record time" \
  grep -q -F -- 'Shift: <shift id: 12 lowercase hex characters derived from this thread' "$cd_skill"
check "s26: the startup no longer sets the shift id to the Generation 1 record time" \
  lacks 'written time on Generation 1' "$cd_skill"
check "s26: Generation started is the record time, not a copy of the shift id" \
  bash -c "grep -q -F -- 'Generation started: <this record' '$cd_skill' && ! grep -q -F -- 'the same as the shift id' '$cd_skill'"
check "s26: the owner-decision example id carries the token, not a timestamp" \
  bash -c "grep -q -F -- 'Example: \`E-3f9a0c71b2e4-3\`' '$cd_dec' && ! grep -q -E -- 'E-2026-11-29T14' '$cd_dec'"
# 2. Seat self-check: a council seat repeats its own role-lane read on entry and on every resume.
check "seat26: a council seat repeats its own row check on entry and on every resume" \
  grep -q -F -- '**Seat self-check.** Each seat repeats that read itself on entry and on every resume' "$cd_council"
check "seat26: a seat that mismatches returns BLOCKED and reviews nothing" \
  grep -q -F -- 'returns `BLOCKED <seat>: lane mismatch` and reviews nothing' "$cd_council"
check "seat26: a seat never relies on the judge's launch check" \
  grep -q -F -- 'so a seat never relies on it' "$cd_council"
check "seat26: the judge's brief names the seat's row and the model and effort it was launched with" \
  grep -q -F -- 'the seat'"'"'s row name' "$cd_council"
check "seat26: the orchestrate launch rule names the seat and fixer self-checks" \
  grep -q -F -- 'a council seat (`council-review`, section 1, item 0) and a fixer (`rebase-and-fix`, section 1, item 5) repeat the read themselves on entry and on every resume' "$cd_skill"
check "seat26: a fixer repeats the Implementer row check on entry and on every resume (rebase-and-fix)" \
  bash -c "grep -q -F -- '**Role check, on entry and on every resume.**' '$cd_rf' && grep -q -F -- 'report \`BLOCKED fixer: lane mismatch\`' '$cd_rf'"
check "seat26: the reviewer does not self-validate its policy line; the publisher does (blind-review)" \
  grep -q -F -- 'The reviewer cannot re-read the policy from its snapshot, so it does not validate this line itself' "$cd_bb"
check "seat26: the policy template says each seat repeats its own row check" \
  grep -q -F -- 'Each seat repeats its own row check on entry and on every resume' "$cd_pol"
# 3. Content rule (date-free carry-forward): one rule, stated verbatim in five places, with no commit date or createdAt in it.
cr_rule='Carry-forward is allowed only if the `Severity bar` line of the review policy is identical in the source tuple'"'"'s base, the target tuple'"'"'s base and the current default branch, and the source verdict'"'"'s `Severity bar` line names that same bar. Otherwise the target tuple needs a fresh review. If any of these reads fails, refuse carry-forward.'
# count_in <text> <file> <n>: true when the text occurs at least n times in the file.
count_in() { [ "$(grep -cF -- "$1" "$2")" -ge "$3" ]; }
# all_in <text> <file...>: true when every file contains the text.
all_in() {
  local text=$1 f
  shift
  for f in "$@"; do
    grep -q -F -- "$text" "$f" || return 1
  done
}
check "carry26: rebase-and-fix routes a failed content rule to a fresh full review" \
  grep -q -F -- '**the content rule fails** (`publish-pr` section 3A, check 5)' "$cd_rf"
check "carry26: rebase-and-fix says a carry-forward is never a substitute for the bar-change approval" \
  grep -q -F -- 'A carry-forward is never a substitute for that approval.' "$cd_rf"
check "carry26: publish-pr item 7 requires a carry-forward to pass the content rule of check 5" \
  grep -q -F -- 'and passes the content rule of section 3A, check 5.' "$cd_pub"
check "carry26: publish-pr check 5 matches the bar value and source resolved now" \
  grep -q -F -- 'Its `Severity bar:` line has the value and source that publish-pr resolves now' "$cd_pub"
check "carry27: the status-neutral readback covers a CARRY_FORWARD verdict" \
  grep -q -F -- 'A `CARRY_FORWARD` verdict is read back the same way, and its `Verdict:` line must equal `CARRY_FORWARD`' "$cd_skill"
check "carry27: the CARRY_FORWARD readback checks identity, trusted author, tuple and status, not the content rule" \
  grep -q -F -- 'the readback checks identity, trusted author, the exact tuple and the posted status only' "$cd_skill"
check "carry27: the CARRY_FORWARD readback leaves the content rule and source approval to publish-pr" \
  grep -q -F -- 'Its content rule and source approval stay with `publish-pr` section 3A' "$cd_skill"
check "carry27: the carry-forward teardown follows its readback" \
  grep -q -F -- 'After the readback, remove that entry with `playbook-registry.sh review remove carry-pr-<n>`' "$cd_skill"
check "carry26: the content rule reads no commit date, committer date or PR createdAt" \
  lacks 'committer date|dated after|as an instant|creation time of the source' "$cd_pub" "$cd_rf" "$cd_bb" "$cd_blueprint" "$cd_skill"
check "carry26: publish-pr's carry-forward validation applies the content rule of check 5" \
  grep -q -F -- 'The content rule of check 5 decides the carry-forward' "$cd_pub"
check "carry26: blind-review posts a carry-forward record only when the content rule holds" \
  grep -q -F -- 'and only when the content rule holds.' "$cd_bb"
check "carry26: orchestrate never routes a refused carry-forward as MECHANICAL_CARRY_FORWARD" \
  grep -q -F -- 'When the content rule of `publish-pr` section 3A, check 5 refuses the carry-forward, the outcome is never `MECHANICAL_CARRY_FORWARD`' "$cd_skill"
check "carry26: the blueprint classifier requires a full review when the content rule refuses" \
  grep -q -F -- 'or the content rule refuses it, it requires a full review.' "$cd_blueprint"
# 4. Dedup: the coordinator applies the publisher's bar and timing checks before it reuses an APPROVE.
check "dedup26: the coordinator reuses an APPROVE only after publish-pr checks 1 to 7 against the bar now" \
  grep -q -F -- 'must also pass `publish-pr` section 3A checks 1 to 7 against the bar the publisher resolves now' "$cd_skill"
check "dedup26: the reused APPROVE must name the bar's value and source (check 5)" \
  grep -q -F -- 'its `Severity bar:` value and source equal that bar (check 5)' "$cd_skill"
check "dedup26: an APPROVE issued under an older bar is never reused" \
  grep -q -F -- 'An APPROVE issued under an older bar is never reused' "$cd_skill"
check "dedup26: the replacement is checked by the same bar test after posting" \
  grep -q -F -- 'by the same bar test' "$cd_skill"
check "dedup26: the bar and timing test runs before any reuse, not only the tuple and verdict lines" \
  grep -q -F -- 'Before any reuse it must also pass' "$cd_skill"

# ── Fix round of #30: one bar-change predicate, fresh lane reads, tokenized shift start ──
# Text-match cases for the five blind-review findings on #30. Each phrase is the exact wording of its rule.
# 1. The content rule, stated verbatim in publish-pr check 5 and its carry-forward validation, rebase-and-fix section 4, blind-review and the blueprint.
check "bar30: publish-pr states the content rule verbatim in check 5 and in the carry-forward validation" count_in "$cr_rule" "$cd_pub" 2
check "bar30: rebase-and-fix section 4 states the content rule verbatim" grep -q -F -- "$cr_rule" "$cd_rf"
check "bar30: blind-review states the content rule verbatim" grep -q -F -- "$cr_rule" "$cd_bb"
check "bar30: the blueprint states the content rule verbatim" grep -q -F -- "$cr_rule" "$cd_blueprint"
check "bar30: publish-pr names the content rule as date-free" \
  grep -q -F -- 'the **content rule**, which is date-free' "$cd_pub"
# The sequence, pinned as the classifier's three cases: a bar that changes between the two bases is refused, the same bar at every read is allowed, a failed read is refused.
check "bar30: sequence, a bar that changes between the source base and the new base is refused" \
  grep -q -F -- '(a) the line reads `HIGH` at `old_base_oid` and `MED` at `new_base_oid`' "$cd_rf"
check "bar30: sequence, the same bar at all three reads, naming that bar, is allowed" \
  grep -q -F -- '(b) the same line at all three reads, and the source verdict names that bar: the carry-forward is allowed' "$cd_rf"
check "bar30: sequence, a failed read is refused" \
  grep -q -F -- '(c) the read of `old_base_oid` fails: the carry-forward is refused' "$cd_rf"
check "bar30: a refused content rule ends in FULL_HEAD_RE_REVIEW although the approval on the source tuple is current" \
  grep -q -F -- 'the outcome is `FULL_HEAD_RE_REVIEW`, although the approval on the source tuple is current' "$cd_rf"
# 2. Fresh reads: every read of origin/<default> refreshes it first; a failed refresh is BLOCKED, never an absent table.
check "fresh30: the council judge refreshes the default branch with the worker refspec before its row read" \
  grep -q -F -- 'the judge first refreshes the default branch with `git -C "<worktree>" fetch origin +refs/heads/<default>:refs/remotes/origin/<default>`' "$cd_council"
check "fresh30: a seat refreshes the default branch on entry and on every resume" \
  grep -q -F -- 'It refreshes the default branch the same way' "$cd_council"
check "fresh30: a failed refresh or read is BLOCKED, never an absent table (council)" \
  grep -q -F -- 'A failed refresh or read is `BLOCKED`, never an absent table.' "$cd_council"
check "fresh30: a seat with an unreadable table returns BLOCKED and reviews nothing" \
  grep -q -F -- 'returns `BLOCKED <seat>: lane table unreadable` and reviews nothing' "$cd_council"
check "fresh30: the fixer refreshes with the refspec and resolves FETCH_HEAD before it reads the table" \
  grep -q -F -- 'Run `git -C "<worktree>" fetch origin +refs/heads/<default>:refs/remotes/origin/<default>`. Then run' "$cd_rf"
check "fresh30: a failed fixer fetch or read is BLOCKED, not an absent table" \
  grep -q -F -- 'A failed fetch or read is not an absent table: it is `BLOCKED`.' "$cd_rf"
check "fresh30: the coordinator resolves the default branch through the forge API before its own row read" \
  grep -q -F -- 'Resolve the default branch through the forge API, never with `git fetch`' "$cd_skill"
check "fresh30: the policy template makes the coordinator resolve through the forge API before each read" \
  grep -q -F -- 'Before each read it resolves the default branch through the forge API' "$cd_pol"
cd_pr_merge=$here/../../skills/publish-pr/references/pr-merge-path.md
check "fresh30: every worker-run file that reads the default branch names the explicit refspec under the worktree" \
  all_in 'git -C "<worktree>" fetch origin +refs/heads/<default>:refs/remotes/origin/<default>' "$cd_council" "$cd_skill" "$cd_rf" "$cd_pub" "$cd_pr_merge"
check "fresh30: every coordinator-run file reads the default branch through the forge API" \
  all_in 'gh api repos/<owner>/<repo>/branches/<default> --jq .commit.sha' "$cd_skill" "$cd_bb" "$cd_pol"
check "fresh30: every worker-run read resolves FETCH_HEAD and origin/<default> as separate commands" \
  all_in 'git -C "<worktree>" rev-parse --verify FETCH_HEAD' "$cd_council" "$cd_skill" "$cd_rf" "$cd_pub" "$cd_pr_merge"
check "fresh30: no bare fetch of the default branch remains in skills, docs or the README" \
  bash -c "! grep -rqE --exclude-dir=archive 'fetch origin \"?<default>' '$here/../../skills' '$here/../../docs' '$here/../../README.md'"
# 3. Authorized lanes: a row, an owner E-id or the confirmed legacy table; a failed read is never absence.
check "lane30: the orchestrate authorized lane is the row, an owner E-id, or the legacy lanes, defined once" \
  grep -q -F -- 'A role'"'"'s **authorized lane** is its row on that read, or an owner E-id' "$cd_skill"
check "lane30: only a read that succeeded and found no table counts as absent" \
  grep -q -F -- 'Only a read that succeeded and found no table counts' "$cd_skill"
check "lane30: a failed read is never read as an absent table (orchestrate)" \
  grep -q -F -- 'A failed read is never read as an absent table.' "$cd_skill"
check "lane30: a fixer's authorized lane includes an owner E-id that names the fixer" \
  grep -q -F -- 'the `Implementer` row, or an owner E-id that names this fixer' "$cd_rf"
check "lane30: a fixer on a successful read with no table uses the legacy lanes in effect" \
  grep -q -F -- 'on a read that succeeded and found no table (the legacy case), the lanes in effect that the brief names' "$cd_rf"
check "lane30: a fixer with an unreadable table is BLOCKED, distinct from a lane mismatch" \
  grep -q -F -- 'report `BLOCKED fixer: lane table unreadable`' "$cd_rf"
check "lane30: a seat's authorized lane includes an owner E-id that names the seat" \
  grep -q -F -- 'an owner E-id that names this seat, its role, model, effort and scope' "$cd_council"
check "lane30: a seat's legacy lanes need a read that succeeded" \
  grep -q -F -- 'on a read that succeeded and found no table, the lanes in effect' "$cd_council"
# 4. Dedup reads keep structured metadata; the Severity bar line decides the bar, and the id or URL verifies the replacement.
check "dedup30: the coordinator's reads keep the comment id, url, author login, createdAt and body" \
  grep -q -F -- '{id, url, author: .author.login, createdAt, body}' "$cd_skill"
check "dedup30: same-body approvals with different bar lines are decided by their Severity bar value and source, not the body" \
  grep -q -F -- 'Two `APPROVE` comments can carry the same body with different `Severity bar:` lines, so the body never decides which one counts: the `Severity bar:` value and source against the bar resolved now do.' "$cd_skill"
check "dedup30: the split lookup is gone, so lookup and verification stay pinned together (pr15 f5)" \
  lacks 'find the comment with the `id` the post returned' "$cd_skill"
check "dedup30: a body never stands in for an id or a URL" \
  grep -q -F -- 'the body of a comment never stands in for either' "$cd_skill"
check "dedup30: the publisher's comment read keeps the id, url, author login, createdAt and body" \
  grep -q -F -- 'keeping each comment'"'"'s `id`, `url`, author login, `createdAt` and `body`' "$cd_pub"

# ── Fix round 2 of #26 (owner decision "Inhaltsregel"): lane records, comment identity ──
# 6. Lane record handoff: the judge and the coordinator pass each seat or fixer its authorized lane with a trusted locator.
check "lane31: the judge passes each seat its authorized lane with a trusted record locator" \
  grep -q -F -- 'The judge passes each seat its authorized lane in the seat brief, with a trusted record locator in one of three forms: `policy row <row name> at <oid>`' "$cd_council"
check "lane31: the seat self-check verifies the record its brief names" \
  grep -q -F -- 'The seat also verifies the record its brief names' "$cd_council"
check "lane31: a seat whose record does not verify returns BLOCKED and reviews nothing" \
  grep -q -F -- 'returns `BLOCKED <seat>: lane record unverified` and reviews nothing' "$cd_council"
check "lane31: the coordinator's fixer brief carries the scoped E-id and its record locator, or the confirmed legacy lane" \
  grep -q -F -- 'The brief carries that lane with its trusted record locator, in one of three forms: `policy row <row name> at <oid>`' "$cd_rf"
check "lane31: the fixer verifies its record and reports BLOCKED when it does not verify" \
  grep -q -F -- 'report `BLOCKED fixer: lane record unverified`' "$cd_rf"
check "lane31: the orchestrate launch rule carries the authorized lane and its record locator into every brief" \
  grep -q -F -- 'The brief also carries the child'"'"'s authorized lane with its trusted record locator' "$cd_skill"
# 7. Comment identity: the id or the canonical comment URL is the key, verified by readback; a body never matches.
check "id31: the readback accepts the id or the canonical comment URL as the identity key" \
  grep -q -F -- 'Either one is the identity key, and a match is never made by body.' "$cd_skill"
check "id31: a post that returns neither an id nor a URL is unverified" \
  grep -q -F -- 'A post that returns neither an `id` nor a URL is unverified' "$cd_skill"
check "id31: publish-pr identifies a verdict comment by its id or canonical URL, never by its body" \
  grep -q -F -- 'A verdict comment is identified by its `id` or its canonical `url`, whichever the host returns, and never by its body.' "$cd_pub"
check "id31: the README host mapping says the post returns the id or the canonical URL, matched on readback" \
  grep -q -F -- 'The post returns the comment'"'"'s `id` or its canonical comment URL, and the readback matches that identity, never the body.' "$readme"
# 5. Generation 1 writes Generation started as the record's written time; the shift id only in the legacy repair.
check "gen30: Generation 1 writes Generation started as the first record's written time" \
  grep -q -F -- '`Generation started` equal to the first record'"'"'s `written` time' "$cd_sr"
check "gen30: a successor's takeover record follows the same Generation 1 rule" \
  grep -q -F -- 'Every Generation 1 writer does the same, including a successor'"'"'s takeover record.' "$cd_sr"
check "gen30: no Generation 1 writer sets Generation started to the shift id" \
  lacks 'Generation started` equal to the shift id' "$cd_sr"
check "gen30: only the legacy repair sets Generation started to the shift id" \
  grep -q -F -- 'Only the legacy repair below sets `Generation started` to the shift id' "$cd_sr"
check "gen30: the legacy repair keeps its shift-id start for a legacy timestamp id" \
  grep -q -F -- '`Generation: 1` and `Generation started` equal the shift id, so the age clock' "$cd_sr"
check "gen30: heartbeat, rotation and handoff never set Generation started from the shift id" \
  lacks 'Generation started` (is|=|equal) (the )?shift id' "$here/../../skills/orchestrate/references/heartbeat.md" "$here/../../skills/orchestrate/references/rotation.md" "$here/../../skills/orchestrate/references/handoff.md"

# ── Fix round 3 of #26 (#30 review): approval ordering, verified policy reads, row authorization ──
# 1. A direct APPROVE counts only if posted after the owner's bar-change comment; the content rule is for carry-forward.
check "ord26: a direct APPROVE counts only if its comment was posted after the owner's bar-change comment" \
  grep -q -F -- 'it counts only if its comment was posted after the owner'"'"'s bar-change comment on this PR' "$cd_pub"
check "ord26: the content rule is stated for a CARRY_FORWARD, not for a direct APPROVE" \
  grep -q -F -- 'A `CARRY_FORWARD` also has to pass the **content rule**' "$cd_pub"
check "ord26: rebase-and-fix requires the bar-change APPROVE to be posted after the decision comment" \
  grep -q -F -- 'posted after the decision comment, and `publish-pr` section 3A checks that approval against the decision' "$cd_rf"
check "ord26: rebase-and-fix says an approval posted before the decision never counts" \
  grep -q -F -- 'An approval posted before the decision never counts.' "$cd_rf"
check "ord26: the coordinator never reuses an APPROVE posted before the owner's bar-change comment" \
  grep -q -F -- "neither is one posted before the owner's bar-change comment" "$cd_skill"
# 2. One read of the default branch everywhere: capture origin/<default> and FETCH_HEAD once, compare, read only the captured oid.
check "seq26: every worker-run reader resolves origin/<default> as its own command" \
  all_in 'git -C "<worktree>" rev-parse --verify origin/<default>' "$cd_council" "$cd_skill" "$cd_rf" "$cd_pub" "$cd_pr_merge"
check "seq26: every worker-run reader requires the two printed OIDs to be equal" \
  all_in 'printed OIDs to be equal' "$cd_council" "$cd_skill" "$cd_rf" "$cd_pub"
check "seq26: every worker-run policy reader reads only the literal oid" \
  all_in 'show <oid>:docs/review-policy.md' "$cd_council" "$cd_skill" "$cd_rf" "$cd_pub"
check "seq26: no worker-run reader re-resolves FETCH_HEAD or origin/<default> after the comparison" \
  all_in 'never re-resolves FETCH_HEAD or `origin/<default>` after that comparison' "$cd_council" "$cd_skill" "$cd_rf" "$cd_pub" "$cd_pr_merge"
check "seq26: the audit reads ancestry against the literal oid, not the ref" \
  grep -q -F -- 'merge-base --is-ancestor <M> <oid>' "$cd_pr_merge"
check "seq26: no skill, doc or README reads a blob from FETCH_HEAD (git show FETCH_HEAD:)" \
  bash -c "! grep -rqF --exclude-dir=archive -- 'FETCH_HEAD:' '$here/../../skills' '$here/../../docs' '$here/../../README.md'"
# 3. Authorization forms: a verified policy row, an owner E-id override with its locator, or the confirmed legacy lane.
check "lane32: council-review names the verified policy row as a record form" \
  grep -q -F -- 'with a trusted record locator in one of three forms: `policy row <row name> at <oid>`' "$cd_council"
check "lane32: rebase-and-fix names the verified policy row as a record form" \
  grep -q -F -- 'in one of three forms: `policy row <row name> at <oid>`' "$cd_rf"
check "lane32: orchestrate names the three record forms that council-review and rebase-and-fix define" \
  grep -q -F -- 'in one of the three forms that `council-review` (section 1, item 0) and `rebase-and-fix` (section 1, item 5) define: `policy row <row name> at <oid>`' "$cd_skill"
check "lane32: only an owner E-id override needs a comment locator (council-review)" \
  grep -q -F -- 'Only an owner E-id override needs a comment locator.' "$cd_council"
check "lane32: only an owner E-id override needs a comment locator (rebase-and-fix)" \
  grep -q -F -- 'Only an owner E-id override needs a comment locator.' "$cd_rf"
check "lane32: confirmed legacy lane stays a record form (council-review)" \
  grep -q -F -- 'or `confirmed legacy lane` on a read that succeeded and found no table' "$cd_council"
check "lane32: confirmed legacy lane stays a record form (rebase-and-fix)" \
  grep -q -F -- 'or `confirmed legacy lane`.' "$cd_rf"
check "lane32: a seat compares its model and effort with the row on its own read" \
  grep -q -F -- 'the row on its own read, as `policy row <row name> at <oid>`' "$cd_council"
check "lane32: a seat verifies a policy row record by its own verified read" \
  grep -q -F -- 'for `policy row <row name> at <oid>`, its own verified read returns that row' "$cd_council"
check "lane32: a fixer verifies a policy row record by its own verified read" \
  grep -q -F -- 'for `policy row <row name> at <oid>`, its own verified read returns that row' "$cd_rf"

# ── Fix round 4 of #26 (#30 review): guard-compatible verified policy reads ──
# Each recipe line below is a line the skills document. It must appear verbatim in the doc
# that runs it, and the guard of the role that runs it must allow it with the placeholders filled in.
# The worker recipe runs under worker-guard. The coordinator recipe runs under coordinator-guard,
# which refuses git fetch, so it reads through the forge API. The publisher runs the worker
# lines outside any thread guard, so the same lines also pass worker-guard.
r4_oid=0123456789abcdef0123456789abcdef01234567
r4_wt_cmds=(
  'git -C "<worktree>" fetch origin +refs/heads/<default>:refs/remotes/origin/<default>'
  'git -C "<worktree>" rev-parse --verify origin/<default>'
  'git -C "<worktree>" rev-parse --verify FETCH_HEAD'
  'git -C "<worktree>" show <oid>:docs/review-policy.md'
)
r4_merge_cmd='git -C "<worktree>" merge-base --is-ancestor <M> <oid>'
r4_api_cmds=(
  'gh api repos/<owner>/<repo>/branches/<default> --jq .commit.sha'
  'gh api "repos/<owner>/<repo>/contents/docs/review-policy.md?ref=<oid>" -H "Accept: application/vnd.github.raw+json"'
)
# r4_fill <line>: the line with its placeholders filled in for the test worktree, branch and OID.
r4_fill() {
  local s=$1
  s=${s//<worktree>/$wt}
  s=${s//<default>/main}
  s=${s//<owner>/o}
  s=${s//<repo>/r}
  s=${s//<oid>/$r4_oid}
  s=${s//<M>/$r4_oid}
  printf '%s' "$s"
}
# Guard allow: every documented worker line passes worker-guard, every documented coordinator line passes coordinator-guard.
for c in "${r4_wt_cmds[@]}" "$r4_merge_cmd"; do
  expect_allow "r4: worker-guard allows the documented worker line: $c" "$WORKER" "$(bash_call "$(r4_fill "$c")")" "${WORKER_ENV[@]}"
done
for c in "${r4_api_cmds[@]}"; do
  expect_allow "r4: coordinator-guard allows the documented coordinator line: $c" "$COORD" "$(bash_call "$(r4_fill "$c")")" "${COORD_ENV[@]}"
done
# Guard deny: the old capture form and a coordinator fetch are refused, which is why the recipe changed.
expect_deny "r4: worker-guard denies the old capture form (command substitution)" "$WORKER" \
  "$(bash_call "oid=\$(git -C \"$wt\" rev-parse --verify origin/main)")" "${WORKER_ENV[@]}"
expect_deny "r4: worker-guard denies a bare fetch that does not name the worktree" "$WORKER" \
  "$(bash_call 'git fetch origin +refs/heads/main:refs/remotes/origin/main')" "${WORKER_ENV[@]}"
expect_deny "r4: coordinator-guard denies git fetch of the default branch" "$COORD" \
  "$(bash_call 'git fetch origin +refs/heads/main:refs/remotes/origin/main')" "${COORD_ENV[@]}"
expect_deny "r4: coordinator-guard denies the old capture form (command substitution)" "$COORD" \
  "$(bash_call "oid=\$(git rev-parse --verify origin/main)")" "${COORD_ENV[@]}"
# Doc pins: each worker-run doc carries the worker lines verbatim.
for c in "${r4_wt_cmds[@]:0:3}"; do
  check "r4: a worker-run doc carries this recipe line verbatim: $c" all_in "$c" "$cd_rf" "$cd_council" "$cd_pub" "$cd_pr_merge" "$cd_skill"
done
check "r4: a worker-run doc carries the policy read line verbatim" \
  all_in 'git -C "<worktree>" show <oid>:docs/review-policy.md' "$cd_rf" "$cd_council" "$cd_pub" "$cd_skill"
check "r4: the audit carries the merge-base line verbatim" \
  grep -q -F -- "$r4_merge_cmd" "$cd_pr_merge"
# Doc pins: each coordinator-run doc carries the forge API lines verbatim.
for c in "${r4_api_cmds[@]}"; do
  check "r4: a coordinator-run doc carries this forge API line verbatim: $c" all_in "$c" "$cd_skill" "$cd_bb" "$cd_pol"
done
check "r4: each coordinator-run doc says the coordinator guard refuses git fetch" \
  all_in 'the coordinator guard refuses' "$cd_skill" "$cd_bb" "$cd_pol"
check "r4: a judge in a coordinator thread takes the coordinator read, not git fetch" \
  grep -q -F -- 'so it takes the coordinator read in `orchestrate` section 1, item 1, instead.' "$cd_council"
# No capture pin: no skill, doc or README captures a default-branch OID with $(, which the guards refuse.
capture_hits() {
  grep -rqE --exclude-dir=archive -e '[$][(]git[^)]*rev-parse' -e '[$][(]git[^)]*show ' -e '(oid|fh)=[$][(]' -e '[$][(]gh api' "$@"
}
no_capture() {
  ! capture_hits "$here/../../skills" "$here/../../docs" "$here/../../README.md"
}
check "r4: no skill, doc or README captures a default-branch OID with \$( (the recipe types the OID in literally)" no_capture
printf '%s\n' 'oid=$(git -C "<worktree>" rev-parse --verify origin/<default>)' >"$tmp/r4-old-recipe.md"
check "r4: the capture pin catches the old recipe (self-check)" capture_hits "$tmp/r4-old-recipe.md"
# ── Coordinator records: record shift-comment and record verdict-comment ──
# A registered coordinator posts its own shift record and verdicts through the registry, with the
# body on stdin. The guard allows only that form. The operator pins the record target once, with
# `coordinator pin`, and an unpinned entry refuses every record (no trust on first use). A verdict
# goes only to a PR that this coordinator registered as a review entry (`review snapshot --pr` or
# `review add --pr`): no PR label is read. A fake gh on PATH logs its argv, its stdin and whether the
# coordinators lock is held during each post. It never reaches the network. An empty thread id runs
# the registry as the operator's shell, which is the only caller that may pin.
recbin=$tmp/recbin
ghlog=$tmp/gh-calls.log
ghbody=$tmp/gh-body.txt
ghmode=$tmp/gh-mode
ghlock=$tmp/gh-lock.txt
recseed=$tmp/records-seed.json
recguard=$tmp/records-guard.json
recreg=$tmp/records-reg.json
recrev=$tmp/records-reviews.json
prrev=$tmp/pr-reviews.json
mkdir -p "$recbin"
: >"$ghlog"
: >"$ghbody"
: >"$ghlock"
printf ok >"$ghmode"
cat >"$recbin/gh" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$ghlog"
if [ "\$1 \$2" = "pr view" ]; then
  echo '{"labels":[]}'
  exit 0
fi
cat >>"$ghbody"
if [ -d "$recreg.lock" ]; then echo held >>"$ghlock"; else echo free >>"$ghlock"; fi
[ "\$(cat "$ghmode")" = fail ] && exit 1
echo "https://example.invalid/comment/1"
SH
chmod +x "$recbin/gh"

# Registry fixtures: the seeds are never changed. Each registry case starts from a fresh copy.
# rec-fresh is unpinned; rec-pinned is pinned to github.com/o/r#27. rec-noslice and rec-nosl2 have no slice.
# rec-noslice is a legacy pin (a repo and an issue, no host): it refuses records until confirmed.
cat >"$recseed" <<'JSON'
{
  "rec-fresh": { "state": "active", "generation": 1, "slice": "M1" },
  "rec-pinned": { "state": "active", "generation": 1, "slice": "M1", "record_host": "github.com", "record_repo": "o/r", "shift_issue": 27 },
  "rec-drain": { "state": "draining", "draining": true, "handoff_marker": "HM-1", "generation": 1, "slice": "M1", "record_host": "github.com", "record_repo": "o/r", "shift_issue": 27 },
  "rec-cand": { "state": "candidate", "predecessor": "rec-drain", "handoff_marker": "HM-1", "slice": "", "generation": 1 },
  "rec-ret": { "state": "retired", "retired_by": "takeover", "successor": "rec-fresh", "slice": "M1", "record_repo": "o/r", "shift_issue": 27 },
  "rec-noslice": { "state": "active", "generation": 1, "record_repo": "o/r", "shift_issue": 27 },
  "rec-nosl2": { "state": "active", "generation": 1 }
}
JSON
cp "$recseed" "$recguard"
cp "$recseed" "$recreg"

# The review registry for the records: a PR entry names its PR, the coordinator it authorizes and the
# tuple it was registered for (base and head). rev-fresh-5 and rev-pinned-5 are registered PRs of their
# own coordinators, rev-other-6 is another coordinator's PR, and rev-plain has no PR at all. Every PR
# entry is for the tuple the verdicts name (oid_a..oid_b, defined below as the same values).
rec_a=$(printf 'a%.0s' {1..40})
rec_b=$(printf 'b%.0s' {1..40})
jq -n --arg a "$rec_a" --arg b "$rec_b" '{
  "rev-fresh-5": { "snapshot_root": "/snap/fresh-5", "pr": "o/r#5", "coordinator": "rec-fresh", "base": $a, "head": $b },
  "rev-pinned-5": { "snapshot_root": "/snap/pinned-5", "pr": "o/r#5", "coordinator": "rec-pinned", "base": $a, "head": $b },
  "rev-other-6": { "snapshot_root": "/snap/other-6", "pr": "o/r#6", "coordinator": "rec-other", "base": $a, "head": $b },
  "rev-plain": { "snapshot_root": "/snap/plain" }
}' >"$recrev"

# rec_as <thread> <registry args...>: the registry, as that thread, against the mutable copies. The
# review registry is $REC_REVIEWS when the caller sets it, else $recrev.
rec_as() {
  local thread=$1
  shift
  env -i PATH="$recbin:$PATH" HOME="$home" PLAYBOOK_COORDINATOR_REGISTRY="$recreg" \
    PLAYBOOK_REVIEW_REGISTRY="${REC_REVIEWS:-$recrev}" T3CODE_THREAD_ID="$thread" \
    bash "$hooks/playbook-registry.sh" "$@"
}

# rec_expect allow|deny <name> <body> <thread> <registry args...>: pipes the body to the registry.
rec_expect() {
  local want=$1 name=$2 body=$3 thread=$4 rc=0
  shift 4
  printf '%s\n' "$body" | rec_as "$thread" "$@" >/dev/null 2>"$tmp/rec-err" || rc=$?
  if { [ "$want" = allow ] && [ "$rc" -eq 0 ]; } || { [ "$want" = deny ] && [ "$rc" -ne 0 ]; }; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    echo "FAIL (expected $want, exit $rc): $name -- $(cat "$tmp/rec-err")"
  fi
}

# rec_refuse <name> <thread> <registry args...>: the registry refuses the call, with no body.
rec_refuse() {
  local name=$1 thread=$2 rc=0
  shift 2
  rec_as "$thread" "$@" >/dev/null 2>"$tmp/rec-err" </dev/null || rc=$?
  if [ "$rc" -ne 0 ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    echo "FAIL (expected a refusal): $name"
  fi
}

# rec_body <thread-id> [slice]: a complete, valid shift record that names <thread-id> as the Active
# coordinator, with one launching child line and the end marker. It validates for that thread and
# that slice only (M1 by default).
rec_body() {
  printf '%s\n' \
    "Shift record | slice ${2:-M1} | written 2026-11-29T14:20:00+01:00" \
    'Shift: 2026-11-29T14:20:00+01:00' \
    "Active coordinator: $1" \
    'Side chat: none' \
    'Predecessor: none' \
    'Generation: 1' \
    'Generation started: 2026-11-29T14:20:00+01:00' \
    'Baseline: runs 0, items 0' \
    'child | none | key-1 | 27 | host-a | PR #none | rec-fresh | launching' \
    'End of shift record'
}

oid_a=$(printf 'a%.0s' {1..40})
oid_b=$(printf 'b%.0s' {1..40})
shift_text=$(rec_body rec-fresh)
printf '%s\n' "$shift_text" >"$tmp/expected-body.txt"
verdict_text=$(printf '%s\n' "Verdict: APPROVE" "Tuple: 5 $oid_a..$oid_b" "Reviewer: p / m / e (route)" \
  "Severity bar: MED (source: default)" "Read scope: snapshot /s; .git reads: none" "Verified Scope: none")

# No trust on first use: an unpinned entry refuses every record, and a refusal writes nothing.
before=$(cksum <"$recreg")
: >"$ghlog"
rec_expect deny "record: an unpinned coordinator's shift record is refused (no trust on first use)" "$shift_text" rec-fresh record shift-comment o/r#27
rec_expect deny "record: an unpinned coordinator's verdict is refused (no trust on first use)" "$verdict_text" rec-fresh record verdict-comment o/r#5
check "record: a refused unpinned record posts nothing" bash -c "! grep -q 'comment' '$ghlog'"
check "record: a refused unpinned record writes nothing to the registry" reg_same "$recreg" "$before"

# The operator pins the entry once. The operator's shell has an empty thread id; a registered
# coordinator may not pin, whatever it names.
cp "$recseed" "$recreg"
rec_refuse "pin: a registered coordinator may not pin its own entry" rec-fresh coordinator pin rec-fresh M1 github.com/o/r#27
rec_refuse "pin: a registered coordinator may not pin another entry" rec-pinned coordinator pin rec-fresh M1 github.com/o/r#27
rec_refuse "pin: a slice the entry does not have is refused" "" coordinator pin rec-fresh M2 github.com/o/r#27
check "pin: a refused pin writes nothing" reg_same "$recreg" "$(cksum <"$recseed")"
rec_refuse "pin: an unregistered thread cannot be pinned" "" coordinator pin stranger M1 github.com/o/r#27
rec_refuse "pin: a retired entry cannot be pinned" "" coordinator pin rec-ret M1 github.com/o/r#27
rec_refuse "pin: a target without a number is refused" "" coordinator pin rec-fresh M1 github.com/o/r
check "pin: the operator pins the entry to its slice, repo and shift issue" \
  rec_as "" coordinator pin rec-fresh M1 github.com/o/r#27
check "pin: the pins are on the entry" \
  jq -e '.["rec-fresh"].record_repo == "o/r" and .["rec-fresh"].shift_issue == 27 and .["rec-fresh"].slice == "M1"' "$recreg"
rec_refuse "pin: a pin is set once, another issue is refused" "" coordinator pin rec-fresh M1 github.com/o/r#28
rec_refuse "pin: a pin is set once, another repo is refused" "" coordinator pin rec-fresh M1 github.com/o/other#27
check "pin: the same pin again is a no-op" rec_as "" coordinator pin rec-fresh M1 github.com/o/r#27
check "pin: an unsliced entry takes the slice the operator gives" rec_as "" coordinator pin rec-noslice M3 github.com/o/r#27
check "pin: the slice is set on the unsliced entry, with its pins" \
  jq -e '.["rec-noslice"].slice == "M3" and .["rec-noslice"].record_repo == "o/r" and .["rec-noslice"].shift_issue == 27' "$recreg"
rec_refuse "pin: an unsliced entry may not take a slice an active owner already has" "" coordinator pin rec-nosl2 M1 github.com/o/r#27
check "pin: the refused slice is not set" jq -e '.["rec-nosl2"] | has("slice") | not' "$recreg"

# The documented startup, end to end: `coordinator add` with the slice, the operator's pin, then the
# first shift record, which posts. A second startup that enrolls without a slice gets its slice at pin.
check "startup: the thread enrolls with its slice" rec_as rec-new coordinator add rec-new M4
check "startup: the enrolled entry is active with that slice" \
  jq -e '.["rec-new"].slice == "M4" and .["rec-new"].state == "active"' "$recreg"
check "startup: the operator pins the entry" rec_as "" coordinator pin rec-new M4 github.com/o/r#40
: >"$ghlog"
: >"$ghbody"
rec_expect allow "startup: the first shift record posts after add with slice and pin" "$(rec_body rec-new M4)" rec-new record shift-comment o/r#40
check "startup: the first record posts to issue 40" grep -q -x -F -- 'issue comment 40 --repo github.com/o/r --body-file -' "$ghlog"
check "startup: the first record is the body that was checked" cmp -s "$ghbody" <(rec_body rec-new M4)
check "startup (no slice): the thread enrolls with no slice" rec_as rec-new2 coordinator add rec-new2
rec_expect deny "startup (no slice): an unpinned unsliced entry records nothing" "$(rec_body rec-new2 M5)" rec-new2 record shift-comment o/r#41
check "startup (no slice): the operator pins it and gives the slice" rec_as "" coordinator pin rec-new2 M5 github.com/o/r#41
rec_expect allow "startup (no slice): the first record posts with the slice the operator gave" "$(rec_body rec-new2 M5)" rec-new2 record shift-comment o/r#41

# Once pinned, the coordinator's own records are allowed on the pinned target. The registry copy is
# reset first, so this block sees rec-fresh exactly as the pins above left it.
cp "$recseed" "$recreg"
rec_as "" coordinator pin rec-fresh M1 github.com/o/r#27 >/dev/null
: >"$ghlog"
: >"$ghbody"
: >"$ghlock"
before_post=$(cksum <"$recreg")
rec_expect allow "record: the pinned coordinator posts its shift record" "$shift_text" rec-fresh record shift-comment o/r#27
check "record: gh posts to issue 27 of o/r, with the body on stdin" grep -q -x -F -- 'issue comment 27 --repo github.com/o/r --body-file -' "$ghlog"
check "record: the body reaches gh unchanged" cmp -s "$ghbody" "$tmp/expected-body.txt"
check "record: the post runs while the coordinators lock is held" grep -q -x held "$ghlock"
check "record: a post writes nothing to the registry" reg_same "$recreg" "$before_post"
rec_expect allow "record: another shift record on the pinned issue is allowed" "$shift_text" rec-fresh record shift-comment o/r#27
rec_expect deny "record: another issue is refused once the shift issue is pinned" "$shift_text" rec-fresh record shift-comment o/r#28
rec_expect deny "record: another repo is refused once the repo is pinned" "$shift_text" rec-fresh record shift-comment o/other#27
rec_expect deny "record: a verdict on another repo is refused" "$verdict_text" rec-fresh record verdict-comment o/other#5

# A verdict is authorized by the review entry the coordinator registered for the PR. The slice label
# plays no part: no PR is read, and a PR with no label at all is allowed when it is registered.
: >"$ghlog"
rec_expect allow "review entry: a verdict on a PR the coordinator registered is allowed" "$verdict_text" rec-fresh record verdict-comment o/r#5
check "review entry: a verdict posts a PR comment on o/r" grep -q -x -F -- 'pr comment 5 --repo github.com/o/r --body-file -' "$ghlog"
check "review entry: no PR label is read for a verdict" bash -c "! grep -q 'pr view' '$ghlog'"
: >"$ghlog"
rec_expect deny "review entry: a verdict on an unregistered PR is refused" \
  "$(sed 's/^Tuple: 5 /Tuple: 7 /' <<<"$verdict_text")" rec-fresh record verdict-comment o/r#7
rec_expect deny "review entry: a verdict on another coordinator's PR is refused" \
  "$(sed 's/^Tuple: 5 /Tuple: 6 /' <<<"$verdict_text")" rec-fresh record verdict-comment o/r#6
rec_expect deny "review entry: a PR that no review entry names is refused" \
  "$(sed 's/^Tuple: 5 /Tuple: 8 /' <<<"$verdict_text")" rec-pinned record verdict-comment o/r#8
check "review entry: the refused verdicts post no PR comment" bash -c "! grep -q 'pr comment' '$ghlog'"
cp "$recrev" "$recrev.keep"
jq 'del(.["rev-fresh-5"])' "$recrev.keep" >"$recrev"
rec_expect deny "review entry: a review entry that is removed is no longer live" "$verdict_text" rec-fresh record verdict-comment o/r#5
printf 'not json\n' >"$recrev"
rec_expect deny "review entry: an unreadable review registry refuses the verdict" "$verdict_text" rec-fresh record verdict-comment o/r#5
mv "$recrev.keep" "$recrev"
check "review entry: the review registry is restored" jq -e 'has("rev-fresh-5")' "$recrev"

# A failed post is reported, and it changes nothing in the registry.
before_fail=$(cksum <"$recreg")
printf fail >"$ghmode"
rec_expect deny "record: a failed gh post is reported" "$shift_text" rec-fresh record shift-comment o/r#27
check "record: a failed post changes nothing in the registry" reg_same "$recreg" "$before_fail"
printf ok >"$ghmode"

# Who may record: an unregistered thread, a candidate, a retired coordinator and a draining one.
cp "$recseed" "$recreg"
rec_expect deny "record: an unregistered thread records nothing" "$(rec_body stranger)" stranger record shift-comment o/r#27
rec_expect deny "record: a candidate may not record" "$(rec_body rec-cand)" rec-cand record shift-comment o/r#27
rec_expect deny "record: a retired coordinator may not record" "$(rec_body rec-ret)" rec-ret record shift-comment o/r#27
rec_expect allow "record: a draining coordinator posts its shift record on the pinned issue" "$(rec_body rec-drain)" rec-drain record shift-comment o/r#27
rec_expect deny "record: a draining coordinator may not post a verdict" "$verdict_text" rec-drain record verdict-comment o/r#5
rec_expect deny "record: a draining coordinator may not move the shift record to another issue" "$(rec_body rec-drain)" rec-drain record shift-comment o/r#28

# Hosts: the pin names the host, and every post names it. A target with no host is github.com, so
# the same owner, repo and issue number on two hosts are two different shifts. hostseed: rec-ghe is
# pinned to ghe.example.com/o/r#27; rec-pinned is a legacy pin with no host, so it refuses records until
# the operator confirms its host (it is never read as github.com); rec-drain-ghe
# hands over to rec-cand-ghe on the Enterprise host. hostrev: rev-ghe-5 is a PR on that host, and
# rev-pinned-5 is a github.com PR of rec-pinned, keyed without a host as entries always were.
hostseed=$tmp/records-host-seed.json
hostrev=$tmp/records-host-reviews.json
cat >"$hostseed" <<'JSON'
{
  "rec-ghe": { "state": "active", "generation": 1, "slice": "M1", "record_host": "ghe.example.com", "record_repo": "o/r", "shift_issue": 27 },
  "rec-pinned": { "state": "active", "generation": 1, "slice": "M1", "record_repo": "o/r", "shift_issue": 27 },
  "rec-fresh": { "state": "active", "generation": 1, "slice": "M1" },
  "rec-drain-ghe": { "state": "draining", "draining": true, "handoff_marker": "HM-GHE", "generation": 1, "slice": "M9", "record_host": "ghe.example.com", "record_repo": "o/r", "shift_issue": 27 },
  "rec-cand-ghe": { "state": "candidate", "predecessor": "rec-drain-ghe", "handoff_marker": "HM-GHE", "slice": "", "generation": 1 }
}
JSON
jq -n --arg a "$rec_a" --arg b "$rec_b" '{
  "rev-ghe-5": { "snapshot_root": "/snap/ghe-5", "pr": "ghe.example.com/o/r#5", "coordinator": "rec-ghe", "base": $a, "head": $b },
  "rev-pinned-5": { "snapshot_root": "/snap/pinned-5", "pr": "o/r#5", "coordinator": "rec-pinned", "base": $a, "head": $b }
}' >"$hostrev"
cp "$hostseed" "$recreg"
rec_expect deny "host pin: a legacy pin with no host refuses a record on any host until its host is confirmed" "$(rec_body rec-pinned)" rec-pinned record shift-comment ghe.example.com/o/r#27
# A pin stores a host only when the operator names it. A hostless confirmation of a legacy pin (or a
# hostless fresh pin) would store github.com, so it is refused, the registry stays byte-identical, and
# the legacy pin still refuses a hostless record. The explicit github.com confirmation below still works.
cp "$recreg" "$tmp/host-before.json"
rec_refuse "host pin: a hostless confirmation of a legacy pin is refused" "" coordinator pin rec-pinned M1 o/r#27
check "host pin: the hostless confirmation says the host must be named" grep -q -F 'host named' "$tmp/rec-err"
check "host pin: the refused hostless confirmation leaves the registry byte-identical" cmp -s "$recreg" "$tmp/host-before.json"
rec_expect deny "host pin: a hostless record on the legacy pin is still refused after the refused confirmation" "$(rec_body rec-pinned)" rec-pinned record shift-comment o/r#27
rec_refuse "host pin: a hostless fresh pin is refused" "" coordinator pin rec-fresh M1 o/r#27
check "host pin: the refused hostless fresh pin leaves the registry byte-identical" cmp -s "$recreg" "$tmp/host-before.json"
check "host pin: the operator pins a shift to an Enterprise host" rec_as "" coordinator pin rec-fresh M1 ghe.example.com/o/r#27
check "host pin: the pin records the host, the repo and the issue" \
  jq -e '.["rec-fresh"].record_host == "ghe.example.com" and .["rec-fresh"].record_repo == "o/r" and .["rec-fresh"].shift_issue == 27' "$recreg"
rec_refuse "host pin: a github.com pin is refused once the Enterprise host is set" "" coordinator pin rec-fresh M1 github.com/o/r#27
rec_refuse "host pin: another Enterprise host is refused once a host is set" "" coordinator pin rec-fresh M1 other.example.com/o/r#27
check "host pin: a legacy pin takes its github.com host when the operator pins it again" \
  rec_as "" coordinator pin rec-pinned M1 github.com/o/r#27
check "host pin: the legacy entry now records its host" jq -e '.["rec-pinned"].record_host == "github.com"' "$recreg"
: >"$ghlog"
rec_expect allow "host: a shift record on the pinned Enterprise host posts there" "$(rec_body rec-fresh)" rec-fresh record shift-comment ghe.example.com/o/r#27
check "host: gh posts the shift record to ghe.example.com/o/r, with the host named" \
  grep -q -x -F -- 'issue comment 27 --repo ghe.example.com/o/r --body-file -' "$ghlog"
rec_expect deny "host: a hostless record target is github.com, refused on the Enterprise pin" "$(rec_body rec-fresh)" rec-fresh record shift-comment o/r#27
rec_expect deny "host: the github.com form is refused on the Enterprise pin" "$(rec_body rec-fresh)" rec-fresh record shift-comment github.com/o/r#27
rec_expect allow "host: the Enterprise coordinator's shift record posts to the Enterprise issue" "$(rec_body rec-ghe)" rec-ghe record shift-comment ghe.example.com/o/r#27
rec_expect deny "host: the Enterprise coordinator may not move its record to github.com" "$(rec_body rec-ghe)" rec-ghe record shift-comment o/r#27
rec_expect allow "host: a github.com shift record names its host and posts to github.com" "$(rec_body rec-pinned)" rec-pinned record shift-comment github.com/o/r#27
check "host: that post names github.com explicitly" grep -q -x -F -- 'issue comment 27 --repo github.com/o/r --body-file -' "$ghlog"
: >"$ghlog"
REC_REVIEWS="$hostrev" rec_expect allow "host: a verdict on a PR of the pinned Enterprise host is allowed" "$verdict_text" rec-ghe record verdict-comment ghe.example.com/o/r#5
check "host: the verdict posts to the Enterprise PR" grep -q -x -F -- 'pr comment 5 --repo ghe.example.com/o/r --body-file -' "$ghlog"
REC_REVIEWS="$hostrev" rec_expect deny "host: a verdict on the same PR number on github.com is refused for the Enterprise coordinator" "$verdict_text" rec-ghe record verdict-comment o/r#5
REC_REVIEWS="$hostrev" rec_expect deny "host: a verdict on the Enterprise PR is refused for a github.com coordinator" "$verdict_text" rec-pinned record verdict-comment ghe.example.com/o/r#5
REC_REVIEWS="$hostrev" rec_expect allow "host: a github.com verdict on a PR entry with no host key is allowed" "$verdict_text" rec-pinned record verdict-comment github.com/o/r#5
check "host: the legacy PR key is matched as github.com" grep -q -x -F -- 'pr comment 5 --repo github.com/o/r --body-file -' "$ghlog"
check "host takeover: the candidate takes over the Enterprise shift" rec_as rec-cand-ghe takeover rec-drain-ghe HM-GHE
check "host takeover: the successor keeps the Enterprise host and issue" \
  jq -e '.["rec-cand-ghe"].record_host == "ghe.example.com" and .["rec-cand-ghe"].record_repo == "o/r" and .["rec-cand-ghe"].shift_issue == 27' "$recreg"
rec_expect allow "host takeover: the successor posts on the inherited Enterprise issue" "$(rec_body rec-cand-ghe M9)" rec-cand-ghe record shift-comment ghe.example.com/o/r#27
rec_expect deny "host takeover: the successor may not post to github.com" "$(rec_body rec-cand-ghe M9)" rec-cand-ghe record shift-comment o/r#27
cp "$recseed" "$recreg"

# Legacy pins: a pin written before hosts were recorded has a repo and an issue but no host. It
# refuses every record, on every host, until the operator confirms its host once with the same
# command. The confirmation keeps the repo, the issue and the slice; only the operator may give it.
legreg=$tmp/records-legacy-reg.json
cat >"$legreg" <<'JSON'
{ "rec-legacy": { "state": "active", "generation": 1, "slice": "M1", "record_repo": "o/r", "shift_issue": 27 } }
JSON
cp "$legreg" "$recreg"
: >"$ghlog"
rec_expect deny "legacy: a shift record on a legacy pin is refused, with no host assumed" "$(rec_body rec-legacy)" rec-legacy record shift-comment o/r#27
rec_expect deny "legacy: a shift record on a legacy pin is refused for the Enterprise host too" "$(rec_body rec-legacy)" rec-legacy record shift-comment ghe.example.com/o/r#27
rec_expect deny "legacy: a verdict on a legacy pin is refused" "$verdict_text" rec-legacy record verdict-comment o/r#5
check "legacy: the refused records post nothing" bash -c "! grep -q 'comment' '$ghlog'"
check "legacy: the refusal names the operator-only confirmation command" bash -c \
  "printf '%s\n' '$(rec_body rec-legacy)' | env -i PATH='$recbin:$PATH' HOME='$home' PLAYBOOK_COORDINATOR_REGISTRY='$recreg' PLAYBOOK_REVIEW_REGISTRY='$recrev' T3CODE_THREAD_ID=rec-legacy bash '$hooks/playbook-registry.sh' record shift-comment o/r#27 2>&1 | grep -q -F -- 'coordinator pin rec-legacy M1 <host>/o/r#27'"
before_legacy=$(cksum <"$recreg")
rec_refuse "legacy: a registered coordinator may not confirm its own host" rec-legacy coordinator pin rec-legacy M1 ghe.example.com/o/r#27
rec_refuse "legacy: another thread may not confirm the host" stranger coordinator pin rec-legacy M1 ghe.example.com/o/r#27
rec_refuse "legacy: a confirmation for another repo is refused" "" coordinator pin rec-legacy M1 ghe.example.com/o/other#27
rec_refuse "legacy: a confirmation for another issue is refused" "" coordinator pin rec-legacy M1 ghe.example.com/o/r#28
rec_refuse "legacy: a confirmation with another slice is refused" "" coordinator pin rec-legacy M2 ghe.example.com/o/r#27
check "legacy: the refused confirmations change nothing" reg_same "$recreg" "$before_legacy"
check "legacy: the operator confirms the Enterprise host" rec_as "" coordinator pin rec-legacy M1 ghe.example.com/o/r#27
check "legacy: the confirmation keeps the repo, the issue and the slice" \
  jq -e '.["rec-legacy"].record_host == "ghe.example.com" and .["rec-legacy"].record_repo == "o/r" and .["rec-legacy"].shift_issue == 27 and .["rec-legacy"].slice == "M1"' "$recreg"
rec_refuse "legacy: a second confirmation with another host is refused" "" coordinator pin rec-legacy M1 github.com/o/r#27
before_confirmed=$(cksum <"$recreg")
check "legacy: the same confirmation again is a no-op" rec_as "" coordinator pin rec-legacy M1 ghe.example.com/o/r#27
check "legacy: the repeated confirmation changes nothing" reg_same "$recreg" "$before_confirmed"
: >"$ghlog"
rec_expect allow "legacy: after confirmation, a shift record posts to the confirmed Enterprise host" "$(rec_body rec-legacy)" rec-legacy record shift-comment ghe.example.com/o/r#27
check "legacy: the post names ghe.example.com/o/r" grep -q -x -F -- 'issue comment 27 --repo ghe.example.com/o/r --body-file -' "$ghlog"
rec_expect deny "legacy: after confirmation, the same issue on github.com is refused" "$(rec_body rec-legacy)" rec-legacy record shift-comment o/r#27
cp "$recseed" "$recreg"

# End to end, through the documented commands. The operator pins the shift to ghe.example.com/o/r.
# The Enterprise review is registered with `review snapshot --pr <host>/...`, and its verdict is then
# posted with `record verdict-comment` under the same host (allowed). A github.com verdict for the same
# o/r#5 is refused. A registration that names an Enterprise PR without its host, or a github.com PR
# for an Enterprise shift, is refused at registration, so no entry is written that could not authorize
# a verdict.
e2eseed=$tmp/records-e2e-seed.json
e2erev=$tmp/records-e2e-reviews.json
cat >"$e2eseed" <<'JSON'
{
  "rec-e2e": { "state": "active", "generation": 1, "slice": "M7" },
  "rec-gh": { "state": "active", "generation": 1, "slice": "M8" }
}
JSON
cp "$e2eseed" "$recreg"
echo '{}' >"$e2erev"
check "e2e: the operator pins the Enterprise shift" rec_as "" coordinator pin rec-e2e M7 ghe.example.com/o/r#7
check "e2e: the operator pins the github.com shift" rec_as "" coordinator pin rec-gh M8 github.com/o/r#8
# The registrations are made by the operator's thread (rec-operator, in no registry), with --for naming
# the shift's coordinator. The verdicts name the tuple that was registered (the snapshot's base and head).
e2e_verdict=$(sed "s/^Tuple: 5 .*/Tuple: 5 $snap_base..$snap_head/" <<<"$verdict_text")
REC_REVIEWS="$e2erev" rec_refuse "e2e: a hostless --pr is refused for the Enterprise shift at registration" \
  rec-operator review snapshot --pr o/r#5 --for rec-e2e rev-e2e-hostless "$src" "$snap_base" "$snap_head"
REC_REVIEWS="$e2erev" rec_refuse "e2e: a github.com --pr is refused for the Enterprise shift at registration" \
  rec-operator review snapshot --pr github.com/o/r#5 --for rec-e2e rev-e2e-gh "$src" "$snap_base" "$snap_head"
REC_REVIEWS="$e2erev" rec_refuse "e2e: an Enterprise --pr is refused for the github.com shift at registration" \
  rec-operator review snapshot --pr ghe.example.com/o/r#5 --for rec-gh rev-gh-ghe "$src" "$snap_base" "$snap_head"
check "e2e: the refused registrations write no entry" \
  jq -e 'has("rev-e2e-hostless") or has("rev-e2e-gh") or has("rev-gh-ghe") | not' "$e2erev"
REC_REVIEWS="$e2erev" check "e2e: the Enterprise review is registered with the documented command" \
  rec_as rec-operator review snapshot --pr ghe.example.com/o/r#5 --for rec-e2e rev-e2e-ghe "$src" "$snap_base" "$snap_head"
check "e2e: the entry names the Enterprise PR and the shift" \
  jq -e '.["rev-e2e-ghe"].pr == "ghe.example.com/o/r#5" and .["rev-e2e-ghe"].coordinator == "rec-e2e"' "$e2erev"
: >"$ghlog"
REC_REVIEWS="$e2erev" rec_expect allow "e2e: the Enterprise verdict, posted with the documented command, is allowed" "$e2e_verdict" rec-e2e record verdict-comment ghe.example.com/o/r#5
check "e2e: the verdict posts to ghe.example.com/o/r" grep -q -x -F -- 'pr comment 5 --repo ghe.example.com/o/r --body-file -' "$ghlog"
REC_REVIEWS="$e2erev" rec_expect deny "e2e: the github.com verdict for the same o/r#5 is refused" "$e2e_verdict" rec-e2e record verdict-comment o/r#5
REC_REVIEWS="$e2erev" rec_expect deny "e2e: the github.com form of the same PR is refused too" "$e2e_verdict" rec-e2e record verdict-comment github.com/o/r#5
check "e2e: the refused github.com verdicts post nothing" bash -c "! grep -q 'pr comment 5 --repo github.com' '$ghlog'"
REC_REVIEWS="$e2erev" check "e2e: a github.com shift's PR is registered by the operator with the documented command" \
  rec_as rec-operator review snapshot --pr o/r#8 --for rec-gh rev-gh-8 "$src" "$snap_base" "$snap_head"
REC_REVIEWS="$e2erev" rec_expect allow "e2e: the github.com verdict of the github.com shift is allowed" "$(sed 's/^Tuple: 5 .*/Tuple: 8 '"$snap_base"'..'"$snap_head"'/' <<<"$verdict_text")" rec-gh record verdict-comment o/r#8
cp "$recseed" "$recreg"

# Kinds and targets: only the two kinds, and only [<host>/]<owner>/<repo>#<number>.
rec_expect deny "record: an unknown kind is refused" "$verdict_text" rec-fresh record merge o/r#5
rec_expect deny "record: a target without a number is refused" "$shift_text" rec-fresh record shift-comment o/r
rec_expect deny "record: issue 0 is refused" "$shift_text" rec-fresh record shift-comment o/r#0
rec_expect deny "record: a dot-dot repo is refused" "$shift_text" rec-fresh record shift-comment o/..#27
rec_expect deny "record: a target with a trailing character is refused" "$shift_text" rec-fresh record shift-comment o/r#27x

# Body prefixes and empty bodies: refused before any lock, and nothing is written.
cp "$recseed" "$recreg"
before=$(cksum <"$recreg")
rec_expect deny "record: a shift record must start with Shift record |" 'Notice | x' rec-pinned record shift-comment o/r#27
rec_expect deny "record: the prefix must be exact, with the space and the bar" 'Shift record|x' rec-pinned record shift-comment o/r#27
rec_expect deny "record: a verdict must start with Verdict:" "$shift_text" rec-pinned record verdict-comment o/r#5
rec_expect deny "record: an empty body is refused" '' rec-pinned record shift-comment o/r#27
check "record: refused records write nothing to the registry" reg_same "$recreg" "$before"

# Validation: a body is checked by the reader's rules before the post (shift-record.md, "Validation").
# Each variant below edits the valid record of rec-pinned. Lines are inserted before the end marker,
# which is the last line of a valid record.
rpb=$(rec_body rec-pinned)
rec_expect allow "validate: a complete record of the caller's slice is allowed" "$rpb" rec-pinned record shift-comment o/r#27
rec_expect deny "validate: a last line cut short is refused" \
  "$(sed '/^child /s/ | rec-fresh | launching$//' <<<"$rpb")" rec-pinned record shift-comment o/r#27
rec_expect deny "validate: a record truncated before its Baseline line is refused" "$(sed '/^Baseline/,$d' <<<"$rpb")" rec-pinned record shift-comment o/r#27
rec_expect deny "validate: a record without its Shift line is refused" "$(sed '/^Shift: /d' <<<"$rpb")" rec-pinned record shift-comment o/r#27
rec_expect deny "validate: a shift id that is a word, not an id, is refused" "$(sed '/^Shift: /s/.*/Shift: typo/' <<<"$rpb")" rec-pinned record shift-comment o/r#27
rec_expect deny "validate: a shift id of 12 characters with uppercase hex is refused" "$(sed '/^Shift: /s/.*/Shift: 0123456789AB/' <<<"$rpb")" rec-pinned record shift-comment o/r#27
rec_expect deny "validate: a shift id of 11 hex characters is refused" "$(sed '/^Shift: /s/.*/Shift: 0123456789a/' <<<"$rpb")" rec-pinned record shift-comment o/r#27
rec_expect allow "validate: a shift id of 12 lowercase hex characters is allowed" "$(sed '/^Shift: /s/.*/Shift: 0123456789ab/' <<<"$rpb")" rec-pinned record shift-comment o/r#27
rec_expect allow "validate: a legacy shift id, the written timestamp, is allowed" "$(sed '/^Shift: /s/.*/Shift: 2026-11-29T14:20:00+01:00/' <<<"$rpb")" rec-pinned record shift-comment o/r#27
rec_expect deny "validate: a record without its Generation line is refused" "$(sed '/^Generation: 1$/d' <<<"$rpb")" rec-pinned record shift-comment o/r#27
rec_expect deny "validate: a milestone other than the slice is refused" "$(sed '1s/slice M1/slice M2/' <<<"$rpb")" rec-pinned record shift-comment o/r#27
rec_expect deny "validate: a timestamp without an offset is refused" "$(sed '1s/+01:00$//' <<<"$rpb")" rec-pinned record shift-comment o/r#27
rec_expect deny "validate: an Active coordinator other than the caller is refused" "$(rec_body rec-fresh)" rec-pinned record shift-comment o/r#27
rec_expect deny "validate: a free text line is refused" "$(sed '/^End of shift record/i Notice | not a record line' <<<"$rpb")" rec-pinned record shift-comment o/r#27
rec_expect deny "validate: a policy line after a ledger line is refused" \
  "$(sed '/^End of shift record/i Holds: M1 | reason | operator | 2026-11-29 | release' <<<"$rpb")" rec-pinned record shift-comment o/r#27
rec_expect allow "validate: a Lanes line between the header and the ledger is allowed" \
  "$(sed '/^child /i Lanes: host-a / lane-1 | verified | 2026-11-29T14:30:00+01:00 | probe task-1' <<<"$rpb")" rec-pinned record shift-comment o/r#27
rec_expect deny "validate: a Lanes line with an unknown status is refused" \
  "$(sed '/^child /i Lanes: host-a / lane-1 | maybe | 2026-11-29T14:30:00+01:00 | probe' <<<"$rpb")" rec-pinned record shift-comment o/r#27
rec_expect deny "validate: a child line with an unknown state is refused" "$(sed '/^child /s/| launching$/| sleeping/' <<<"$rpb")" rec-pinned record shift-comment o/r#27
rec_expect allow "validate: a PR line is allowed" "$(sed '/^End of shift record/i pr | #5 | rec-pinned | rec-pinned' <<<"$rpb")" rec-pinned record shift-comment o/r#27
rec_expect deny "validate: a PR line with no number is refused" "$(sed '/^End of shift record/i pr | five | rec-pinned | rec-pinned' <<<"$rpb")" rec-pinned record shift-comment o/r#27
rec_expect allow "validate: a task line with a verified fingerprint is allowed" \
  "$(sed "/^End of shift record/i task | t-1 -> t-2 | Title | verified sha256:$(printf 'c%.0s' {1..64})" <<<"$rpb")" rec-pinned record shift-comment o/r#27
rec_expect deny "validate: a task line with a short fingerprint is refused" \
  "$(sed '/^End of shift record/i task | t-1 -> t-2 | Title | verified sha256:abc' <<<"$rpb")" rec-pinned record shift-comment o/r#27
rec_expect deny "validate: a Takeover complete line that names another thread is refused" \
  "$(sed '/^Baseline/a Takeover complete: rec-other 2026-11-29T14:30:00+01:00' <<<"$rpb")" rec-pinned record shift-comment o/r#27
rec_expect allow "validate: a Takeover complete line that names the Active coordinator is allowed" \
  "$(sed '/^Baseline/a Takeover complete: rec-pinned 2026-11-29T14:30:00+01:00' <<<"$rpb")" rec-pinned record shift-comment o/r#27
rec_expect deny "validate: a Handoff line with an unknown mode is refused" \
  "$(sed '/^Baseline/a Handoff: HM-1 | sideways | open | 2026-11-29T14:30:00+01:00' <<<"$rpb")" rec-pinned record shift-comment o/r#27
rec_expect allow "validate: a Handoff line in the open state is allowed" \
  "$(sed '/^Baseline/a Handoff: HM-1 | soft | open | 2026-11-29T14:30:00+01:00' <<<"$rpb")" rec-pinned record shift-comment o/r#27
rec_expect allow "validate: a final record with Shift ended is allowed" \
  "$(sed '/^End of shift record/i Shift ended: 2026-11-29T15:00:00+01:00' <<<"$rpb")" rec-pinned record shift-comment o/r#27
rec_expect deny "validate: Shift ended with a Rotation pending line is refused" \
  "$(sed '/^Baseline/a Rotation pending: generation 2 since 2026-11-29T14:30:00+01:00; triggers runtime; state waiting' <<<"$rpb" | sed '/^End of shift record/i Shift ended: 2026-11-29T15:00:00+01:00')" \
  rec-pinned record shift-comment o/r#27

# The end marker: the last line of every shift record. A record cut short before it is refused, and
# nothing may follow it.
rec_expect deny "end: a record without its end marker is refused (truncated)" "$(sed '$d' <<<"$rpb")" rec-pinned record shift-comment o/r#27
rec_expect deny "end: a record cut after a ledger line, before the marker, is refused" \
  "$(sed '$d' <<<"$rpb" | sed '/^child /a pr | #5 | rec-pinned | rec-pinned')" rec-pinned record shift-comment o/r#27
rec_expect deny "end: a line after the end marker is refused" "$(printf '%s\nchild | none | key-2 | 27 | host-a | PR #none | rec-pinned | launching\n' "$rpb")" rec-pinned record shift-comment o/r#27
rec_expect deny "end: a second end marker is refused" "$(printf '%s\nEnd of shift record\n' "$rpb")" rec-pinned record shift-comment o/r#27

# Verdicts: the header lines of blind-review section 5, and a Tuple that names this PR.
rec_expect allow "validate: a verdict with its record lines is allowed" "$verdict_text" rec-pinned record verdict-comment o/r#5
rec_expect deny "validate: a verdict without its Read scope line is refused" \
  "$(sed '/^Read scope/d' <<<"$verdict_text")" rec-pinned record verdict-comment o/r#5
rec_expect deny "validate: a verdict whose Tuple names another PR is refused" \
  "$(sed 's/^Tuple: 5 /Tuple: 6 /' <<<"$verdict_text")" rec-pinned record verdict-comment o/r#5
rec_expect deny "validate: a verdict with a short base OID is refused" \
  "$(sed "s/^Tuple: 5 $oid_a/Tuple: 5 abc/" <<<"$verdict_text")" rec-pinned record verdict-comment o/r#5
rec_expect deny "validate: a Reviewer line without its route is refused" \
  "$(sed 's/ (route)$//' <<<"$verdict_text")" rec-pinned record verdict-comment o/r#5
rec_expect deny "validate: a Severity bar line without its source is refused" \
  "$(sed 's/ (source: default)$//' <<<"$verdict_text")" rec-pinned record verdict-comment o/r#5
rec_expect deny "validate: an unknown verdict word is refused" \
  "$(sed 's/^Verdict: APPROVE/Verdict: MAYBE/' <<<"$verdict_text")" rec-pinned record verdict-comment o/r#5

# The posted verdict carries the public label only (issue #34). The launch route is validated as
# part of the private brief line, then removed before the post; nothing else in the body changes.
: >"$ghbody"
rec_expect allow "public34: a verdict whose Reviewer line carries a route is accepted" "$verdict_text" rec-pinned record verdict-comment o/r#5
check "public34: the posted Reviewer line is the public label, with no route" grep -q -x -F -- 'Reviewer: p / m / e' "$ghbody"
check "public34: no launch route reaches the PR" bash -c "! grep -q -F -- '(route)' '$ghbody'"
check "public34: the rest of the verdict is posted unchanged" cmp -s "$ghbody" <(sed 's/ (route)$//' <<<"$verdict_text")
rec_expect deny "public34: a Reviewer line with two route groups is refused" \
  "$(sed 's/ (route)$/ (route) (second)/' <<<"$verdict_text")" rec-pinned record verdict-comment o/r#5

# BLOCKED: the prescribed forms of blind-review section 0, which name no snapshot when none was read.
# A BLOCKED posted after an APPROVE for the same tuple is accepted; readers then take the newest.
blocked_text=$(printf '%s\n' "Verdict: BLOCKED" "Tuple: 5 $oid_a..$oid_b" "Reviewer: p / m / e (route)" \
  "Severity bar: MED (source: default)" "Read scope: snapshot unavailable" "snapshot missing")
: >"$ghbody"
rec_expect allow "blocked: an APPROVE for the tuple is posted first" "$verdict_text" rec-pinned record verdict-comment o/r#5
rec_expect allow "blocked: a BLOCKED after an APPROVE for the same tuple is accepted" "$blocked_text" rec-pinned record verdict-comment o/r#5
check "blocked: the BLOCKED record is the newest verdict posted" \
  bash -c "grep '^Verdict:' '$ghbody' | tail -1 | grep -qx 'Verdict: BLOCKED'"
rec_expect allow "blocked: the snapshot-changed form (the snapshot root named) is accepted" \
  "$(sed 's/^Read scope: .*/Read scope: snapshot \/snap\/pinned-5; .git reads: none/' <<<"$blocked_text")" rec-pinned record verdict-comment o/r#5
rec_expect deny "blocked: a BLOCKED without its Reviewer line is refused" "$(sed '/^Reviewer/d' <<<"$blocked_text")" rec-pinned record verdict-comment o/r#5
rec_expect deny "blocked: a BLOCKED with an unknown read scope is refused" \
  "$(sed 's/^Read scope: .*/Read scope: somewhere/' <<<"$blocked_text")" rec-pinned record verdict-comment o/r#5
rec_expect deny "blocked: the unavailable form is refused for an APPROVE" \
  "$(sed 's/^Verdict: BLOCKED/Verdict: APPROVE/' <<<"$blocked_text")" rec-pinned record verdict-comment o/r#5

carry=$(printf '%s\n' "Verdict: CARRY_FORWARD" "Tuple: 5 $oid_b..$oid_a" \
  "From: $oid_a..$oid_b, APPROVE comment https://example.invalid/c/1" "Classification: MECHANICAL_CARRY_FORWARD" \
  "Evidence: p1 p2; base delta paths: docs/x.md" "Recorded by: rec-pinned")
# The carry-forward record names the tuple oid_b..oid_a, so this registry holds a carry entry for that tuple.
carry_val_rev=$tmp/carry-validate-reviews.json
jq --arg a "$oid_a" --arg b "$oid_b" '. + {"carry-val-5": {"snapshot_root": "/snap/carry-val", "pr": "o/r#5", "coordinator": "rec-pinned", "base": $b, "head": $a}}' "$recrev" >"$carry_val_rev"
REC_REVIEWS=$carry_val_rev rec_expect allow "validate: a carry-forward record with its six lines is allowed" "$carry" rec-pinned record verdict-comment o/r#5
REC_REVIEWS=$carry_val_rev rec_expect deny "validate: a carry-forward record with an extra line is refused" "$(printf '%s\nextra\n' "$carry")" \
  rec-pinned record verdict-comment o/r#5

# A posted CARRY_FORWARD readback allows the teardown (orchestrate step 4): the record posts while its
# carry-pr entry is registered, then `review remove carry-pr-<n>`, which the readback precedes, takes the
# entry, and the record is refused from then on.
carry_rev=$tmp/carry-reviews.json
# rev-pinned-5 (another entry for o/r#5 by the same coordinator) is dropped from the copy, so the PR is
# authorized by the carry-pr entry alone and the refusal after the teardown is not due to another entry.
jq --arg a "$oid_a" --arg b "$oid_b" 'del(.["rev-pinned-5"]) + {"carry-pr-5": {"snapshot_root": "/snap/carry-5", "pr": "o/r#5", "coordinator": "rec-pinned", "base": $b, "head": $a}}' "$recrev" >"$carry_rev"
REC_REVIEWS=$carry_rev rec_expect allow "carry: the CARRY_FORWARD record posts while its carry-pr entry is registered" \
  "$carry" rec-pinned record verdict-comment o/r#5
REC_REVIEWS=$carry_rev rec_as rec-pinned review remove carry-pr-5 >/dev/null 2>&1
check "carry: the teardown after the readback removes the carry-pr entry" jq -e 'has("carry-pr-5") | not' "$carry_rev"
REC_REVIEWS=$carry_rev rec_expect deny "carry: the CARRY_FORWARD record is refused once the teardown took the entry" \
  "$carry" rec-pinned record verdict-comment o/r#5

# The review entries made by the review commands: `review add --pr` and `review snapshot --pr` each
# record the PR and the caller, and the verdict then follows the entry until `review remove`.
echo '{}' >"$prrev"
mkdir -p "$tmp/pr9-snap"
# The snapshot root that review add --pr names carries its tuple, as review snapshot writes it.
printf 'package_id=pr9-snap\nbase=%s\nhead=%s\n' "$oid_a" "$oid_b" >"$tmp/pr9-snap/.playbook-snapshot"
# The operator's thread is not a coordinator: it is the only caller that registers a PR review, and it
# names the coordinator with --for. Its thread id is in no registry.
pr_as() {
  local thread=$1
  shift
  env -i PATH="$recbin:$PATH" HOME="$home" PLAYBOOK_COORDINATOR_REGISTRY="$recreg" \
    PLAYBOOK_REVIEW_REGISTRY="$prrev" T3CODE_THREAD_ID="$thread" \
    bash "$hooks/playbook-registry.sh" "$@"
}
check "review add --pr: the operator registers a reviewer for a coordinator's PR" \
  pr_as rec-operator review add rev-pr9 "$tmp/pr9-snap" --pr o/r#9 --for rec-pinned
check "review add --pr: the entry records the PR, the coordinator and the snapshot's tuple" \
  jq -e --arg a "$oid_a" --arg b "$oid_b" '.["rev-pr9"] | .pr == "o/r#9" and .coordinator == "rec-pinned" and .snapshot_root != null and .base == $a and .head == $b' "$prrev"
check "review snapshot --pr: the operator's snapshot records the PR, the coordinator and the exact tuple" \
  bash -c "snap11=\$(env -i PATH='$PATH' HOME='$home' PLAYBOOK_COORDINATOR_REGISTRY='$recreg' PLAYBOOK_REVIEW_REGISTRY='$prrev' T3CODE_THREAD_ID=rec-operator bash '$hooks/playbook-registry.sh' review snapshot --pr o/r#11 --for rec-fresh rev-snap11 '$src' '$snap_base' '$snap_head') && test -d \"\$snap11\" && jq -e --arg a '$snap_base' --arg b '$snap_head' '.[\"rev-snap11\"] | .pr == \"o/r#11\" and .coordinator == \"rec-fresh\" and .base == \$a and .head == \$b' '$prrev' >/dev/null"
refuses "review add --pr: a PR that is not owner/repo#number is refused" \
  pr_as rec-operator review add rev-pr10 "$tmp/pr9-snap" --pr o/r --for rec-pinned
refuses "review add --pr: a registration with --pr and no caller is refused" \
  pr_as "" review add rev-pr12 "$tmp/pr9-snap" --pr o/r#12 --for rec-pinned
check "review add without --pr: the entry names no PR, so it authorizes no verdict" \
  bash -c "env -i PATH='$PATH' HOME='$home' PLAYBOOK_COORDINATOR_REGISTRY='$recreg' PLAYBOOK_REVIEW_REGISTRY='$prrev' T3CODE_THREAD_ID=rec-fresh bash '$hooks/playbook-registry.sh' review add rev-plain9 '$tmp/pr9-snap' && jq -e '.[\"rev-plain9\"] | has(\"pr\") | not' '$prrev' >/dev/null"
pr9_verdict=$(sed 's/^Tuple: 5 /Tuple: 9 /' <<<"$verdict_text")
REC_REVIEWS=$prrev rec_expect allow "review add --pr: the verdict on the registered PR is allowed" "$pr9_verdict" rec-pinned record verdict-comment o/r#9
pr_as rec-operator review remove rev-pr9 >/dev/null
REC_REVIEWS=$prrev rec_expect deny "review add --pr: the verdict is refused once the entry is removed" "$pr9_verdict" rec-pinned record verdict-comment o/r#9

# No self-registered review: a coordinator never registers a PR review, in any state and in either form,
# so it cannot authorize its own verdict. Its own entries are unchanged by the refusals.
pr_as rec-operator review add rev-pr9 "$tmp/pr9-snap" --pr o/r#9 --for rec-pinned >/dev/null
cp "$prrev" "$tmp/prrev-before.json"
refuses "self-registration: a coordinator's review add --pr for its own verdict is refused" \
  pr_as rec-pinned review add rev-self9 "$tmp/pr9-snap" --pr o/r#9 --for rec-pinned
refuses "self-registration: a coordinator's review snapshot --pr for its own verdict is refused" \
  pr_as rec-fresh review snapshot --pr o/r#11 --for rec-fresh rev-self11 "$src" "$snap_base" "$snap_head"
refuses "self-registration: a draining coordinator cannot register a PR review either" \
  pr_as rec-drain review add rev-self-d "$tmp/pr9-snap" --pr o/r#9 --for rec-drain
check "self-registration: the refused registrations write no entry and change nothing" \
  bash -c "cmp -s '$prrev' '$tmp/prrev-before.json'"
refuses "self-registration: a PR review must name its coordinator with --for" \
  pr_as rec-operator review add rev-nofor "$tmp/pr9-snap" --pr o/r#9
refuses "self-registration: --for names a thread that is not a registered coordinator" \
  pr_as rec-operator review add rev-ghost "$tmp/pr9-snap" --pr o/r#9 --for not-a-coordinator
refuses "self-registration: --for without --pr is refused" \
  pr_as rec-operator review add rev-for-only "$tmp/pr9-snap" --for rec-pinned
mkdir -p "$tmp/untupled-snap"
refuses "self-registration: a snapshot root with no tuple cannot carry a PR review" \
  pr_as rec-operator review add rev-untupled "$tmp/untupled-snap" --pr o/r#9 --for rec-pinned
check "self-registration: a root with no tuple writes no entry" \
  bash -c "! jq -e 'has(\"rev-untupled\")' '$prrev' >/dev/null"

# Tuple binding: a verdict whose head or base differs from the registered entry is refused, and the
# entry authorizes the one exact tuple. PR 9 is registered again above, for oid_a..oid_b (the snapshot's
# own tuple).
oid_c=$(printf 'c%.0s' {1..40})
: >"$ghlog"
REC_REVIEWS=$prrev rec_expect deny "tuple: a verdict on the same PR with another head is refused" \
  "$(sed "s/^Tuple: 9 .*/Tuple: 9 $oid_a..$oid_c/" <<<"$pr9_verdict")" rec-pinned record verdict-comment o/r#9
REC_REVIEWS=$prrev rec_expect deny "tuple: a verdict on the same PR with another base is refused" \
  "$(sed "s/^Tuple: 9 .*/Tuple: 9 $oid_c..$oid_b/" <<<"$pr9_verdict")" rec-pinned record verdict-comment o/r#9
check "tuple: the refused tuple verdicts post no PR comment" bash -c "! grep -q 'pr comment' '$ghlog'"
REC_REVIEWS=$prrev rec_expect allow "tuple: the verdict on the exact registered base and head is allowed" \
  "$pr9_verdict" rec-pinned record verdict-comment o/r#9

# Verdict before teardown: the post needs the review entry, so it runs while the entry exists, and a
# verdict is refused once `review remove` has taken the entry. Each case starts from its own copy.
cp "$recseed" "$recreg"
ord_rev=$tmp/order-reviews.json
cp "$recrev" "$ord_rev"
: >"$ghlog"
REC_REVIEWS=$ord_rev rec_expect allow "order: the verdict posts while its review entry exists" "$verdict_text" rec-pinned record verdict-comment o/r#5
check "order: the post ran while the entry was still registered" jq -e 'has("rev-pinned-5")' "$ord_rev"
REC_REVIEWS=$ord_rev rec_as rec-pinned review remove rev-pinned-5 >/dev/null 2>&1
check "order: the removal took the entry" jq -e 'has("rev-pinned-5") | not' "$ord_rev"
REC_REVIEWS=$ord_rev rec_expect deny "order: the verdict is refused once the removal took the entry" "$verdict_text" rec-pinned record verdict-comment o/r#5
check "order: only the first verdict reached gh" test "$(grep -c 'pr comment' "$ghlog")" -eq 1

# Lock order: a verdict takes the reviews lock second. While a live writer holds it, the verdict waits,
# is refused, posts nothing, and releases the coordinators lock it took first.
rl_rev=$tmp/lock-reviews.json
cp "$recrev" "$rl_rev"
mkdir "$rl_rev.lock"
printf '%s %s\n' "$$" "$(date +%s)" >"$rl_rev.lock/owner"
: >"$ghlog"
REC_REVIEWS=$rl_rev rec_expect deny "lock: a verdict is refused while a live writer holds the reviews lock" "$verdict_text" rec-pinned record verdict-comment o/r#5
rm -rf "$rl_rev.lock"
check "lock: the refused verdict posted nothing" bash -c "! grep -q 'pr comment' '$ghlog'"
check "lock: the refused verdict released the coordinators lock it had taken" test ! -d "$recreg.lock"

# Concurrent removal: a verdict holds the reviews lock from its entry check to its post. A `review
# remove` started during the post waits for that lock, so the post still finds the entry. The fake gh
# sleeps while the removal waits, then records whether the entry is still there when it posts.
race_rev=$tmp/race-reviews.json
race_reg=$tmp/race-records.json
race_bin=$tmp/racebin
race_seen=$tmp/race-seen.txt
mkdir -p "$race_bin"
cp "$recseed" "$race_reg"
cp "$recrev" "$race_rev"
: >"$race_seen"
# The fake gh is synchronized, not timed: it touches $race_entered when the post reaches it, then
# blocks until the test touches $race_release. A release that never comes records "timeout", which
# fails the post's check; the post never proceeds on its own.
race_entered=$tmp/race-entered
race_release=$tmp/race-release
rm -f "$race_entered" "$race_release"
cat >"$race_bin/gh" <<SH
#!/usr/bin/env bash
if [ "\$1 \$2" = "pr view" ]; then
  echo '{"labels":[]}'
  exit 0
fi
cat >/dev/null
: >"$race_entered"
waited=0
until [ -e "$race_release" ]; do
  if [ "\$waited" -ge 300 ]; then echo timeout >>"$race_seen"; echo "https://example.invalid/comment/2"; exit 0; fi
  sleep 0.1
  waited=\$((waited + 1))
done
if jq -e 'has("rev-pinned-5")' "$race_rev" >/dev/null 2>&1; then echo present >>"$race_seen"; else echo gone >>"$race_seen"; fi
echo "https://example.invalid/comment/2"
SH
chmod +x "$race_bin/gh"
(printf '%s\n' "$verdict_text" | env -i PATH="$race_bin:$PATH" HOME="$home" PLAYBOOK_COORDINATOR_REGISTRY="$race_reg" \
  PLAYBOOK_REVIEW_REGISTRY="$race_rev" T3CODE_THREAD_ID=rec-pinned bash "$hooks/playbook-registry.sh" \
  record verdict-comment o/r#5 >/dev/null 2>&1; echo $? >"$tmp/race-rc") &
race_pid=$!
race_entered_ok=0
for _ in $(seq 100); do
  if [ -e "$race_entered" ]; then race_entered_ok=1; break; fi
  sleep 0.1
done
check "race: the post reached gh while it held the reviews lock" \
  bash -c 'test "$1" = 1 && test -d "$2.lock"' _ "$race_entered_ok" "$race_rev"
race_rm_rc=0
race_rm_out=$tmp/race-rm-rc
rm -f "$race_rm_out"
(env -i PATH="$PATH" HOME="$home" PLAYBOOK_COORDINATOR_REGISTRY="$race_reg" PLAYBOOK_REVIEW_REGISTRY="$race_rev" \
  bash "$hooks/playbook-registry.sh" review remove rev-pinned-5 >/dev/null 2>&1; echo $? >"$race_rm_out") &
race_rm_pid=$!
# The removal runs while the post is held. It must not finish: it needs the reviews lock.
sleep 1
check "race: review remove has not finished while the post is held" \
  bash -c 'test ! -e "$1" && kill -0 "$2"' _ "$race_rm_out" "$race_rm_pid"
touch "$race_release"
wait "$race_pid"
wait "$race_rm_pid"
race_rm_rc=$(cat "$race_rm_out" 2>/dev/null || echo missing)
check "race: the verdict posted while the entry was still registered" grep -q -x -F -- present "$race_seen"
check "race: the verdict exits 0" test "$(cat "$tmp/race-rc")" = 0
check "race: the removal waited for the post and then succeeded" test "$race_rm_rc" = 0
check "race: the entry is gone after the removal, and no lock is left held" \
  bash -c "jq -e 'has(\"rev-pinned-5\") | not' '$race_rev' >/dev/null && test ! -d '$race_rev.lock' && test ! -d '$race_reg.lock'"

# Doc-order pins. before <file> <first> <second>: the first line holding <first> comes before the first
# line holding <second>. A string with no line fails.
before() {
  local a b
  a=$(grep -n -F -m1 -- "$2" "$1" | cut -d: -f1)
  b=$(grep -n -F -m1 -- "$3" "$1" | cut -d: -f1)
  [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]
}
check "order doc: the orchestrate review flow posts the verdict before the reviewer's teardown" \
  before "$skill" 'Post every verdict with' 'comes after this post and its readback'
check "order doc: the orchestrate step 6 teardown follows the posted and read-back verdict" \
  grep -q -F -- 'after the final verdict is posted and read back (step 4), never before' "$skill"
check "order doc: the carry-forward entry is removed after its record is posted" \
  before "$skill" 'then post the record with `record verdict-comment`' 'review remove carry-pr-<n>'
check "order doc: blind-review tears the reviewer down after the post and its readback" \
  grep -q -F -- 'Teardown** after the coordinator has posted the final verdict and read it back (section 5)' "$bb"
check "order doc: blind-review removes the snapshot only after the posted verdict" \
  grep -q -F -- 'the snapshot is removed only after that verdict is posted and read back (section 5)' "$bb"
check "order doc: the README says a verdict needs its entry, so the teardown comes after the post" \
  grep -q -F -- 'after its verdict is posted and read back: `record verdict-comment` refuses a PR whose review entry is gone.' "$readme"
check "order doc: the README records the reviews lock taken second for a verdict" \
  grep -q -F -- 'so `review remove` waits for the post or is refused and cannot delete the entry in between' "$readme"
check "order doc: the old teardown-before-post sentence is gone from orchestrate" \
  bash -c "! grep -q -F -- 'Then tear the reviewer down with the matching command' '$skill'"
check "order doc: the old teardown-before-post sentence is gone from blind-review" \
  bash -c "! grep -q -F -- 'after the final verdict (section 4a), once the reviewer has finished' '$bb'"
check "order doc: the old snapshot sentence is gone from blind-review" \
  bash -c "! grep -q -F -- 'and the snapshot is removed after it.' '$bb'"

# One-time migration of a live record written before the end marker (shift-record.md, "Migration").
check "migrate: a valid pre-marker record is migrated once, by a copy" \
  grep -q -F -- 'is migrated once, and only by copying it.' "$shr"
check "migrate: the copy keeps every line unchanged and ends with the end marker" \
  grep -q -F -- 'ends with `End of shift record` as its last line.' "$shr"
check "migrate: a copy that changes any other line is not a migration" \
  grep -q -F -- 'A copy that changes any other line is not a migration' "$shr"
check "migrate: a reader never accepts an unmarked record, whatever its other lines say" \
  grep -q -F -- 'a reader never accepts an unmarked record, whatever its other lines say' "$shr"
check "migrate: a pre-marker record with its renewal fields is not repaired by the legacy repair" \
  grep -q -F -- 'is not repaired here: it is migrated by a copy' "$shr"
check "migrate: the orchestrate startup names the one-time migration and the unmarked original" \
  grep -q -F -- 'migrated once: the operator, or the coordinator through `record shift-comment`, posts a copy' "$skill"
check "migrate: the orchestrate startup says readers never accept the unmarked original" \
  grep -q -F -- 'Readers never accept the unmarked original' "$skill"

# The size bound: a body over 65536 bytes is refused before any lock is taken, and nothing is posted.
{ printf 'Shift record | slice M1 | written x\n'; head -c 70000 /dev/zero | tr '\0' a; } >"$tmp/big-body.txt"
: >"$ghlog"
big_rc=0
rec_as rec-pinned record shift-comment o/r#27 <"$tmp/big-body.txt" >/dev/null 2>"$tmp/big-err" || big_rc=$?
check "size: a body over 65536 bytes is refused" test "$big_rc" -ne 0
check "size: an oversize body posts nothing" test ! -s "$ghlog"

# The lock covers the check and the post. A coordinator drained or retired while a record waits for
# the lock is refused on the state it reads under the lock, and the record posts nothing.
race_case() {
  local name=$1 filter=$2 race_pid race_rc
  cp "$recseed" "$recreg"
  : >"$ghlog"
  mkdir "$recreg.lock"
  printf '%s %s\n' "$$" "$(date +%s)" >"$recreg.lock/owner"
  (printf '%s\n' "$verdict_text" | rec_as rec-pinned record verdict-comment o/r#5 >/dev/null 2>"$tmp/race-err"; echo $? >"$tmp/race-rc") &
  race_pid=$!
  sleep 1
  jq "$filter" "$recreg" >"$recreg.next" && mv "$recreg.next" "$recreg"
  rm -rf "$recreg.lock"
  wait "$race_pid"
  race_rc=$(cat "$tmp/race-rc")
  check "$name: the record is refused" test "$race_rc" -ne 0
  check "$name: nothing is posted" bash -c "! grep -q 'pr comment' '$ghlog'"
}
race_case "race: drained while waiting" '.["rec-pinned"].state = "draining" | .["rec-pinned"].draining = true'
race_case "race: retired while waiting" '.["rec-pinned"].state = "retired" | .["rec-pinned"].retired_by = "retire"'

# Takeover, drain and retire take the same lock, so none can land inside a record's check and post.
cp "$recseed" "$recreg"
mkdir "$recreg.lock"
printf '%s %s\n' "$$" "$(date +%s)" >"$recreg.lock/owner"
rec_refuse "lock: a drain waits for the lock a record holds, and is refused" rec-pinned drain HM-9
rm -rf "$recreg.lock"
check "lock: the refused drain left the entry active" jq -e '.["rec-pinned"].state == "active"' "$recreg"

# A delayed live writer: its lock is older than the stamp rule ever allowed, but its owner is alive,
# so the lock is never broken. The drain is refused while the writer holds it, and the registry is
# unchanged, so nothing lands mid-post.
cp "$recseed" "$recreg"
sleep 120 &
live_w=$!
mkdir "$recreg.lock"
printf '%s %s %s\n' "$live_w" "$(($(date +%s) - 3600))" "$(awk '{print $22}' "/proc/$live_w/stat")" >"$recreg.lock/owner"
rec_refuse "lock: a drain is refused while a live writer holds a lock older than 30 seconds" rec-pinned drain HM-9
check "lock: the live writer's lock is still held" test -d "$recreg.lock"
check "lock: the drain during a live writer changed nothing" reg_same "$recreg" "$(cksum <"$recseed")"
kill "$live_w" 2>/dev/null || true
wait "$live_w" 2>/dev/null || true
rm -rf "$recreg.lock"

# A pid that is alive but has another start time is a reused pid: its lock is broken, and the drain
# goes through.
cp "$recseed" "$recreg"
mkdir "$recreg.lock"
printf '%s %s %s\n' "$$" "$(date +%s)" 1 >"$recreg.lock/owner"
check "lock: a reused pid's lock is broken, and the drain goes through" rec_as rec-pinned drain HM-9
check "lock: the drain took effect" jq -e '.["rec-pinned"].state == "draining"' "$recreg"

# Takeover carries the pins to the successor, so the successor cannot move the shift record. The
# other active entry on the slice would refuse the takeover, so this block removes it from its copy.
cp "$recseed" "$recreg"
jq 'del(.["rec-fresh"], .["rec-pinned"])' "$recseed" >"$recreg"
check "takeover: the candidate takes over from the draining shift" rec_as rec-cand takeover rec-drain HM-1
check "takeover: the successor inherits the repo, the shift issue and the slice" \
  jq -e '.["rec-cand"].record_repo == "o/r" and .["rec-cand"].shift_issue == 27 and .["rec-cand"].slice == "M1"' "$recreg"
rec_expect deny "takeover: the successor may not move the shift record to another issue" "$(rec_body rec-cand)" rec-cand record shift-comment o/r#28
rec_expect allow "takeover: the successor posts its shift record on the inherited issue" "$(rec_body rec-cand)" rec-cand record shift-comment o/r#27

# Guard: the coordinator's shell may carry only that form, and the pins are read from its entry.
sh_ok="echo 'Shift record | slice M1 | written 2026-11-29T14:20:00+01:00' | playbook-registry.sh record shift-comment"
vd_ok="echo 'Verdict: APPROVE' | playbook-registry.sh record verdict-comment"
RG_FRESH=(PLAYBOOK_COORDINATOR_REGISTRY="$recguard" T3CODE_THREAD_ID=rec-fresh)
RG_PIN=(PLAYBOOK_COORDINATOR_REGISTRY="$recguard" T3CODE_THREAD_ID=rec-pinned)
RG_DRAIN=(PLAYBOOK_COORDINATOR_REGISTRY="$recguard" T3CODE_THREAD_ID=rec-drain)
RG_CAND=(PLAYBOOK_COORDINATOR_REGISTRY="$recguard" T3CODE_THREAD_ID=rec-cand)
RG_RET=(PLAYBOOK_COORDINATOR_REGISTRY="$recguard" T3CODE_THREAD_ID=rec-ret)
RG_NOSLICE=(PLAYBOOK_COORDINATOR_REGISTRY="$recguard" T3CODE_THREAD_ID=rec-noslice)
expect_deny "guard record: an unpinned coordinator may not post its shift record" "$COORD" \
  "$(bash_call "$sh_ok o/r#27")" "${RG_FRESH[@]}"
expect_deny "guard record: an unpinned coordinator may not post a verdict" "$COORD" \
  "$(bash_call "$vd_ok o/r#5")" "${RG_FRESH[@]}"
expect_deny "guard record: an entry with no slice may not post its shift record" "$COORD" \
  "$(bash_call "$sh_ok o/r#27")" "${RG_NOSLICE[@]}"
expect_allow "guard record: the pinned coordinator posts its shift record on the pinned issue" "$COORD" \
  "$(bash_call "$sh_ok o/r#27")" "${RG_PIN[@]}"
expect_deny "guard record: the pinned coordinator may not post on another issue" "$COORD" \
  "$(bash_call "$sh_ok o/r#28")" "${RG_PIN[@]}"
expect_deny "guard record: the pinned coordinator may not post on another repo" "$COORD" \
  "$(bash_call "$sh_ok o/other#27")" "${RG_PIN[@]}"
expect_deny "guard record: a verdict may not go to another repo" "$COORD" \
  "$(bash_call "$vd_ok o/other#5")" "${RG_PIN[@]}"
expect_allow "guard record: a verdict on the pinned repo passes the guard (the registry checks the review entry)" "$COORD" \
  "$(bash_call "$vd_ok o/r#5")" "${RG_PIN[@]}"
expect_allow "guard record: a draining coordinator posts its shift record on the pinned issue" "$COORD" \
  "$(bash_call "$sh_ok o/r#27")" "${RG_DRAIN[@]}"
expect_deny "guard record: a draining coordinator may not post on another issue" "$COORD" \
  "$(bash_call "$sh_ok o/r#28")" "${RG_DRAIN[@]}"
expect_deny "guard record: a draining coordinator may not post a verdict" "$COORD" \
  "$(bash_call "$vd_ok o/r#5")" "${RG_DRAIN[@]}"
expect_deny "guard record: a candidate may not record" "$COORD" \
  "$(bash_call "$sh_ok o/r#27")" "${RG_CAND[@]}"
expect_deny "guard record: a retired coordinator may not record" "$COORD" \
  "$(bash_call "$sh_ok o/r#27")" "${RG_RET[@]}"
expect_deny "guard pin: a coordinator may not pin its own record target" "$COORD" \
  "$(bash_call 'playbook-registry.sh coordinator pin rec-fresh M1 o/r#27')" "${RG_FRESH[@]}"
expect_deny "guard pin: a coordinator may not pin another entry" "$COORD" \
  "$(bash_call 'playbook-registry.sh coordinator pin rec-cand M1 o/r#27')" "${RG_PIN[@]}"
expect_deny "guard pin: a draining coordinator may not pin" "$COORD" \
  "$(bash_call 'playbook-registry.sh coordinator pin rec-drain M1 o/r#27')" "${RG_DRAIN[@]}"
expect_deny "guard record: an unknown kind is refused" "$COORD" \
  "$(bash_call 'playbook-registry.sh record merge o/r#5')" "${RG_PIN[@]}"
expect_deny "guard record: a record without a target is refused" "$COORD" \
  "$(bash_call 'playbook-registry.sh record shift-comment')" "${RG_PIN[@]}"
expect_deny "guard record: a target without a number is refused" "$COORD" \
  "$(bash_call "$sh_ok o/r")" "${RG_PIN[@]}"
expect_deny "guard record: issue 0 is refused" "$COORD" \
  "$(bash_call "$sh_ok o/r#0")" "${RG_PIN[@]}"
expect_deny "guard record: a target with a trailing character is refused" "$COORD" \
  "$(bash_call "$sh_ok o/r#27x")" "${RG_PIN[@]}"
expect_deny "guard record: a dot-dot owner is refused" "$COORD" \
  "$(bash_call "$sh_ok ../r#27")" "${RG_PIN[@]}"
expect_deny "guard record: a dot-dot repo is refused" "$COORD" \
  "$(bash_call "$sh_ok o/..#27")" "${RG_PIN[@]}"
expect_deny "guard record: a glob in the target is refused" "$COORD" \
  "$(bash_call "$sh_ok o/*#27")" "${RG_PIN[@]}"
expect_deny "guard record: an expansion in the target is refused" "$COORD" \
  "$(bash_call "$sh_ok o/r#\$N")" "${RG_PIN[@]}"
expect_deny "guard record: a command substitution in the target is refused" "$COORD" \
  "$(bash_call 'echo "Shift record | x" | playbook-registry.sh record shift-comment "$(echo o/r#27)"')" "${RG_PIN[@]}"
expect_deny "guard record: an extra option after the target is refused" "$COORD" \
  "$(bash_call "$sh_ok o/r#27 --body x")" "${RG_PIN[@]}"
expect_deny "guard record: a body file cannot be written for it" "$COORD" \
  "$(bash_call "echo 'Shift record | x' > $tmp/body.md")" "${RG_PIN[@]}"
expect_deny "guard record: a body file cannot be read into it" "$COORD" \
  "$(bash_call "playbook-registry.sh record shift-comment o/r#27 < $tmp/body.md")" "${RG_PIN[@]}"
for c in 'gh pr comment 5 --body "Verdict: APPROVE"' 'gh pr review 5 --approve' 'gh pr merge 5 --squash' \
  'gh pr edit 5 --title x' 'gh pr close 5'; do
  expect_deny "guard record: the shell keeps refusing $c" "$COORD" "$(bash_call "$c")" "${RG_PIN[@]}"
done
expect_allow "guard record: a thread not in the registry is not guarded here" "$COORD" \
  "$(bash_call "$sh_ok o/r#28")" PLAYBOOK_COORDINATOR_REGISTRY="$recguard" T3CODE_THREAD_ID=stranger

# Doc checks: the coordinator posts through the registry, the operator pins the target, a refused
# write is a kit gap, and a verdict is read back before any merge or handoff.
check "record docs: SKILL.md posts the shift record through the registry" \
  grep -q -F -- 'playbook-registry.sh record shift-comment' "$sk"
check "record docs: SKILL.md no longer posts the shift record with gh issue comment" \
  lacks 'gh issue comment <shift-issue>' "$sk"
check "record docs: SKILL.md posts every verdict through the registry, on every host" \
  grep -q -F -- 'on every host, whether or not the host has a PR comment capability' "$sk"
check "record docs: SKILL.md no longer lists the host PR comment capability as posting path (a)" \
  lacks '[(]a[)] through the host' "$sk"
check "record docs: asking the owner to disable a guard is never a recovery step" \
  grep -q -F -- 'Asking the owner to disable or bypass a guard is never a recovery step.' "$sk"
check "record docs: a write the guard refuses is reported as a kit gap" \
  grep -q -F -- 'a write the guard refuses is reported as a kit gap' "$sk"
check "record docs: the shift-record reference says how to write a record" \
  grep -q -F -- 'playbook-registry.sh record shift-comment' "$sr"
check "record docs: the final shift record is posted through the registry" \
  grep -q -F -- 'Post the final shift record with `playbook-registry.sh record shift-comment' "$rt"
check "record docs: the README host mapping names the registry form" \
  grep -q -F -- 'playbook-registry.sh record verdict-comment' "$readme"
check "record docs: the README registry table lists record" \
  grep -q -F -- '| `record shift-comment\|verdict-comment' "$readme"
check "host docs: no review or record target in the docs omits its host" \
  bash -c "! grep -rEq '(^|[^/])<owner>/<repo>#' '$here/../../README.md' '$here/../../skills/orchestrate' '$here/../../skills/blind-review'"
check "host docs: the orchestrate reviewer and verdict commands name the host" \
  grep -q -F -- 'review snapshot --pr <host>/<owner>/<repo>#<pr> --branch review/<pr>-<short-head>' "$here/../../skills/orchestrate/SKILL.md"
check "legacy docs: the README says a legacy pin refuses records until its host is confirmed once" \
  grep -q -F -- 'refuses every record, on every host, until the operator confirms its host once' "$readme"
check "pin docs: the README registry table lists coordinator pin, operator only" \
  grep -q -F -- '| `coordinator pin <thread-id> <slice> <host>/<owner>/<repo>#<shift-issue>`' "$readme"
check "pin docs: the shift-record reference gives the operator's pin command" \
  grep -q -F -- 'playbook-registry.sh coordinator pin <thread-id> <slice> <host>/<owner>/<repo>#<shift-issue>' "$sr"
check "pin docs: a coordinator never runs coordinator pin, and a refused record is reported" \
  grep -q -F -- 'A coordinator never runs `coordinator pin`' "$sr"
check "pin docs: SKILL.md says an unpinned shift waits on the operator and never bypasses the guard" \
  grep -q -F -- 'The operator pins it once, and the shift waits until it is pinned' "$sk"
check "pin docs: the startup enrolls the thread with its slice" \
  grep -q -F -- 'coordinator add "${PLAYBOOK_THREAD_ID:-$T3CODE_THREAD_ID}" <slice>' "$sk"
check "review docs: a verdict goes only to a PR this coordinator registered with --pr" \
  grep -q -F -- 'registered with `review snapshot --pr` or `review add --pr`' "$sk"
check "review docs: the slice label is not a condition of a verdict" \
  lacks 'carries the label' "$sk"
check "verify docs: nothing is enqueued, merged or handed off before the readback" \
  grep -q -F -- 'Nothing is enqueued, merged or handed off until that readback passes' "$sk"
check "verify docs: the shift-record verdict path names the readback that follows it" \
  grep -q -F -- 'the readback of section 4, step 4 follows it' "$sr"
check "end marker docs: the shift-record reference requires the End of shift record line" \
  grep -q -F -- 'End of shift record' "$sr"
check "issue 27: the shift record holds the handoff and the review ledger, with no file of either" \
  grep -q -F -- 'Neither has a file' "$sr"
check "publish-pr: section 3A reads the verdict comment again before publishing" \
  grep -q -F -- 'this section reads it again before publishing' "$cd_pub"

# ── Audited merge (#17): safe-cleanup accepts an audited squash or rebase, and nothing else ──
# Doc pins: the record format, its trusted-author rule and its checks are stated in the skill that
# reads them, and publish-pr writes the same record after its post-merge audit passes.
am_sc=$here/../../skills/safe-cleanup/SKILL.md
check "am17: the record's first line is exactly Merge audit: PASS, and publish-pr writes that line" \
  bash -c "grep -qx -F -- 'Merge audit: PASS' '$am_sc' && grep -q -F -- 'Merge audit: PASS' '$cd_pub'"
for line in 'PR: #<pr>' 'Method: <squash|rebase>' 'Head: <H>' 'Base: <P>' 'Landed: <M>' 'Tree: <T>'; do
  check "am17: the record format carries this line: $line" grep -qx -F -- "$line" "$am_sc"
done
check "am17: the record section is named Audited-merge record in safe-cleanup" \
  grep -qx -F -- '## Audited-merge record' "$am_sc"
check "am17: publish-pr points to that section by its name" \
  all_in '"Audited-merge record" section' "$cd_pub"
check "am17: the record is a PR comment, never a file" \
  all_in 'As a comment on the PR. Never as a file.' "$am_sc"
check "am17: the trusted-author rule is the one of publish-pr section 3A, check 1" \
  all_in 'Only a comment whose author passes the trusted-author rule of `publish-pr` section 3A, check 1' "$am_sc"
check "am17: safe-cleanup reads the PR state, head, landing, base and comments in one call" \
  all_in 'gh pr view <pr> -R <owner>/<repo> --json state,headRefOid,mergeCommit,baseRefName,comments' "$am_sc"
check "am17: publish-pr posts the record as a PR comment with the record on stdin" \
  all_in 'gh pr comment <pr> -R <owner>/<repo> --body-file -' "$cd_pub"
check "am17: publish-pr reads the comments back before it counts the record" \
  all_in 'gh pr view <pr> -R <owner>/<repo> --json comments' "$cd_pub"
check "am17: publish-pr posts the record only after the audit passes" \
  all_in 'Post the record only after the audit passes, never for a failed audit.' "$cd_pub"
check "am17: publish-pr section 7 posts a missing record before it closes PUBLISHED" \
  all_in 'if the PR has no trusted record for this `Landed`' "$cd_pub"
check "am17: the reference says a failed audit posts nothing" \
  all_in 'A failed audit posts nothing.' "$cd_pr_merge"
check "am17: the recomputed tree check runs from git, not from the record's text" \
  all_in 'git rev-parse <Landed>^{tree}' "$am_sc"
check "am17: the deletion is a compare-and-delete on the verified head" \
  all_in 'git update-ref --no-deref -d refs/heads/<branch> <Head>' "$am_sc"
check "am17: the merged-PR criterion alone deletes nothing for a non-ancestor tip" \
  all_in 'It deletes nothing by itself when the tip is not an ancestor of the default branch.' "$am_sc"
check "am17: the audited-merge criterion is the only deletion path for a non-ancestor tip" \
  all_in 'It is the only criterion that deletes a branch whose tip is not an ancestor of the default branch.' "$am_sc"
check "am17: the record's Head is bound to the expected tip from rule 2" \
  all_in 'expected tip from rule 2, the lease' "$am_sc"
check "am17: the audit-record checks run before any worktree is removed or branch deleted" \
  all_in 'Remove it with `git worktree remove <path>` before the next step.' "$am_sc"
check "am17: no skill names git branch -D, and the audited path never uses it" \
  lacks 'branch -D' "$am_sc" "$cd_pub" "$cd_pr_merge"
check "am17: publish-pr cleanup names the audited-merge criterion for a squash or rebase merge" \
  all_in 'the audited-merge criterion for a squash or rebase merge' "$cd_pub"

# Fixture: a real repository, run with the commands the record's checks name. The default branch
# lands a squash of pr (two files) and a rebase of rbpr (two commits onto that squash).
am_repo=$tmp/audited
git init -q -b main "$am_repo"
am_c() {
  GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid git -C "$am_repo" "$@"
}
am_is_ancestor() { git -C "$am_repo" merge-base --is-ancestor "$@"; }
am_not() { ! "$@"; }
am_branch_is() { [ "$(git -C "$am_repo" rev-parse --verify -q "refs/heads/$1" 2>/dev/null)" = "$2" ]; }
am_tree_eq() { [ "$(git -C "$am_repo" rev-parse "$1^{tree}")" = "$(git -C "$am_repo" rev-parse "$2^{tree}")" ]; }
am_squash_parent() { [ "$(git -C "$am_repo" rev-list --parents -n 1 "$am_squash")" = "$am_squash $am_base" ]; }
# Every landed commit has one parent: rev-list --parents prints only lines of exactly two OIDs.
am_one_parent_each() {
  [ "$(git -C "$am_repo" rev-list --parents "$am_squash..$am_rb_landed" | grep -cvE '^[0-9a-f]+ [0-9a-f]+$')" = 0 ]
}
echo base >"$am_repo/base.txt" && am_c add base.txt && am_c commit -q -m base
am_base=$(am_c rev-parse HEAD)
am_c checkout -q -b pr
echo one >"$am_repo/one.txt" && am_c add one.txt && am_c commit -q -m one
echo two >"$am_repo/two.txt" && am_c add two.txt && am_c commit -q -m two
am_head=$(am_c rev-parse HEAD)
am_c checkout -q main
echo one >"$am_repo/one.txt" && echo two >"$am_repo/two.txt" && am_c add one.txt two.txt && am_c commit -q -m "squash of pr"
am_squash=$(am_c rev-parse HEAD)
am_c update-ref refs/remotes/origin/main "$am_squash"
# A landed commit with other content, detached so no branch is left behind.
am_c checkout -q --detach "$am_base"
echo other >"$am_repo/other.txt" && am_c add other.txt && am_c commit -q -m other
am_other=$(am_c rev-parse HEAD)
am_c checkout -q main
# Squash: the ancestor rule refuses it, git branch -d refuses it, and the record's checks pass.
check "am17 fixture: the ancestor rule refuses the squashed head" \
  am_not am_is_ancestor "$am_head" origin/main
check "am17 fixture: git branch -d refuses the squashed branch, which is why the audited path exists" \
  am_not git -C "$am_repo" branch -d pr
check "am17 fixture: check 5, the landed squash is on the default branch" \
  am_is_ancestor "$am_squash" origin/main
check "am17 fixture: check 6, the squash has one parent, the recorded base" am_squash_parent
check "am17 fixture: check 7, the landed tree equals the head tree" \
  am_tree_eq "$am_squash" "$am_head"
check "am17 fixture: check 7 refuses a landed commit whose tree differs" \
  am_not am_tree_eq "$am_other" "$am_head"
check "am17 fixture: check 9 refuses a compare-and-delete against a value that is not the head" \
  am_not am_c update-ref -d refs/heads/pr "$am_squash"
check "am17 fixture: the refused delete keeps the branch at the head" \
  am_branch_is pr "$am_head"
check "am17 fixture: check 9 deletes the squashed branch by compare-and-delete on the head" \
  am_c update-ref -d refs/heads/pr "$am_head"
check "am17 fixture: the squashed branch is gone" \
  am_not git -C "$am_repo" rev-parse --verify -q refs/heads/pr
# Rebase: the approved series P..H is landed as P..M, one parent per commit, the same length and tree.
am_c checkout -q -b rbpr "$am_squash"
echo three >"$am_repo/three.txt" && am_c add three.txt && am_c commit -q -m three
echo four >"$am_repo/four.txt" && am_c add four.txt && am_c commit -q -m four
am_rb_head=$(am_c rev-parse HEAD)
am_c checkout -q main
# A rebase merge writes new commit objects: the committer date differs, so the SHAs differ too.
GIT_COMMITTER_DATE='2000-01-01T00:00:00Z' GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid \
  git -C "$am_repo" cherry-pick "$am_squash..$am_rb_head" >/dev/null
am_rb_landed=$(am_c rev-parse HEAD)
am_c update-ref refs/remotes/origin/main "$am_rb_landed"
check "am17 fixture: check 6, every rebased commit has exactly one parent" am_one_parent_each
check "am17 fixture: check 6, the landed series is as long as the approved one" \
  bash -c "[ \"\$(git -C '$am_repo' rev-list --count '$am_squash..$am_rb_head')\" = \"\$(git -C '$am_repo' rev-list --count '$am_squash..$am_rb_landed')\" ]"
check "am17 fixture: check 7, the rebased tip tree equals the head tree" \
  am_tree_eq "$am_rb_landed" "$am_rb_head"
check "am17 fixture: check 5, the rebased tip is on the default branch" \
  am_is_ancestor "$am_rb_landed" origin/main
check "am17 fixture: the ancestor rule refuses the rebased head" \
  am_not am_is_ancestor "$am_rb_head" origin/main
check "am17 fixture: check 9 deletes the rebased branch by compare-and-delete on the head" \
  am_c update-ref -d refs/heads/rbpr "$am_rb_head"

# ── Audited merge, fix round 1 (#17): the landing, the branch and a recoverable record ──
# Finding 3: the record is judged against the forge's own landing and default branch, read in the
# same call. The predicate is the one the skill writes; the fixtures run that exact text.
am_pr_filter='.state == "MERGED" and .headRefOid == $head and .mergeCommit.oid == $landed and .baseRefName == $base'
check "am17 f1: safe-cleanup writes the forge predicate with its jq -e invocation" \
  all_in "$am_pr_filter" "$am_sc"
check "am17 f1: the predicate is passed the head, landed and default branch from the record" \
  all_in "jq -e --arg head '<Head>' --arg landed '<Landed>' --arg base '<default>'" "$am_sc"
# am_judge <state> <headRefOid> <mergeCommit.oid or empty> <baseRefName>: the record's Head and Landed
# are fixed to the squash fixture; only the forge read varies.
am_judge() {
  jq -n --arg s "$1" --arg h "$2" --arg m "$3" --arg b "$4" \
    '{state: $s, headRefOid: $h, mergeCommit: (if $m == "" then null else {oid: $m} end), baseRefName: $b, comments: []}' \
    >"$tmp/am-pr.json" &&
    jq -e --arg head "$am_head" --arg landed "$am_squash" --arg base main "$am_pr_filter" "$tmp/am-pr.json" >/dev/null
}
check "am17 f1 fixture: a forge read whose landing and default branch match the record passes" \
  am_judge MERGED "$am_head" "$am_squash" main
check "am17 f1 fixture: a record whose Landed differs from the forge's mergeCommit is refused" \
  am_not am_judge MERGED "$am_head" "$am_other" main
check "am17 f1 fixture: a PR merged into a non-default branch is refused" \
  am_not am_judge MERGED "$am_head" "$am_squash" release
check "am17 f1 fixture: a head that moved after the approval is refused" \
  am_not am_judge MERGED "$am_base" "$am_squash" main
check "am17 f1 fixture: an open PR with no mergeCommit is refused" \
  am_not am_judge OPEN "$am_head" "" main

# Finding 4: quiet predicates pass on exit status alone; the blanket rule that refused silence is gone.
am_silent_pass() {
  local out
  out=$(git -C "$am_repo" merge-base --is-ancestor "$1" "$2") && [ -z "$out" ]
}
check "am17 f1 fixture: a quiet ancestry predicate passes on exit status 0 with no output" \
  am_silent_pass "$am_squash" origin/main
check "am17 f1 fixture: the same predicate refuses a non-ancestor by its exit status" \
  am_not am_silent_pass "$am_head" origin/main
check "am17 f1 pin: the blanket rule that refused silent success is gone" \
  bash -c "! grep -q -F -- 'Any command in these checks that fails or prints nothing' '$am_sc'"
check "am17 f1 pin: quiet predicates pass on exit status 0 alone, evidence commands must print it" \
  all_in 'passes on exit status 0 alone and prints nothing when it passes' "$am_sc"
check "am17 f1 pin: an evidence command passes only when it prints the evidence" \
  all_in 'passes only when it succeeds and prints that evidence' "$am_sc"
check "am17 f1 pin: a rebase requires a non-empty series, so an empty range cannot match by accident" \
  all_in 'which must be greater than zero' "$am_sc"

# Findings 1 and 2: a holder is selected by its branch, never by SHA, and the ref is put back when a
# checkout lands between check 8 and the delete. Fixture worktrees: the holder (inventoried), a
# follow-up worktree on its own branch at Head, and a detached worktree at Head.
am_c branch race "$am_head"
am_c branch race2 "$am_head"
am_c branch follow-up "$am_head"
am_holder=$tmp/am-holder
am_follow=$tmp/am-follow
am_detached=$tmp/am-detached
git -C "$am_repo" worktree add -q --detach "$am_holder" "$am_base"
git -C "$am_repo" worktree add -q "$am_follow" follow-up
git -C "$am_repo" worktree add -q --detach "$am_detached" "$am_head"
git -C "$am_holder" checkout -q race
# am_holders <repo> <branch>: the worktree paths whose porcelain entry holds refs/heads/<branch>.
am_holders() {
  git -C "$1" worktree list --porcelain | awk -v b="branch refs/heads/$2" '/^worktree /{p=substr($0,10)} $0==b{print p}'
}
am_holder_is() { [ "$(am_holders "$am_repo" "$1")" = "$2" ]; }
am_head_ref_is() { [ "$(git -C "$1" symbolic-ref -q HEAD)" = "refs/heads/$2" ]; }
am_ref_absent() { ! git -C "$am_repo" rev-parse --verify -q "refs/heads/$1" >/dev/null; }
check "am17 f1 selection: the holder of race is found by its branch, and the same-SHA worktrees are not listed" \
  am_holder_is race "$am_holder"
check "am17 f1 selection: a follow-up worktree at the same SHA is the holder of its own branch only" \
  am_holder_is follow-up "$am_follow"
check "am17 f1 selection: the procedure names worktrees by the porcelain branch line, never by SHA" \
  all_in 'Select the holders by branch only' "$am_sc"
check "am17 f1 selection: every holder path must appear in the item's inventory" \
  all_in "Each holder's path must appear in this item's inventory (rule 1)" "$am_sc"
check "am17 f1 selection: a worktree at Head on another branch or detached is left alone" \
  all_in 'A worktree at `Head` on another branch, or detached at `Head`, is not this item'"'"'s and is left alone.' "$am_sc"

# am_remove_holder: check 8 removes the clean, inventoried holder without --force.
am_remove_holder() { git -C "$am_repo" worktree remove "$am_holder" && am_holder_is race ""; }
check "am17 f1 check 8: the inventoried holder is removed without --force, and none holds race" \
  am_remove_holder

# am_delete_audited <branch> <head> <between>: the symbolic-name refusal and steps 9.1 to 9.3 of
# safe-cleanup, with the function <between> run after check 8 and before the delete. Exit 0: deleted.
# Exit 3: a holder appeared, so the ref was put back and the item is kept. Exit 2: the restore was
# refused. Exit 1: the ref was not at Head. Exit 4: the name is symbolic, so it is kept untouched.
am_delete_audited() {
  local b=$1 h=$2 between=$3 listing
  if git -C "$am_repo" symbolic-ref -q "refs/heads/$b" >/dev/null; then return 4; fi
  [ "$(git -C "$am_repo" rev-parse --verify -q "refs/heads/$b")" = "$h" ] || return 1
  "$between"
  git -C "$am_repo" update-ref --no-deref -d "refs/heads/$b" "$h" || return 1
  if listing=$(git -C "$am_repo" worktree list --porcelain) && ! grep -qx -F -- "branch refs/heads/$b" <<<"$listing"; then
    return 0
  fi
  git -C "$am_repo" update-ref --no-deref "refs/heads/$b" "$h" "" || return 2
  return 3
}
am_nothing() { :; }
# The interleaving: another session checks out race in an existing worktree that holds Head.
am_checkout_race() { git -C "$am_detached" checkout -q race; }
am_status_is() {
  local want=$1 got=0
  shift
  "$@" || got=$?
  [ "$got" = "$want" ]
}
check "am17 f1 interleave: a checkout between check 8 and the delete is caught, and the item is kept (exit 3)" \
  am_status_is 3 am_delete_audited race "$am_head" am_checkout_race
check "am17 f1 interleave: the branch is back at Head after the create-only restore" \
  am_branch_is race "$am_head"
check "am17 f1 interleave: the worktree that checked the branch out is still on it" \
  am_head_ref_is "$am_detached" race
check "am17 f1 control: with no holder the compare-and-delete deletes and the listing is clean (exit 0)" \
  am_status_is 0 am_delete_audited race2 "$am_head" am_nothing
check "am17 f1 control: the deleted branch is gone" am_ref_absent race2
check "am17 f1 window: git refuses a checkout of a branch deleted before it starts, so only one in flight can slip past" \
  am_not git -C "$am_follow" checkout -q race2
check "am17 f1 pin: the sequence names the compare-and-delete, the porcelain listing and the create-only restore" \
  all_in 'git update-ref --no-deref refs/heads/<branch> <Head> ""' "$am_sc"
check "am17 f1 pin: the listing is the porcelain form, read for a branch line" \
  all_in 'git worktree list --porcelain' "$am_sc"
check "am17 f1 pin: the skill says git does not refuse a delete of a checked-out ref, and states the residual window" \
  bash -c "grep -q -F -- 'Git does not refuse this deletion when a worktree has the branch checked out' '$am_sc' && grep -q -F -- 'plain git has no lock that a checkout honours' '$am_sc'"
check "am17 f1 pin: an item that is kept after a restore is reported with its Head" \
  all_in 'A restore is reported as a kept item with its `Head`.' "$am_sc"

# Mechanism fixture: git's own refusal on the ancestor path, and the bypass the listing replaces.
am_c branch held "$am_base"
git -C "$am_repo" worktree add -q "$tmp/am-held" held
check "am17 f1 mechanism: git branch -d refuses a merged branch that a worktree has checked out" \
  am_not git -C "$am_repo" branch -d held
check "am17 f1 mechanism: git update-ref -d accepts that same checked-out branch, so the listing must catch it" \
  am_c update-ref -d refs/heads/held "$am_base"
check "am17 f1 mechanism: the skill explains why branch -d cannot serve the audited path" \
  all_in 'Why not `git branch -d`' "$am_sc"

# Findings 1 and 2 leave the unrelated worktrees alone.
check "am17 f1: the follow-up worktree at the same SHA is untouched by the audited path" \
  am_head_ref_is "$am_follow" follow-up
check "am17 f1: its directory is still there" test -d "$am_follow"

# Finding 5: publish-pr keeps the record open until a trusted readback matches, and retries the comment.
check "am17 f1 publish: the record closes PUBLISHED only once the audit has passed and a readback matches" \
  all_in 'Close the record `PUBLISHED` only once the audit has passed and, for a squash or rebase merge, step 5 has read back a trusted record that matches every field.' "$cd_pub"
check "am17 f1 publish: a failed post or readback leaves the record open, and the merge is never retried" \
  all_in 'A failed post or readback leaves the publish record open: retry the post and the readback under section 7, and never retry the merge.' "$cd_pub"
check "am17 f1 publish: section 7 closes PUBLISHED only after a readback matches every field of 6.5" \
  all_in 'Close `PUBLISHED` only after a readback matches' "$cd_pub"
check "am17 f1 publish: section 7 reads the comments first, before any post" \
  all_in 'read the comments first, then post the merge audit record of 6.5' "$cd_pub"
check "am17 f1 publish: section 7 retries the comment, never the merge" \
  all_in 'Retry the comment as needed, never the merge.' "$cd_pub"
check "am17 f1 publish: the old step 6 that closed PUBLISHED before the readback is gone" \
  bash -c "! grep -q -F -- 'Close the record \`PUBLISHED\`. Then' '$cd_pub'"
check "am17 f1 publish: the old rule that a failed readback only goes in the record is gone" \
  bash -c "! grep -q -F -- 'A failed post or readback goes in the publish record.' '$cd_pub'"
check "am17 f1 reference: a failed post or readback of a passing audit leaves the publish record open" \
  all_in 'A failed post or readback of a passing audit leaves the publish record open: retry the comment and its readback, never the merge.' "$cd_pr_merge"

# ── Fix round 2 (#17): maintenance window, no-deref ref ops, trusted publisher ──
# Item 1: the audited deletion runs only inside an operator-confirmed maintenance window. A checkout
# that resolves the branch before the delete and writes its HEAD after the relist is excluded by that
# window, not by the listing. The fixtures below cover the refusal paths; the window is a doc pin.
check "am17 f2 window: the audited deletion is confined to a maintenance window" \
  all_in 'Maintenance window (required for checks 8 and 9).' "$am_sc"
check "am17 f2 window: the operator confirms that no agent session, worktree checkout or ref writer is active" \
  all_in 'no agent session, worktree checkout or ref writer is active' "$am_sc"
check "am17 f2 window: without that explicit confirmation the item is KEEP" \
  all_in 'Without that explicit confirmation the item is KEEP.' "$am_sc"
check "am17 f2 window: the confirmation is asked in the rule 1 confirmation step" \
  all_in 'maintenance-window confirmation' "$am_sc"
check "am17 f2 window: an agent cannot supply the confirmation, and an earlier one does not carry over" \
  all_in 'An agent cannot supply that confirmation, and a confirmation from an earlier run does not carry over.' "$am_sc"
check "am17 f2 window: the report quotes the operator's confirmation" \
  all_in 'The report quotes the operator'"'"'s confirmation in the operator'"'"'s own words.' "$am_sc"
check "am17 f2 window: a checkout that publishes HEAD after the relist is excluded by the window, not the listing" \
  all_in 'The maintenance window excludes that writer, because the operator'"'"'s confirmation says no checkout is active.' "$am_sc"
check "am17 f2 window: the relist is kept as a second line of defence" \
  all_in 'the delete and the relist are a second line of defence' "$am_sc"
check "am17 f2 window: the residual wording is gone from safe-cleanup" \
  bash -c "! grep -q -i -F -- 'residual' '$am_sc' && ! grep -q -F -- 'One window remains' '$am_sc'"
# Item 2: a symbolic branch name is kept and never deleted; deletions and restores use --no-deref.
check "am17 f2 symbolic: rule 2 keeps a symbolic branch name and reports it, whatever its target" \
  all_in 'Exit 0 means the name is a symbolic ref to another branch: keep the item and report it, whatever its target.' "$am_sc"
check "am17 f2 symbolic: check 9 tests the name with git symbolic-ref -q before any delete" \
  all_in 'git symbolic-ref -q refs/heads/<branch>` must exit 1' "$am_sc"
check "am17 f2 no-deref: the deletion is git update-ref --no-deref -d with the verified head" \
  all_in 'git update-ref --no-deref -d refs/heads/<branch> <Head>' "$am_sc"
check "am17 f2 no-deref: the restore is git update-ref --no-deref, create-only" \
  all_in 'git update-ref --no-deref refs/heads/<branch> <Head> ""' "$am_sc"
check "am17 f2 no-deref: no safe-cleanup command uses the dereferencing update-ref form" \
  bash -c "! grep -q -F -- 'git update-ref -d refs/heads/' '$am_sc' && ! grep -q -F -- 'git update-ref refs/heads/' '$am_sc'"
# Fixture: a symbolic name whose target, foreign2, sits at Head. A dereferencing delete would remove
# foreign2; the audited path refuses the name before any delete (exit 4) and foreign2 stays put.
am_c branch foreign2 "$am_head"
git -C "$am_repo" symbolic-ref refs/heads/symtopic refs/heads/foreign2
am_symbolic_is() { [ "$(git -C "$am_repo" symbolic-ref -q "refs/heads/$1")" = "refs/heads/$2" ]; }
check "am17 f2 symbolic fixture: symtopic is a symbolic ref to foreign2, which sits at Head" \
  am_symbolic_is symtopic foreign2
check "am17 f2 symbolic fixture: the audited path refuses the symbolic name (exit 4) before any delete" \
  am_status_is 4 am_delete_audited symtopic "$am_head" am_nothing
check "am17 f2 symbolic fixture: the target branch is untouched at Head" \
  am_branch_is foreign2 "$am_head"
check "am17 f2 symbolic fixture: the symbolic name survives the refusal" \
  am_symbolic_is symtopic foreign2
# Mechanism: the dereferencing form reaches the target of a symbolic name; the --no-deref form does not.
am_c branch foreign3 "$am_head"
git -C "$am_repo" symbolic-ref refs/heads/symtopic3 refs/heads/foreign3
check "am17 f2 mechanism: git update-ref -d without --no-deref deletes the target of a symbolic name" \
  bash -c "git -C '$am_repo' update-ref -d refs/heads/symtopic3 '$am_head' && ! git -C '$am_repo' rev-parse --verify -q refs/heads/foreign3 >/dev/null"
am_c branch foreign4 "$am_head"
git -C "$am_repo" symbolic-ref refs/heads/symtopic4 refs/heads/foreign4
check "am17 f2 mechanism: git update-ref --no-deref -d deletes only the symbolic name" \
  bash -c "git -C '$am_repo' update-ref --no-deref -d refs/heads/symtopic4 '$am_head' && ! git -C '$am_repo' symbolic-ref -q refs/heads/symtopic4 >/dev/null"
check "am17 f2 mechanism: the --no-deref deletion leaves the target branch at Head" \
  am_branch_is foreign4 "$am_head"
# The restore is create-only: it creates an absent name, and it is refused when the name exists.
check "am17 f2 restore: update-ref --no-deref with an empty old value creates an absent name" \
  am_c update-ref --no-deref refs/heads/restored2 "$am_head" ""
check "am17 f2 restore: the same create-only restore is refused when the name exists" \
  am_not am_c update-ref --no-deref refs/heads/restored2 "$am_head" ""
# Item 3: a dedicated publisher checks its own login before a squash or rebase publish starts.
check "am17 f2 publisher: section 3, item 10 checks the publisher's own login before a squash or rebase" \
  all_in 'Publisher account (squash and rebase).' "$cd_pub"
check "am17 f2 publisher: the login is read with gh api user --jq .login" \
  all_in 'gh api user --jq .login' "$cd_pub"
check "am17 f2 publisher: an untrusted login stops the publish before the merge starts" \
  all_in 'do not start the squash or rebase publish' "$cd_pub"
check "am17 f2 publisher: the trusted set is the Shift record authors line of docs/orchestration.md" \
  all_in 'the logins on the `Shift record authors:` line of `docs/orchestration.md`' "$cd_pub"
check "am17 f2 publisher: the trusted set is the one safe-cleanup and item 10 use" \
  all_in 'This is the same set that `safe-cleanup` and section 3, item 10 use.' "$cd_pub"
check "am17 f2 publisher: the pre-merge re-check repeats item 10" \
  all_in 'Re-run section 3 items 2 to 8 and 10, and section 3A, against live state.' "$cd_pub"
# Item 4: comment recovery applies to squash and rebase only; a merge commit closes on the audit alone.
check "am17 f2 merge commit: section 7 scopes the comment recovery to a squash or rebase" \
  all_in 'For a squash or rebase, read the comments first, then post the merge audit record of 6.5' "$cd_pub"
check "am17 f2 merge commit: section 7 closes a merge commit on the passing audit alone" \
  all_in 'For a merge commit there is no record to post or read back: the passing audit alone closes `PUBLISHED`' "$cd_pub"
check "am17 f2 merge commit: step 5 makes no readback for a merge commit" \
  all_in 'A merge commit posts no record and makes no readback' "$cd_pub"
check "am17 f2 merge commit: the reference says a merge commit posts no record and needs no readback" \
  all_in 'A merge commit posts no record and needs no readback' "$cd_pr_merge"

# ── Forge host (#32): every gh call in publish-pr and the safe-cleanup PR read targets the PR's own forge ──
# A gh api call without --hostname uses gh's default host (github.com), so a GHE publish would read another account.
# Class check: every line that runs gh api in these files names --hostname <host>.
check "host32 class: every gh api line in publish-pr and safe-cleanup binds --hostname <host>" \
  bash -c "! grep -F -- 'gh api ' '$cd_pub' '$cd_pr_merge' '$am_sc' | grep -v -F -- '--hostname <host>' | grep -q ."
check "host32: publish-pr section 1 derives the host from the PR URL, never from the default gh host" \
  all_in 'taken from the URL the publish was launched with. Never take it from the default gh host' "$cd_pub"
check "host32: publish-pr section 1 binds gh pr calls to GH_HOST and gh api calls to --hostname" \
  all_in 'each `gh pr` call runs with `GH_HOST=<host>` set and names `-R <owner>/<repo>`, and each `gh api` call adds `--hostname <host>`' "$cd_pub"
check "host32: the publisher login is read on the PR host, and a login from another host does not count" \
  all_in 'gh api user --jq .login --hostname <host>` must print one login, read on the PR'"'"'s host' "$cd_pub"
check "host32: the publisher login keeps the trusted-author check after the host-bound read" \
  all_in 'A login read on any other host does not count.' "$cd_pub"
check "host32: the rules read in publish-pr section 4 and step 4 targets the PR host" \
  count_in 'gh api repos/<owner>/<repo>/rules/branches/<default> --hostname <host>' "$cd_pub" 2
check "host32: the rules read in pr-merge-path section 1 targets the PR host" \
  all_in 'gh api repos/<owner>/<repo>/rules/branches/<default> --hostname <host>` must succeed' "$cd_pr_merge"
check "host32: the repository settings read in pr-merge-path section 1 targets the PR host" \
  all_in "rebase: .allow_rebase_merge}' --hostname <host>" "$cd_pr_merge"
check "host32: the pull_request rule read in pr-merge-path section 1 targets the PR host" \
  all_in "allowed_merge_methods]' --hostname <host>" "$cd_pr_merge"
check "host32: the base guard in pr-merge-path section 2 reads the base ref on the PR host" \
  all_in 'gh api repos/<owner>/<repo>/git/ref/heads/<default> --jq .object.sha --hostname <host>' "$cd_pr_merge"
check "host32: the dequeue mutation in publish-pr step 4 runs on the PR host" \
  all_in '-F id=<node-id> --hostname <host>`' "$cd_pub"
check "host32: pr-merge-path defines <host> and binds every gh call under publish-pr section 1" \
  all_in 'every `gh` call here runs under that binding: `GH_HOST=<host>` for each `gh pr` call and `--hostname <host>` for each `gh api` call.' "$cd_pr_merge"
check "host32: safe-cleanup reads the PR with GH_HOST set to the PR URL host" \
  all_in 'Run that call with `GH_HOST=<host>` set, where `<host>` is the host of the item'"'"'s PR URL' "$am_sc"

# ── Host source (#17 round 4): <host> comes from the PR URL when a PR exists, else from the target repository URL ──
check "host33: pr-merge-path header takes <host> from the PR URL when a PR exists" \
  all_in 'When a PR exists, that is the PR'"'"'s URL, `https://<host>/<owner>/<repo>/pull/<pr>`' "$cd_pr_merge"
check "host33: pr-merge-path header takes <host> from the target repository URL before any PR exists" \
  all_in 'When bootstrap runs before any PR exists, it is the target repository URL, `https://<host>/<owner>/<repo>`.' "$cd_pr_merge"
check "host33: pr-merge-path section 1 says the bootstrap reads take <host> from the target repository URL" \
  all_in 'Bootstrap has no PR URL, so the reads below take `<host>` and `<owner>/<repo>` from the target repository URL `https://<host>/<owner>/<repo>`' "$cd_pr_merge"
check "host33: publish-pr section 1 keeps the PR URL as the publish source of <host>" \
  all_in 'A publish always has a PR, so its source is that PR URL.' "$cd_pub"
check "host33: publish-pr section 1 names the target repository URL as the bootstrap source" \
  all_in 'there `<host>` and `<owner>/<repo>` come from the target repository URL `https://<host>/<owner>/<repo>` instead' "$cd_pub"
check "host33: bootstrap-repo step 7 defines the host of its gh reads from the target repository URL" \
  all_in 'take `<host>` and `<owner>/<repo>` from the target repository URL `https://<host>/<owner>/<repo>`, with `--hostname <host>` on each `gh api` call' "$cd_bs"
check "host33: safe-cleanup defines the host of an item without a PR from the target repository URL" \
  all_in 'any host it needs is the target repository URL `https://<host>/<owner>/<repo>`' "$am_sc"
check "host33: the unchanged verdict-comment read in publish-pr 3A binds GH_HOST and -R inline" \
  all_in 'GH_HOST=<host> gh pr view <pr> -R <owner>/<repo> --json comments' "$cd_pub"
# ── Coordinator MCP allowlist (#29): docs and the #28 follow-ups ──
check "mcp docs: the README and SKILL.md no longer call the native PR comment tool unrestricted" \
  lacks 'not restricted to the registry rule yet' "$readme" "$sk"
check "mcp docs: the README says the coordinator guard denies the native PR comment to a coordinator" \
  grep -q -F -- 'The coordinator guard denies this tool to a coordinator on every state' "$readme"
check "mcp docs: SKILL.md says the guard denies the native PR comment on every state" \
  grep -q -F -- 'the coordinator guard denies that tool to a coordinator on every state.' "$sk"
check "mcp docs: decisions-chat posts a decision on the shift issue, not the Source line's issue" \
  grep -q -F -- 'the **record issue**, which is always `<shift-issue>`' "$cd_dc"
check "mcp docs: decisions-chat no longer records on the Source line's issue" \
  lacks 'the issue in its Source line, or `<shift-issue>` when the Source is a PR' "$cd_dc"
check "mcp docs: decisions-chat names the one shell form a coordinator uses for a decision" \
  grep -q -F -- 'gh issue comment -R <host>/<owner>/<repo> <shift-issue> --body "<comment>"' "$cd_dc"
check "mcp docs: the Notice path names the one shell form a draining coordinator uses" \
  grep -q -F -- 'gh issue comment -R <host>/<owner>/<repo> <shift-issue> --body "Notice | ..."' "$sr"
check "mcp docs: the README break-lock sentence says only stale-primary writes are refused" \
  grep -q -F -- 'only the writes that must break a stale primary lock are refused' "$readme"
check "lock fallback: the generic lock message no longer blames a live writer" \
  lacks 'another live writer holds it' "$hooks/playbook-registry.sh"
check "lock fallback: the generic lock message names both possible causes" \
  grep -q -F -- 'it is held, or its stale lock could not be broken' "$hooks/playbook-registry.sh"

# ── Decision readback across issues, and the wait deny (#33 round 1) ──
check "readback: the record check also reads the record issue stored for an unacknowledged E-id" \
  grep -q -F -- 'also, for an E-id that is still unacknowledged, on the record issue stored with that E-id' "$cd_dc"
check "readback: every record-check read names the repository with -R" \
  grep -q -F -- 'gh issue view -R <host>/<owner>/<repo> <issue> --json comments' "$cd_dc"
check "readback: the unpinned readback form is gone" \
  lacks 'gh issue view <shift-issue> --json comments' "$cd_dc"
check "host docs: the verdict readback names the pinned host with -R" \
  grep -q -F -- 'gh pr view <n> -R <host>/<owner>/<repo> --json comments' "$skill"
check "host docs: the verdict record names the pinned host in its target" \
  grep -q -F -- 'record verdict-comment <host>/<owner>/<repo>#<n>' "$skill"
check "readback: every new write stays on the pinned shift issue" \
  grep -q -F -- 'Every new write goes to `<shift-issue>`; a stored record issue is only read.' "$cd_dc"
check "readback: the coordinator checks the shift issue and the relayed record issue before it posts" \
  grep -q -F -- 'on `<shift-issue>` and on the record issue the relay names' "$cd_dc"
check "readback: the re-send carries the stored record issue" \
  grep -q -F -- 'and its stored record issue, to the active coordinator' "$cd_dc"
check "wait docs: the README says the guard denies t3_thread_wait to a coordinator" \
  grep -q -F -- 'the guard denies `t3_thread_wait`' "$readme"
check "wait docs: the README no longer documents t3_thread_wait as the wait tool" \
  lacks 'finishes \| `t3_thread_wait`' "$readme"

# ── Summary ────────────────────────────────────────────────────────
echo "test-hooks: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
