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
#   - read: Read/Grep/Glob, MCP orchestration tools, ls cat head tail rg grep jq wc tr test [,
#     `sed -n '<N>p'` / `sed -n '<N>,<M>p'` (sed -i and other scripts are refused), and sort,
#     uniq, diff and date with only the options listed in their screen functions (exact names,
#     no abbreviations; sort -o, uniq with two operands and a date operand that sets the clock
#     are refused). The screened tools (sed grep tr test [ sort uniq diff date), and every command
#     whose arguments the guard reads (rg gh git sudo publish-broker, and the registry's record and coordinator remove, retire and enroll forms), also refuse an
#     argument with an unquoted glob, brace, ~ or $ expansion, a line continuation inside an
#     argument, or a $"…" locale string: quote it or list the files,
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
#     run list/view, repo view) and GET-only `gh api`,
#     `gh issue create` only on the pinned host and repo, named as -R <host>/<owner>/<repo>, with
#     --title and --body (see issue_create_allowed),
#     `gh issue comment` only on the shift issue of its pins, on the pinned host and repo named
#     as -R <host>/<owner>/<repo>, with --body (see issue_comment_allowed; a Notice or Decision
#     line goes there, a record goes through `record`),
#   - run the publish broker (`publish-broker`, `publish-broker.sh`, also as
#     `sudo [-n] -u publisher <broker>`),
#   - run `playbook-registry.sh` renew, drain, status, show, review add|snapshot
#     (without --pr: a PR review is the operator's, see registry_allowed), review remove
#     (thread, --path or --branch form), worker add|remove (thread, --path or
#     --branch form),
#     coordinator add, coordinator retire of its own thread, and coordinator remove of any
#     other entry that is not retired,
#     record shift-comment and record verdict-comment with a [<host>/]<owner>/<repo>#<number> target
#     (see record_allowed; the body comes on stdin, and the registry validates and posts it;
#     `coordinator pin` is never allowed to a coordinator: the operator pins the record target),
#   - send a child a message with `t3_thread_send` in mode queue or auto; mode steer or
#     restart is refused (a child's task changes by cancel and a new launch).
#   - MCP tools, each on the active list in mcp_listed: reads, dispatch, child cancel and
#     settle, scheduling, PR watch and link, request_model_lane. create_issue is closed:
#     it takes no host or repo, so it cannot be bound to the pin (gh issue create is).
# draining: new dispatches (delegate_task, invoke_subagent, create_threads,
#   Agent/Task, run_scheduled_task_now, t3_queue) are denied. The handoff successor
#   may be launched only with the entry's "handoff_marker" in the call input, the
#   bound "candidate" may be messaged, a one-shot schedule may carry the marker,
#   a child may be cancelled and a finished child settled, publish-broker may only
#   run `status`, and the registry accepts bind-candidate, abort, status, show,
#   review remove and `record shift-comment` (the handoff lines of the shift record).
#   The shell may post a Notice on the shift issue (issue_comment_allowed). Worker and
#   snapshot registrations are frozen, because a registration removed while its child
#   runs unguards it.
# candidate: dispatch-disabled and read-only. No Agent/Task, delegate, subagent, launch,
#   send, scheduled run, queue, cancel, settle, comment or publish-broker. The registry
#   accepts takeover, status, show, and its own `coordinator add` (a no-op). Reads,
#   scheduling and PR watch and link remain for the takeover checks.
# retired: inert. Only teardown and read tools (unwatch_pull_request,
#   delete_scheduled_task, pull_request_read, t3_thread_read, list_scheduled_tasks,
#   list_thread_pull_requests, Read, Grep, Glob) and shell lines that run
#   `playbook-registry.sh show|status` pass.
#
# MCP tools are an explicit allowlist per state (mcp_listed). A tool on no list for its state
# is denied with its name. Comments are closed to a coordinator on every state: comment_on_issue
# and pull_request_respond are denied, and the coordinator posts its records through
# `playbook-registry.sh record`. It also cannot approve or submit a review, close or reopen an
# issue, create or update a PR, or delete or archive a project, thread or environment.
# `t3_thread_wait` is closed too: a wait loop holds the shift open between wakeups, so the coordinator
# ends its turn and the next wakeup reads the result.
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

