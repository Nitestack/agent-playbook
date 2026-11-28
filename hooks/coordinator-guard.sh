#!/usr/bin/env bash
# PreToolUse guard for orchestrator ("coordinator") threads.
#
# Active only when the thread id ($PLAYBOOK_THREAD_ID, else $T3CODE_THREAD_ID) is
# listed in the coordinator registry
# (${PLAYBOOK_COORDINATOR_REGISTRY:-$HOME/.local/state/agent-playbook/coordinator-threads.json}).
# Unset variable, missing/unreadable/malformed registry or an unlisted thread
# exit 0 at once, so ordinary interactive sessions are never touched.
#
# The entry's lifecycle state is `state`, else "draining" when `draining` is
# true, else "active". Each state has its own rules:
#
# active: a registered coordinator may
#   - read: Read/Grep/Glob, MCP orchestration tools, ls cat head tail rg grep jq wc sort uniq
#     diff tr date test [ and `sed -n '<N>p'` / `sed -n '<N>,<M>p'` (sed -i, sed scripts with
#     w, W, e or s///w are refused; sort -o, uniq with two files, date -s are refused),
#   - run read-only git (status log diff show rev-parse merge-base rev-list
#     ls-files ls-tree cat-file range-diff patch-id describe for-each-ref blame
#     shortlog show-ref ls-remote, `branch --list`, `worktree list`),
#   - create a worktree with exactly one of two shapes, as the only command on the
#     line: `git -c core.hooksPath=/dev/null worktree add -b <branch> <path> origin/<default>`
#     (a worker's) or `git -c core.hooksPath=/dev/null worktree add --detach <path> <oid>` (a
#     review's). The `-c` is required, so no hook from the shared config runs. <path> must lie under
#     $PLAYBOOK_WORKTREES_ROOT, <branch> must not be protected, and nothing else is
#     allowed to change the repository (see worktree_add_allowed),
#   - run read-only gh (pr view/list/diff/checks/status, issue view/list/status,
#     run list/view, repo view), `gh issue create|comment` and GET-only `gh api`,
#   - run the publish broker (`publish-broker`, `publish-broker.sh`, also as
#     `sudo [-n] -u publisher <broker>`),
#   - run `playbook-registry.sh` renew, drain, status, show, review add|snapshot|
#     remove (thread, --path or --branch form), worker add|remove (thread, --path or
#     --branch form),
#     coordinator add, and coordinator remove of any other entry that is not retired,
#   - send a child a message with `t3_thread_send` in mode queue or auto; mode steer or
#     restart is refused (a child's task changes by cancel and a new launch).
# draining: new dispatches (delegate_task, invoke_subagent, create_threads,
#   Agent/Task, run_scheduled_task_now, t3_queue) are denied. The handoff successor
#   may be launched only with the entry's "handoff_marker" in the call input, the
#   bound "candidate" may be messaged, a one-shot schedule may carry the marker,
#   publish-broker may only run `status`, and the registry accepts bind-candidate,
#   abort, status, show and review remove. Worker and snapshot registrations are
#   frozen, because a registration removed while its child runs unguards it.
# candidate: dispatch-disabled. No Agent/Task, delegate, subagent, launch, send,
#   scheduled run, queue or publish-broker. The registry accepts takeover, status,
#   show, and its own `coordinator add` (a no-op). Read tools and read-only shell remain.
# retired: inert. Only teardown and read tools (unwatch_pull_request,
#   delete_scheduled_task, pull_request_read, t3_thread_read, list_*, Read, Grep,
#   Glob) and shell lines that run `playbook-registry.sh show|status` pass.
#
# Everything else is denied: file edits, cargo/pnpm/npm builds, git push/commit/
# checkout/rebase/merge, gh pr merge, `gh pr checks --watch`, forge MCP tools
# that merge or write code (for example `*pull_request_merge`), removing its
# own registry entry, removing a retired entry, redirections to files, substitutions.
#
# Not a defense against a determined adversary; it stops a well-meaning
# orchestrator from drifting into hands-on work.

set -uo pipefail
here=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")
# shellcheck source=guard-lib.sh
. "$here/guard-lib.sh"