# record_allowed: W is `playbook-registry.sh record <kind> [<host>/]<owner>/<repo>#<number>`, with
# nothing after the target. The body comes on stdin, which the registry reads, checks and posts with gh.
# The target must have exactly the registry's shape, so no shell expansion can change it after this
# check (a `$`, glob or space fails the pattern). A target with no host is on github.com, as the pin
# is. The entry must carry all three pins the operator sets with `coordinator pin`: a repo, a shift
# issue and a slice. Without them every record is refused, so a coordinator never binds its own
# target. The target must agree with the pins: the pinned host and repo, and for shift-comment the
# pinned issue. Sets REASON and returns 1 on refusal. The registry validates the body, the PR's review
# entry and the entry's state again, under its lock, and posts to the pinned host by name.
record_allowed() {
  local kind=${W[2]:-} target=${W[3]:-} pin_host pin_repo pin_issue pin_slice host repo num
  local re='^(([A-Za-z0-9][A-Za-z0-9.-]*)/)?([A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_][A-Za-z0-9_.-]*)#([1-9][0-9]*)$'
  expansion_free || return 1
  if [ "${#W[@]}" -ne 4 ]; then
    REASON="record takes exactly: record <kind> [<host>/]<owner>/<repo>#<number>, with the body on stdin"
    return 1
  fi
  if ! [[ $target =~ $re ]]; then
    REASON="record target must be [<host>/]<owner>/<repo>#<number>: $target"
    return 1
  fi
  host=${BASH_REMATCH[2]:-github.com}
  repo=${BASH_REMATCH[3]}
  num=${BASH_REMATCH[4]}
  pin_host=$(jq -r '.record_host // ""' <<<"$entry")
  pin_repo=$(jq -r '.record_repo // ""' <<<"$entry")
  pin_issue=$(jq -r '.shift_issue // ""' <<<"$entry")
  pin_slice=$(jq -r '.slice // ""' <<<"$entry")
  if [ -z "$pin_repo" ] || [ -z "$pin_issue" ] || [ -z "$pin_slice" ]; then
    REASON="this shift has no pinned record target; the operator pins it with playbook-registry.sh coordinator pin"
    return 1
  fi
  if [ -z "$pin_host" ]; then
    REASON="this shift's pin has no recorded host (it was pinned before hosts were recorded), so nothing is posted; the operator confirms the host once with playbook-registry.sh coordinator pin <thread-id> $pin_slice <host>/$pin_repo#$pin_issue"
    return 1
  fi
  if [ "$pin_host" != "$host" ] || [ "$pin_repo" != "$repo" ]; then
    REASON="this shift records only in $pin_host/$pin_repo, not $host/$repo"
    return 1
  fi
  if [ "$kind" = shift-comment ] && [ "$pin_issue" != "$num" ]; then
    REASON="this shift's record issue is #$pin_issue, not #$num"
    return 1
  fi
  return 0
}

# registry_allowed: W is a playbook-registry command. What it may do depends on
# STATE. Nothing a coordinator can do may remove its own entry (that would lift
# its guard) or a retired entry (the operator's call). Sets REASON on refusal.
registry_allowed() {
  local cmd=${W[1]:-} arg=${W[2]:-} other other_entry
  case $STATE:$cmd:$arg in
    active:record:shift-comment | active:record:verdict-comment | draining:record:shift-comment)
      record_allowed
      return
      ;;
    active:renew:* | active:drain:* | active:status:* | active:show:*) return 0 ;;
    active:review:add | active:review:snapshot)
      # A review registered with --pr authorizes its coordinator's verdict, so a coordinator never
      # registers one (the registry refuses it too). Other reviews are the coordinator's to guard.
      local w
      for w in "${W[@]:2}"; do
        if [ "$w" = --pr ] || [[ $w == --pr=* ]]; then
          REASON="a coordinator never registers a review for a PR: it would authorize its own verdict. The operator registers it from a thread that is not a coordinator, with review snapshot --pr <host>/<owner>/<repo>#<pr> --for <coordinator-thread-id> (orchestrate section 4)."
          return 1
        fi
      done
      return 0
      ;;
    active:review:remove) return 0 ;;
    active:worker:add | active:worker:remove | active:coordinator:add) return 0 ;;
    active:coordinator:remove)
      expansion_free || return 1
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
    active:coordinator:retire)
      # A coordinator retires only itself, at the end of its shift. The retired entry is inert.
      expansion_free || return 1
      if [ "${W[3]:-}" = "$tid" ]; then return 0; fi
      REASON="a coordinator retires only its own thread"
      return 1
      ;;
    draining:drain:* | draining:bind-candidate:* | draining:abort:* | draining:status:* | draining:show:* | draining:review:remove)
      return 0
      ;;
    candidate:takeover:* | candidate:status:* | candidate:show:*) return 0 ;;
    candidate:coordinator:add)
      # A candidate may re-run its own enrollment (a no-op); it may not enroll others.
      expansion_free || return 1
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