tid=$(thread_id)
[ -n "$tid" ] || exit 0
registry=${PLAYBOOK_COORDINATOR_REGISTRY:-$HOME/.local/state/agent-playbook/coordinator-threads.json}
entry=$(registry_entry "$registry" "$tid") || exit 0

HOOK_INPUT=$(cat)
tool=$(jq -r '.tool_name // ""' <<<"$HOOK_INPUT") || deny "coordinator-guard: unreadable hook input"
STATE=$(jq -r '.state // (if .draining == true then "draining" else "active" end)' <<<"$entry") \
  || deny "coordinator-guard: unreadable registry entry for $tid"
case $STATE in
  active | draining | candidate | retired) ;;
  *) deny "coordinator-guard: unknown lifecycle state '$STATE' for $tid; refusing every tool" ;;
esac
marker=$(jq -r '.handoff_marker // ""' <<<"$entry")
candidate=$(jq -r '.candidate // ""' <<<"$entry")

REASON=""

is_broker() {
  case ${1##*/} in
    publish-broker | publish-broker.sh) return 0 ;;
    *) return 1 ;;
  esac
}

is_registry_tool() {
  case ${1##*/} in
    playbook-registry | playbook-registry.sh) return 0 ;;
    *) return 1 ;;
  esac
}

# entry_state <entry-json>: the lifecycle state of a registry entry.
entry_state() {
  jq -r '.state // (if .draining == true then "draining" else "active" end)' <<<"$1"
}

# registry_allowed: W is a playbook-registry command. What it may do depends on
# STATE. Nothing a coordinator can do may remove its own entry (that would lift
# its guard) or a retired entry (the operator's call). Sets REASON on refusal.
registry_allowed() {
  local cmd=${W[1]:-} arg=${W[2]:-} other other_entry
  case $STATE:$cmd:$arg in
    active:renew:* | active:drain:* | active:status:* | active:show:*) return 0 ;;
    active:review:add | active:review:snapshot | active:review:remove) return 0 ;;
    active:worker:add | active:worker:remove | active:coordinator:add) return 0 ;;
    active:coordinator:remove)
      other=${W[3]:-}
      if [ -z "$other" ]; then
        REASON="coordinator remove needs a thread id"
        return 1
      fi
      if [ "$other" = "$tid" ]; then
        REASON="a coordinator must not remove its own registry entry"
        return 1
      fi
      if other_entry=$(registry_entry "$registry" "$other") && [ "$(entry_state "$other_entry")" = retired ]; then
        REASON="$other is retired; a coordinator must not remove a retired entry"
        return 1
      fi
      return 0
      ;;
    draining:drain:* | draining:bind-candidate:* | draining:abort:* | draining:status:* | draining:show:* | draining:review:remove)
      return 0
      ;;
    candidate:takeover:* | candidate:status:* | candidate:show:*) return 0 ;;
    candidate:coordinator:add)
      # A candidate may re-run its own enrollment (a no-op); it may not enroll others.
      if [ "${W[3]:-}" = "$tid" ]; then return 0; fi
      REASON="a candidate may only enroll itself"
      return 1
      ;;
    retired:status:* | retired:show:*) return 0 ;;
  esac
  REASON="playbook-registry ${cmd:-?} ${arg} is not allowed while this coordinator is $STATE"
  return 1
}

# broker_allowed <args after the broker name>: active coordinators run the broker;
# a draining one may only check its status; a candidate or retired one not at all.
broker_allowed() {
  local a
  case $STATE in
    active) return 0 ;;
    draining)
      if [ "${1:-}" = status ]; then
        for a in "${@:2}"; do
          case $a in
            -*) ;;
            *)
              REASON="a draining coordinator may only run publish-broker status"
              return 1
              ;;
          esac
        done
        return 0
      fi
      REASON="a draining coordinator may only run publish-broker status"
      return 1
      ;;
    *)
      REASON="publish-broker is closed while this coordinator is $STATE"
      return 1
      ;;
  esac
}

# retired_segment_allowed: a retired coordinator's shell may only inspect the registry.
retired_segment_allowed() {
  local cmd=${W[0]##*/}
  if { [ "$cmd" = playbook-registry ] || [ "$cmd" = playbook-registry.sh ]; } \
    && { [ "${W[1]:-}" = show ] || [ "${W[1]:-}" = status ]; }; then
    return 0
  fi
  REASON="a retired coordinator may only run playbook-registry show or status"
  return 1
}

# worktree_add_allowed: W is `git worktree add`. Only two shapes pass, and only for an
# active coordinator, as the sole command on its line:
#   git worktree add -b <branch> <path> origin/<default>   a worker's worktree
#   git worktree add --detach <path> <oid>                  a review worktree
# <path> is absolute and made of plain characters, so no shell expansion can change
# it after this check; it contains no `..`, and it resolves strictly inside
# $PLAYBOOK_WORKTREES_ROOT. <branch> is a plain name that is neither protected nor the
# default branch. <default> is $PLAYBOOK_DEFAULT_BRANCH (default main). <oid> is a full
# commit id. Sets REASON and returns 1 when denied.
worktree_add_allowed() {
  local LC_ALL=C n=${#GIT_ARGS[@]} default=${PLAYBOOK_DEFAULT_BRANCH:-main}
  local branch="" base="" oid="" path root canon
  if [ "$STATE" != active ]; then
    REASON="git worktree add needs an active coordinator; this one is $STATE"
    return 1
  fi
  if [ "${#CMDS[@]}" -ne 1 ]; then
    REASON="git worktree add must be the only command on its line"
    return 1
  fi
  if [ "${#GIT_DIRS[@]}" -ne 0 ]; then
    REASON="git worktree add takes no -C"
    return 1
  fi
  case ${GIT_ARGS[1]:-} in
    -b)
      if [ "$n" -ne 5 ]; then
        REASON="git worktree add -b takes exactly: -b <branch> <path> origin/$default"
        return 1
      fi
      branch=${GIT_ARGS[2]}
      path=${GIT_ARGS[3]}
      base=${GIT_ARGS[4]}
      ;;
    --detach)
      if [ "$n" -ne 4 ]; then
        REASON="git worktree add --detach takes exactly: --detach <path> <oid>"
        return 1
      fi
      path=${GIT_ARGS[2]}
      oid=${GIT_ARGS[3]}
      ;;
    *)
      REASON="git worktree add is allowed only as '-b <branch> <path> origin/$default' or '--detach <path> <oid>'"
      return 1
      ;;
  esac

  if ! [[ $path =~ ^/[A-Za-z0-9._/+-]+$ ]] || has_dotdot "$path"; then
    REASON="the worktree path must be absolute, use plain characters and contain no '..': $path"
    return 1
  fi
  root=$(realpath -m -- "$(worktrees_root)") || return 1
  canon=$(realpath -m -- "$path") || return 1
  if [ "$canon" = "$root" ] || ! path_inside "$canon" "$root"; then
    REASON="the worktree path must lie under the worktrees root $root: $path"
    return 1
  fi

  if [ -n "$branch" ]; then
    if ! [[ $branch =~ ^[A-Za-z0-9][A-Za-z0-9._/+-]*$ ]] || [[ $branch == *..* || $branch == refs/* || $branch == HEAD ]]; then
      REASON="the worktree branch must be a plain branch name: $branch"
      return 1
    fi
    if protected_branch "$branch" || [ "$branch" = "$default" ]; then
      REASON="the worktree branch must not be protected or the default branch: $branch"
      return 1
    fi
    if [ "$base" != "origin/$default" ]; then
      REASON="the worktree base must be origin/$default, not $base"
      return 1
    fi
    return 0
  fi

  if ! [[ $oid =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]]; then
    REASON="a review worktree needs a full commit id, not $oid"
    return 1
  fi
  return 0
}

# gh_allowed: W is a gh command. Sets REASON and returns 1 when it is not allowed.
gh_allowed() {
  local i=1 n=${#W[@]} w group="" verb="" method=""
  while ((i < n)); do
    w=${W[i]}
    case $w in
      -R | --repo)
        i=$((i + 2))
        continue
        ;;
      --repo=* | -R?*)
        i=$((i + 1))
        continue
        ;;
      -*)
        if [ -z "$group" ]; then
          REASON="gh option $w before the command cannot be analyzed"
          return 1
        fi
        ;;
      *)
        if [ -z "$group" ]; then
          group=$w
        elif [ -z "$verb" ]; then
          verb=$w
        fi
        ;;
    esac
    i=$((i + 1))
  done
  if [ "$group $verb" = "pr checks" ]; then
    for w in "${W[@]}"; do
      case $w in
        --watch | --watch=*)
          REASON="gh pr checks --watch is a wait loop; end the turn and check again on the next wakeup"
          return 1
          ;;
      esac
    done
  fi
  case "$group $verb" in
    "pr view" | "pr list" | "pr diff" | "pr checks" | "pr status" | \
      "issue view" | "issue list" | "issue status" | "issue create" | "issue comment" | \
      "run list" | "run view" | "repo view")
      return 0
      ;;
  esac
  if [ "$group" = api ]; then
    i=1
    while ((i < n)); do
      w=${W[i]}
      case $w in
        -X | --method)
          method=${W[i + 1]:-}
          i=$((i + 1))
          ;;
        -X?* | --method=*)
          method=${w#-X}
          method=${method#--method=}
          ;;
        -f | -F | --field | --raw-field | --input | -f?* | -F?* | --field=* | --raw-field=* | --input=*)
          REASON="gh api with a request body (-f/-F/--field/--raw-field/--input) is a write"
          return 1
          ;;
      esac
      i=$((i + 1))
    done
    if [ -n "$method" ] && [ "${method^^}" != GET ]; then
      REASON="gh api -X ${method} is a write; only GET is allowed"
      return 1
    fi
    return 0
  fi
  REASON="gh ${group:-?} ${verb} is not on the coordinator allowlist"
  return 1
}

# Read-only text tools that can also write: each one is screened for its write options.
# grep, tr, test and [ have none and are allowed as they are, like rg.

# date_allowed: date reads its arguments; -s / --set changes the system clock. A -d value
# is skipped, so a date string is never read as an option.
date_allowed() {
  local i=1 n=${#W[@]} a
  while ((i < n)); do
    a=${W[i]}
    case $a in
      -d | --date) i=$((i + 1)) ;;
      --set | --set=*)
        REASON="date --set changes the system clock"
        return 1
        ;;
      -[!-]*)
        if [[ $a == *s* ]]; then
          REASON="date -s changes the system clock"
          return 1
        fi
        ;;
    esac
    i=$((i + 1))
  done
  return 0
}

# sort_allowed: -o / --output writes a file, -T / --temporary-directory writes temporary
# files and --compress-program runs a program.
sort_allowed() {
  local a
  for a in "${W[@]:1}"; do
    case $a in
      --output | --output=* | --compress-program | --compress-program=* | --temporary-directory | --temporary-directory=*)
        REASON="sort $a writes a file or runs a program"
        return 1
        ;;
      -[!-]*)
        if [[ $a == *o* || $a == *T* ]]; then
          REASON="sort -o and -T write files; read with sort alone"
          return 1
        fi
        ;;
    esac
  done
  return 0
}

# uniq_allowed: uniq [OPTION]... [INPUT [OUTPUT]]. A second file name is an OUTPUT that uniq
# writes, so at most one input is allowed. -f, -s and -w take a value.
uniq_allowed() {
  local i=1 n=${#W[@]} a pos=0
  while ((i < n)); do
    a=${W[i]}
    case $a in
      -f | -s | -w | --skip-fields | --skip-chars | --check-chars) i=$((i + 1)) ;;
      --)
        pos=$((pos + n - i - 1))
        break
        ;;
      -*) ;;
      *) pos=$((pos + 1)) ;;
    esac
    i=$((i + 1))
  done
  if ((pos > 1)); then
    REASON="uniq takes one input; a second file name is an output file that uniq writes"
    return 1
  fi
  return 0
}

# diff_allowed: diff reads its files. -l / --paginate pipes the output through pr.
diff_allowed() {
  local a
  for a in "${W[@]:1}"; do
    case $a in
      --paginate) REASON="diff --paginate runs pr"; return 1 ;;
      -[!-]*)
        if [[ $a == *l* ]]; then
          REASON="diff -l runs pr; use diff without -l"
          return 1
        fi
        ;;
    esac
  done
  return 0
}

# sed_allowed: only `sed -n` with a single print command, a line or a range, and file names
# after it. Anything else (-i, w, W, e, s///w, s///e, scripts with several commands) is
# refused: sed's script language is not parsed here.
sed_allowed() {
  local re='^(\$|[0-9]+)(,(\$|[0-9]+))?p$' a
  if [ "${W[1]:-}" != -n ]; then
    REASON="sed is allowed only as sed -n '<line>[,<line>]p' [file...]"
    return 1
  fi
  if ! [[ ${W[2]:-} =~ $re ]]; then
    REASON="sed -n takes one print command, such as '12p' or '5,40p'; this script is refused"
    return 1
  fi
  for a in "${W[@]:3}"; do
    case $a in
      -*)
        REASON="sed option $a after the script is refused; only sed -n '<line>[,<line>]p' [file...] is allowed"
        return 1
        ;;
    esac
  done
  return 0
}

# segment_allowed: W is one simple command. Sets REASON and returns 1 when denied.
segment_allowed() {
  local cmd=${W[0]} a i hooks_off
  if [[ $cmd =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then
    REASON="variable assignment prefixes are not allowed"
    return 1
  fi
  if [[ $cmd == */* ]]; then
    if is_broker "$cmd"; then
      broker_allowed "${W[@]:1}"
      return
    fi
    if is_registry_tool "$cmd"; then
      registry_allowed
      return
    fi
    REASON="commands must be invoked by name, not by path ($cmd)"
    return 1
  fi
  case $cmd in
    publish-broker | publish-broker.sh) broker_allowed "${W[@]:1}" ;;
    playbook-registry | playbook-registry.sh) registry_allowed ;;
    ls | cat | head | tail | wc | jq | pwd | cd | echo | basename | dirname | realpath | stat | true | \
      grep | tr | test | '[')
      return 0
      ;;
    date) date_allowed ;;
    sort) sort_allowed ;;
    uniq) uniq_allowed ;;
    diff) diff_allowed ;;
    sed) sed_allowed ;;
    rg)
      for a in "${W[@]:1}"; do
        case $a in
          --pre | --pre=* | --pre-glob* | --hostname-bin*)
            REASON="rg --pre runs external programs"
            return 1
            ;;
        esac
      done
      return 0
      ;;
    git)
      # `git -c core.hooksPath=/dev/null` is the only -c a coordinator may pass. It is accepted
      # in front of any git command, and the worktree add shapes below require it: a worker
      # can write the shared config, and this override keeps its hooks path out of the run.
      hooks_off=0
      if [ "${W[1]:-}" = -c ] && [ "${W[2]:-}" = core.hooksPath=/dev/null ]; then
        W=("${W[0]}" "${W[@]:3}")
        hooks_off=1
      fi
      git_parse
      if [ -n "$GIT_BAD" ]; then
        REASON=$GIT_BAD
        return 1
      fi
      if [ "$GIT_SUB" = worktree ] && [ "${GIT_ARGS[0]:-}" = add ]; then
        if [ "$hooks_off" != 1 ]; then
          REASON="git worktree add must start with -c core.hooksPath=/dev/null, so no hook from the shared config runs"
          return 1
        fi
        worktree_add_allowed
        return
      fi
      if git_is_readonly; then return 0; fi
      REASON="git ${GIT_SUB:-?} can change the repository; coordinators only run read-only git"
      return 1
      ;;
    gh) gh_allowed ;;
    sudo)
      i=1
      if [ "${W[i]:-}" = -n ]; then i=2; fi
      if [ "${W[i]:-}" = -u ] && [ "${W[i + 1]:-}" = publisher ] && is_broker "${W[i + 2]:-}"; then
        broker_allowed "${W[@]:i+3}"
        return
      fi
      REASON="sudo is only allowed as: sudo [-n] -u publisher <publish-broker>"
      return 1
      ;;
    *)
      REASON="$cmd is not on the coordinator allowlist (no builds, tests or repo writes; delegate them)"
      return 1
      ;;
  esac
}