# issue_comment_allowed: W is `gh issue comment`. A coordinator comments in one place only: the
# shift issue of its pins, on the pinned host and repo. The repo is named with -R (or --repo) as
# <host>/<owner>/<repo>, the host always explicit, so neither the shell's default repository nor its
# default host is ever used. A hostless -R <owner>/<repo> is refused even on a github.com pin, and
# a GH_HOST prefix is refused as a variable assignment. The issue is named by its number, and the text
# with --body (or -b). The body file, editor, web and edit forms are refused. A shift record and a
# verdict are the registry's to post, so a body that starts with either prefix is refused here. An
# unpinned shift has no target and posts nothing, and a pin with no recorded host (a legacy pin) posts
# nothing either until the operator confirms its host. Sets REASON and returns 1 when refused.
issue_comment_allowed() {
  local i w n=${#W[@]} pin_host pin_repo pin_issue repo="" repos=0 bodies=0 body="" pos=()
  pin_host=$(jq -r '.record_host // ""' <<<"$entry")
  pin_repo=$(jq -r '.record_repo // ""' <<<"$entry")
  pin_issue=$(jq -r '.shift_issue // ""' <<<"$entry")
  if [ -z "$pin_repo" ] || [ -z "$pin_issue" ]; then
    REASON="this shift has no pinned record target, so gh issue comment posts nothing; the operator pins it with playbook-registry.sh coordinator pin"
    return 1
  fi
  if [ -z "$pin_host" ]; then
    REASON="this shift's pin has no recorded host (it was pinned before hosts were recorded), so gh issue comment posts nothing; the operator confirms the host once with playbook-registry.sh coordinator pin"
    return 1
  fi
  for ((i = 1; i < n; i++)); do
    w=${W[i]}
    case $w in
      -R | --repo)
        if ((i + 1 >= n)); then REASON="gh issue comment $w needs a value"; return 1; fi
        repos=$((repos + 1))
        repo=${W[i + 1]}
        i=$((i + 1))
        ;;
      --repo=*)
        repos=$((repos + 1))
        repo=${w#--repo=}
        ;;
      -R?*)
        repos=$((repos + 1))
        repo=${w#-R}
        ;;
      -b | --body)
        if ((i + 1 >= n)); then REASON="gh issue comment $w needs a value"; return 1; fi
        bodies=$((bodies + 1))
        body=${W[i + 1]}
        i=$((i + 1))
        ;;
      --body=*)
        bodies=$((bodies + 1))
        body=${w#--body=}
        ;;
      -b?*)
        bodies=$((bodies + 1))
        body=${w#-b}
        ;;
      -*)
        REASON="gh issue comment option $w is not allowed; a coordinator passes -R <pinned host>/<owner>/<repo>, the shift issue number and --body <text>"
        return 1
        ;;
      *) pos+=("$w") ;;
    esac
  done
  if [ "${pos[0]:-}" != issue ] || [ "${pos[1]:-}" != comment ] || [ "${#pos[@]}" -ne 3 ]; then
    REASON="gh issue comment takes exactly: issue comment <shift-issue> -R <pinned host>/<pinned owner>/<repo> --body <text>"
    return 1
  fi
  if [ "$repos" -ne 1 ]; then
    REASON="a coordinator names exactly one -R $pin_host/$pin_repo, with the host"
    return 1
  fi
  if [ "$repo" != "$pin_host/$pin_repo" ]; then
    case $repo in
      */*/*) REASON="a coordinator comments only on $pin_host/$pin_repo; name it with -R $pin_host/$pin_repo" ;;
      *) REASON="a coordinator names the host in -R: -R $pin_host/$pin_repo, not the hostless -R $repo" ;;
    esac
    return 1
  fi
  if [ "${pos[2]}" != "$pin_issue" ]; then
    REASON="a coordinator comments only on its shift issue #$pin_issue, not ${pos[2]}"
    return 1
  fi
  if [ "$bodies" -ne 1 ]; then
    REASON="gh issue comment takes exactly one --body text"
    return 1
  fi
  case $body in
    "Shift record |"* | "Verdict:"*)
      REASON="a shift record or a verdict is posted with playbook-registry.sh record shift-comment or record verdict-comment, which checks it first"
      return 1
      ;;
  esac
  return 0
}

# issue_create_allowed: W is `gh issue create`. A coordinator creates an issue in one place only: the
# pinned host and repo, named with exactly one -R (or --repo) as <host>/<owner>/<repo>. Without -R, gh
# uses the shell's default repository and host, so a hostless or mismatched -R is refused, as is an
# unpinned shift. Only the options that carry the issue's own text or placement are allowed (title,
# body, label, assignee, milestone, project, each as a separate word or with =), so no body file, editor
# or web form is read; a positional argument is refused too, since gh takes none. Sets REASON and returns
# 1 when refused.
issue_create_allowed() {
  local i w n=${#W[@]} pin_host pin_repo repo="" repos=0
  pin_host=$(jq -r '.record_host // ""' <<<"$entry")
  pin_repo=$(jq -r '.record_repo // ""' <<<"$entry")
  if [ -z "$pin_repo" ]; then
    REASON="this shift has no pinned repo, so gh issue create posts nothing; the operator pins it with playbook-registry.sh coordinator pin"
    return 1
  fi
  if [ -z "$pin_host" ]; then
    REASON="this shift's pin has no recorded host (it was pinned before hosts were recorded), so gh issue create posts nothing; the operator confirms the host once with playbook-registry.sh coordinator pin"
    return 1
  fi
  if [ "${W[1]:-} ${W[2]:-}" != "issue create" ]; then
    REASON="gh issue create must be written as: issue create -R <host>/<owner>/<repo> --title <t> --body <b>"
    return 1
  fi
  for ((i = 3; i < n; i++)); do
    w=${W[i]}
    case $w in
      -R | --repo)
        if ((i + 1 >= n)); then REASON="gh issue create $w needs a value"; return 1; fi
        repos=$((repos + 1))
        repo=${W[i + 1]}
        i=$((i + 1))
        ;;
      --repo=*)
        repos=$((repos + 1))
        repo=${w#--repo=}
        ;;
      -R?*)
        repos=$((repos + 1))
        repo=${w#-R}
        ;;
      -t | --title | -b | --body | -l | --label | -a | --assignee | -m | --milestone | -p | --project)
        if ((i + 1 >= n)); then REASON="gh issue create $w needs a value"; return 1; fi
        i=$((i + 1))
        ;;
      --title=* | --body=* | --label=* | --assignee=* | --milestone=* | --project=*) ;;
      *)
        REASON="gh issue create option or argument $w is not allowed; a coordinator passes -R <pinned host>/<owner>/<repo>, --title and --body"
        return 1
        ;;
    esac
  done
  if [ "$repos" -ne 1 ]; then
    REASON="a coordinator names exactly one -R $pin_host/$pin_repo, with the host"
    return 1
  fi
  if [ "$repo" != "$pin_host/$pin_repo" ]; then
    case $repo in
      */*/*) REASON="a coordinator creates issues only on $pin_host/$pin_repo; name it with -R $pin_host/$pin_repo" ;;
      *) REASON="a coordinator names the host in -R: -R $pin_host/$pin_repo, not the hostless -R $repo" ;;
    esac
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
    "issue comment")
      if [ "$STATE" != active ] && [ "$STATE" != draining ]; then
        REASON="gh issue comment needs an active or draining coordinator; this one is $STATE"
        return 1
      fi
      issue_comment_allowed
      return
      ;;
    "issue create")
      if [ "$STATE" != active ]; then
        REASON="gh issue create needs an active coordinator; this one is $STATE"
        return 1
      fi
      issue_create_allowed
      return
      ;;
    "pr view" | "pr list" | "pr diff" | "pr checks" | "pr status" | \
      "issue view" | "issue list" | "issue status" | \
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

# Text tools that can also take an output destination or run an external helper. Each is screened
# against an exact allowlist of its options (opt_scan): a listed option is the only one accepted,
# long names must match exactly (no abbreviations) and a combined cluster is refused if any letter
# in it is not listed. grep, tr, test and [ take no option that names an output destination or
# runs an external helper, so they are allowed as they are, like rg. sed is limited to `sed -n` by
# sed_allowed.
#
# expansion_free runs first in segment_allowed for every command whose arguments the guard reads:
# an argument the shell would expand (a glob, a brace list, ~ or $) is a different argv from the
# words the guard reads, so it is refused. A coordinator quotes such an argument (for example
# `git log 'HEAD~1'`), or names the files it means.
#
# expansion_free: no argument of W may carry an unquoted expansion character, a line continuation
# inside the word, or a $"…" locale string (the bits of WX, see parse_command). W[0] is the command
# name and is not checked, so `[` may be the name of test.
expansion_free() {
  local k f
  for ((k = 1; k < ${#W[@]}; k++)); do
    f=${WX[k]:-0}
    if ((f & 2)); then
      REASON="line continuation inside an argument; put the argument on one line"
      return 1
    fi
    if ((f & 4)); then
      REASON='locale string $"…" is not allowed; use plain quotes'
      return 1
    fi
    if ((f & 1)); then
      REASON="${W[0]} argument ${W[k]} has an unquoted expansion; quote the argument or list files explicitly"
      return 1
    fi
  done
  return 0
}

# list_has <name> <words>: true when <name> is one of the space-separated <words>, exactly.
list_has() {
  [[ " $2 " == *" $1 "* ]]
}

# opt_scan <plain-short> <value-short> <optional-short> <plain-long> <value-long> <optional-long>
# Reads the words of W after the command name the way getopt does, against the lists given:
#   - a short cluster (-abc) must list every letter. A letter of <value-short> takes the rest of
#     the cluster, or the next word when it ends the cluster. A letter of <optional-short> takes
#     only the rest of the cluster and never the next word (-I, -Iseconds);
#   - a long option must match a listed name exactly: --name for <plain-long>, --name VALUE or
#     --name=VALUE for <value-long>, --name or --name=VALUE for <optional-long>;
#   - a lone "-" and every word after "--" are operands.
# Sets OPERANDS to the operands, in order. Returns 1 and sets REASON at the first option that is
# not listed or that lacks its value.
opt_scan() {
  local ps=$1 vs=$2 os=$3 pl=$4 vl=$5 ol=$6 cmd=${W[0]##*/}
  local i=1 n=${#W[@]} w name rest c j attached
  OPERANDS=()
  while ((i < n)); do
    w=${W[i]}
    case $w in
      --)
        i=$((i + 1))
        while ((i < n)); do
          OPERANDS+=("${W[i]}")
          i=$((i + 1))
        done
        return 0
        ;;
      --*)
        name=${w#--}
        attached=0
        if [[ $name == *=* ]]; then
          attached=1
          name=${name%%=*}
        fi
        if list_has "$name" "$pl"; then
          if ((attached)); then
            REASON="$cmd --$name takes no value"
            return 1
          fi
        elif list_has "$name" "$vl"; then
          if ((!attached)); then
            if ((i + 1 >= n)); then
              REASON="$cmd --$name needs a value"
              return 1
            fi
            i=$((i + 1))
          fi
        elif ! list_has "$name" "$ol"; then
          REASON="$cmd option $w is not on the read-only allowlist (long names must match exactly)"
          return 1
        fi
        ;;
      -?*)
        rest=${w:1}
        for ((j = 0; j < ${#rest}; j++)); do
          c=${rest:j:1}
          if [[ $ps == *"$c"* ]]; then
            continue
          fi
          if [[ $vs == *"$c"* ]]; then
            if ((j + 1 == ${#rest})); then
              if ((i + 1 >= n)); then
                REASON="$cmd -$c needs a value"
                return 1
              fi
              i=$((i + 1))
            fi
            break
          fi
          if [[ $os == *"$c"* ]]; then
            break
          fi
          REASON="$cmd option -$c in $w is not on the read-only allowlist"
          return 1
        done
        ;;
      *)
        OPERANDS+=("$w")
        ;;
    esac
    i=$((i + 1))
  done
  return 0
}

# date_allowed: a bare operand sets the clock (`date 112912002026`), so the only operand allowed is
# +FORMAT. -d/--date takes a date string and changes nothing; -s/--set, -f/--file and -r/--reference
# are not listed, so they are refused.
date_allowed() {
  local k
  opt_scan "uR" "d" "I" "utc universal rfc-email" "date rfc-3339" "iso-8601" || return 1
  for ((k = 0; k < ${#OPERANDS[@]}; k++)); do
    case ${OPERANDS[k]} in
      +*) ;;
      *)
        REASON="date operand ${OPERANDS[k]} would set the clock; only +FORMAT is allowed"
        return 1
        ;;
    esac
  done
  return 0
}

# sort_allowed: -o/--output names an output file, -T/--temporary-directory picks where temporary
# files go (GNU sort may spill to temporary files even without it), --compress-program runs an
# external helper, and --files0-from and --random-source are not needed here.
sort_allowed() {
  opt_scan "bCcdfghiMnrsuVz" "kt" "" \
    "ignore-leading-blanks dictionary-order ignore-case general-numeric-sort human-numeric-sort ignore-nonprinting month-sort numeric-sort reverse stable unique version-sort zero-terminated" \
    "key field-separator" "check"
}

# uniq_allowed: uniq reads one input (stdin with no operand, or "-") and writes an OUTPUT when it is
# given a second operand, so at most one operand is allowed. -f, -s and -w take a value.
uniq_allowed() {
  opt_scan "cdDiuz" "fsw" "" "count repeated unique ignore-case zero-terminated" \
    "skip-fields skip-chars check-chars" "all-repeated group" || return 1
  if ((${#OPERANDS[@]} > 1)); then
    REASON="uniq takes one input; a second operand is an output file that uniq writes"
    return 1
  fi
  return 0
}

# diff_allowed: diff reads its two files (or "-" for stdin). -l and --paginate pipe the output
# through pr, so they are not listed.
diff_allowed() {
  opt_scan "ucqrNwbBiysa" "UC" "" \
    "brief recursive new-file ignore-all-space ignore-space-change ignore-blank-lines ignore-case side-by-side report-identical-files text" \
    "" "unified context color"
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
  # A lone "-" after the script is GNU sed's stdin operand, not an option; "--" and any other
  # word that starts with "-" after the script stay refused.
  for a in "${W[@]:3}"; do
    case $a in
      -) ;;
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
  # expansion_free runs before any argument rule, for every command whose arguments the guard reads
  # (the screened tools, rg, gh, git, sudo and the publish broker), in the bare and the path form
  # alike. The registry runs it in the forms whose arguments it reads (record_allowed, and the
  # coordinator remove, retire and candidate enrollment in registry_allowed). An argument the shell
  # would expand is a different argv from the words read.
  case ${cmd##*/} in
    sed | grep | tr | test | '[' | sort | uniq | diff | date | rg | gh | git | sudo | \
      publish-broker | publish-broker.sh)
      expansion_free || return 1
      ;;
  esac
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

# MCP tool lists. A call names its tool mcp__<server>__<name>; <name> is compared against these
# lists, so a server prefix never matches by accident. Each state lists its own tools in mcp_listed.
MCP_READ="t3_thread_read t3_thread_list list_thread_issues list_thread_pull_requests list_issues read_issue pull_request_read pull_request_list ci_logs task_status list_scheduled_tasks t3_environment_links orchestrator_capabilities read_pull_request_guide"
MCP_SCHEDULE="schedule_task delete_scheduled_task"
MCP_PR="watch_pull_request unwatch_pull_request link_pull_request link_pull_requests link_issue"
MCP_CHILD="task_cancel t3_thread_interrupt t3_thread_organize"
MCP_RETIRED="unwatch_pull_request delete_scheduled_task pull_request_read t3_thread_read list_scheduled_tasks list_thread_pull_requests"

# mcp_shape <name>: the input rule of a child-control tool, for the states that may use it. A child is
# cancelled only by t3_thread_interrupt with stop true, and a finished child is settled only by
# t3_thread_organize with action settle. Sets REASON and returns 2 otherwise.
mcp_shape() {
  case $1 in
    t3_thread_interrupt)
      if jq -e '.tool_input.stop == true' <<<"$HOOK_INPUT" >/dev/null 2>&1; then return 0; fi
      REASON="t3_thread_interrupt is allowed for a coordinator only with stop: true, which cancels a child."
      ;;
    t3_thread_organize)
      if jq -e '.tool_input.action == "settle"' <<<"$HOOK_INPUT" >/dev/null 2>&1; then return 0; fi
      REASON="t3_thread_organize is allowed for a coordinator only with action settle, which settles a finished child."
      ;;
  esac
  return 2
}

# mcp_listed <name>: the MCP tool <name> in STATE. Returns 0 when the call is allowed, 1 when the
# tool is on no list for this state (the caller names it), and 2 with REASON when it is listed but
# the call breaks the rule for this state. Comment, review, issue-state, PR-write and delete tools
# are on no list, so they fall to 1.
mcp_listed() {
  local name=$1 mode
  case $STATE in
    retired)
      list_has "$name" "$MCP_RETIRED"
      return
      ;;
    candidate)
      list_has "$name" "$MCP_READ $MCP_SCHEDULE $MCP_PR"
      return
      ;;
    draining)
      list_has "$name" "$MCP_READ $MCP_SCHEDULE $MCP_PR $MCP_CHILD t3_thread_send t3_thread_launch" || return 1
      case $name in
        t3_thread_launch)
          if [ -n "$marker" ] && jq -e --arg m "$marker" '.tool_input | tostring | contains($m)' \
            <<<"$HOOK_INPUT" >/dev/null 2>&1; then
            return 0
          fi
          REASON="this shift is draining; only the successor launch carrying the handoff_marker is allowed."
          return 2
          ;;
        t3_thread_send)
          if [ -n "$candidate" ] && jq -e --arg c "$candidate" '.tool_input.threadId == $c' \
            <<<"$HOOK_INPUT" >/dev/null 2>&1; then
            return 0
          fi
          REASON="this shift is draining; messages go only to the bound candidate."
          return 2
          ;;
        schedule_task)
          if [ -n "$marker" ] && jq -e --arg m "$marker" \
            '.tool_input.schedule.type == "once" and ((.tool_input.prompt // "") | tostring | contains($m))' \
            <<<"$HOOK_INPUT" >/dev/null 2>&1; then
            return 0
          fi
          REASON="this shift is draining; only a one-shot schedule carrying the handoff_marker is allowed."
          return 2
          ;;
        t3_thread_interrupt | t3_thread_organize) mcp_shape "$name" || return ;;
      esac
      return 0
      ;;
    *)
      list_has "$name" "$MCP_READ $MCP_SCHEDULE $MCP_PR $MCP_CHILD delegate_task invoke_subagent create_threads t3_thread_launch run_scheduled_task_now t3_queue t3_thread_send request_model_lane" \
        || return 1
      case $name in
        t3_thread_send)
          # A message to a child may not steer or restart it: `queue` and `auto` pass.
          mode=$(jq -r '.tool_input.mode // ""' <<<"$HOOK_INPUT")
          case $mode in
            steer | restart)
              REASON="an active coordinator may not $mode a child (orchestrate section 2). Send with mode queue, or cancel the child with the host's cancel capability and launch a new one with the full brief."
              return 2
              ;;
          esac
          ;;
        t3_thread_interrupt | t3_thread_organize) mcp_shape "$name" || return ;;
      esac
      return 0
      ;;
  esac
}