# bash_gate: every simple command of a shell line must pass for the current STATE.
bash_gate() {
  local command element
  command=$(tool_command)
  if ! parse_command "$command"; then
    deny "coordinator-guard: cannot verify the command ($PARSE_ERR). Coordinators run only simple read-only git/gh/inspection commands."
  fi
  for element in "${CMDS[@]}"; do
    split_cmd "$element"
    REASON=""
    if [ "$STATE" = retired ]; then
      retired_segment_allowed || deny "coordinator-guard: ${W[*]:0:4}: $REASON"
    elif ! segment_allowed; then
      deny "coordinator-guard: ${W[*]:0:4}: $REASON"
    fi
  done
  exit 0
}

# retired_gate: an inert coordinator keeps only teardown, reads and registry inspection.
retired_gate() {
  case $tool in
    *unwatch_pull_request | *delete_scheduled_task | *pull_request_read | *t3_thread_read | \
      *list_scheduled_tasks | *list_thread_pull_requests | Read | Grep | Glob)
      exit 0
      ;;
    Bash | shell | local_shell | exec_command | unified_exec) bash_gate ;;
    *)
      deny "coordinator-guard: this coordinator is retired; $tool is refused. Only teardown and read tools remain."
      ;;
  esac
}

# candidate_gate: dispatch is disabled until the candidate takes over.
candidate_gate() {
  case $tool in
    Agent | Task | *delegate_task | *invoke_subagent | *create_threads | *t3_thread_launch | \
      *t3_thread_send* | *run_scheduled_task_now | *t3_queue)
      deny "coordinator-guard: this candidate is dispatch-disabled until takeover; $tool is refused."
      ;;
    Bash | shell | local_shell | exec_command | unified_exec) bash_gate ;;
    *) exit 0 ;;
  esac
}

# draining_gate: the shift is frozen except the handoff path: the marked successor
# launch, the marked one-shot schedule, messages to the bound candidate, and status.
draining_gate() {
  case $tool in
    Agent | Task | *delegate_task | *invoke_subagent | *create_threads | *run_scheduled_task_now | *t3_queue)
      deny "coordinator-guard: this shift is draining; $tool is frozen."
      ;;
    *t3_thread_launch)
      if [ -n "$marker" ] && jq -e --arg m "$marker" '.tool_input | tostring | contains($m)' \
        <<<"$HOOK_INPUT" >/dev/null 2>&1; then
        exit 0
      fi
      deny "coordinator-guard: this shift is draining; only the successor launch carrying the handoff_marker is allowed."
      ;;
    *t3_thread_send*)
      if [ -n "$candidate" ] && jq -e --arg c "$candidate" '.tool_input.threadId == $c' \
        <<<"$HOOK_INPUT" >/dev/null 2>&1; then
        exit 0
      fi
      deny "coordinator-guard: this shift is draining; messages go only to the bound candidate."
      ;;
    *schedule_task)
      if [ -n "$marker" ] && jq -e --arg m "$marker" \
        '.tool_input.schedule.type == "once" and ((.tool_input.prompt // "") | tostring | contains($m))' \
        <<<"$HOOK_INPUT" >/dev/null 2>&1; then
        exit 0
      fi
      deny "coordinator-guard: this shift is draining; only a one-shot schedule carrying the handoff_marker is allowed."
      ;;
    Bash | shell | local_shell | exec_command | unified_exec) bash_gate ;;
    *) exit 0 ;;
  esac
}