# mcp_gate: an MCP tool runs only when mcp_listed allows it for STATE. Everything else is denied
# with its name. The forge and file-edit denies above run first. This exits 0 when it allows.
mcp_gate() {
  local name=${tool##*__} rc=0
  REASON=""
  mcp_listed "$name" || rc=$?
  case $rc in
    0) exit 0 ;;
    2) deny "coordinator-guard: $REASON" ;;
  esac
  case $name in
    comment_on_issue | pull_request_respond)
      deny "coordinator-guard: $tool is closed for coordinators. Post the record with playbook-registry.sh record shift-comment or record verdict-comment [<host>/]<owner>/<repo>#<number> (body on stdin; orchestrate section 4). A Notice or Decision line goes as gh issue comment -R <host>/<owner>/<repo> <shift-issue> --body <text>, with the pinned host named."
      ;;
    pull_request_review)
      deny "coordinator-guard: $tool would approve or submit a review. A coordinator never does: its verdict is a registry record, playbook-registry.sh record verdict-comment [<host>/]<owner>/<repo>#<number>."
      ;;
    set_issue_state)
      deny "coordinator-guard: $tool would close or reopen an issue; that is the owner's call."
      ;;
    create_issue)
      deny "coordinator-guard: $tool takes a project and no host or repo, so it cannot be bound to the pinned target. Create the issue with gh issue create -R <host>/<owner>/<repo> --title <t> --body <b>, naming the pinned host and repo."
      ;;
    pull_request_create | pull_request_update)
      deny "coordinator-guard: $tool would create or change a PR; coordinators do not write PRs (workers open them, publish-pr lands them)."
      ;;
    *delete* | *archive*)
      deny "coordinator-guard: $tool would delete or archive a project, thread or environment; that is the owner's call."
      ;;
    t3_thread_wait)
      deny "coordinator-guard: t3_thread_wait is closed for coordinators: a wait loop holds the shift open. End the turn instead; a child's result or a PR check arrives as a wakeup or notification, and the next wakeup reads it (orchestrate section 4)."
      ;;
    *)
      deny "coordinator-guard: $tool is not on the $STATE coordinator's MCP allowlist; a coordinator uses only the tools listed in mcp_listed."
      ;;
  esac
}