# active_gate: the shell rules and the registry rules; dispatch is open. A message to a child
# may not steer or restart it: `steer` and `restart` are refused, `queue` and `auto` pass.
active_gate() {
  local mode
  case $tool in
    Bash | shell | local_shell | exec_command | unified_exec) bash_gate ;;
    *t3_thread_send*)
      mode=$(jq -r '.tool_input.mode // ""' <<<"$HOOK_INPUT")
      case $mode in
        steer | restart)
          deny "coordinator-guard: an active coordinator may not $mode a child (orchestrate section 2). Send with mode queue, or cancel the child with the host's cancel capability and launch a new one with the full brief."
          ;;
      esac
      exit 0
      ;;
    *) exit 0 ;;
  esac
}

case $tool in
  Edit | Write | NotebookEdit | MultiEdit | apply_patch)
    deny "coordinator-guard: $tool is blocked for coordinators; delegate file changes to a worker."
    ;;
  # Forge tools that land, rewrite or write code. Merges go through publish-pr.
  *pull_request_merge | *merge_pull_request | *update_pull_request_branch | \
    *push_files | *create_or_update_file | *delete_file | *create_branch)
    deny "coordinator-guard: $tool can merge or write to the forge; coordinators hand approved PRs to publish-pr."
    ;;
esac

case $STATE in
  retired) retired_gate ;;
  candidate) candidate_gate ;;
  draining) draining_gate ;;
  *) active_gate ;;
esac
exit 0