# retired_gate: an inert coordinator keeps only teardown, reads and registry inspection. Its MCP
# tools are decided by mcp_gate; this gate sees the local tools.
retired_gate() {
  case $tool in
    Read | Grep | Glob) exit 0 ;;
    Bash | shell | local_shell | exec_command | unified_exec) bash_gate ;;
    *)
      deny "coordinator-guard: this coordinator is retired; $tool is refused. Only teardown and read tools remain."
      ;;
  esac
}

# candidate_gate: dispatch is disabled until the candidate takes over, and the shell is read-only.
candidate_gate() {
  case $tool in
    Agent | Task)
      deny "coordinator-guard: this candidate is dispatch-disabled until takeover; $tool is refused."
      ;;
    Bash | shell | local_shell | exec_command | unified_exec) bash_gate ;;
    *) exit 0 ;;
  esac
}

# draining_gate: the shift is frozen except the handoff path. Its MCP tools are decided by mcp_gate.
draining_gate() {
  case $tool in
    Agent | Task)
      deny "coordinator-guard: this shift is draining; $tool is frozen."
      ;;
    Bash | shell | local_shell | exec_command | unified_exec) bash_gate ;;
    *) exit 0 ;;
  esac
}

# active_gate: the shell rules; the MCP tools are decided by mcp_gate, where dispatch is open and a
# message to a child may not steer or restart it.
active_gate() {
  case $tool in
    Bash | shell | local_shell | exec_command | unified_exec) bash_gate ;;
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

# Every MCP tool is decided by its state's allowlist, whatever the state.
case $tool in
  mcp__*) mcp_gate ;;
esac

case $STATE in
  retired) retired_gate ;;
  candidate) candidate_gate ;;
  draining) draining_gate ;;
  *) active_gate ;;
esac
exit 0
