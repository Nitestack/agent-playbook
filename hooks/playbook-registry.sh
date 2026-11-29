#!/usr/bin/env bash
# Writes the guard registries, so nobody has to edit their JSON by hand.
#
# Usage:
#   playbook-registry.sh coordinator add <thread-id> [slice] [--marker <handoff-marker>]
#   playbook-registry.sh coordinator remove <thread-id>
#   playbook-registry.sh coordinator retire <own-thread-id> [--keep-task <task-id>]... --confirm-no-children --confirm-no-publishes
#   playbook-registry.sh coordinator pin <thread-id> <slice> <host>/<owner>/<repo>#<shift-issue>   (operator only: run with no thread id; a legacy pin gets its host here once)
#   playbook-registry.sh status [thread-id]
#   playbook-registry.sh renew
#   playbook-registry.sh drain <handoff-marker> [--cancelled]
#   playbook-registry.sh bind-candidate <candidate-thread-id>
#   playbook-registry.sh takeover <predecessor-thread-id> <handoff-marker>
#   playbook-registry.sh abort <handoff-marker>
#   playbook-registry.sh worker add --branch <branch>
#   playbook-registry.sh worker add --path <worktree> [branch]
#   playbook-registry.sh worker add <thread-id> <worktree> [branch]
#   playbook-registry.sh worker remove --branch <branch> | --path <worktree> | <thread-id>
#   playbook-registry.sh review snapshot --branch <branch> [--with-base] [--fetch <remote> <ref>] <repo> <base-oid> <head-oid>
#   playbook-registry.sh review snapshot --worktree [--with-base] [--fetch <remote> <ref>] <repo> <base-oid> <head-oid>
#   playbook-registry.sh review snapshot --worktree-dir <dir> [--with-base] [--fetch <remote> <ref>] <repo> <base-oid> <head-oid>
#   playbook-registry.sh review snapshot --path [--with-base] [--fetch <remote> <ref>] <repo> <base-oid> <head-oid>
#   playbook-registry.sh review snapshot [--with-base] [--fetch <remote> <ref>] <thread-id> <repo> <base-oid> <head-oid>
#     Every review snapshot form takes --pr <owner>/<repo>#<n>. The entry then authorizes this
#     coordinator's verdicts on that PR (see "Records"); the review registry has no other PR link.
#   playbook-registry.sh review add <thread-id> <snapshot-root> [--pr <owner>/<repo>#<n>]
#   playbook-registry.sh review remove --branch <branch> [--keep-branch] | --path <snapshot-root> [--no-force] | <thread-id>
#   playbook-registry.sh record shift-comment|verdict-comment [<host>/]<owner>/<repo>#<number>   (body on stdin)
#   playbook-registry.sh show coordinator|review|worker
#
# The calling thread is $PLAYBOOK_THREAD_ID, else $T3CODE_THREAD_ID.
#
# `record` posts one of the coordinator's own records through gh, so no file is written. The
# body comes on stdin, for example: echo '<body>' | playbook-registry.sh record shift-comment o/r#27
# It needs the entry's pins: the operator sets them once with `coordinator pin <thread-id> <slice>
# <host>/<owner>/<repo>#<shift-issue>`, which records the host, the repo, the shift issue and the
# slice the records are checked against. Every post names the pinned host (`--repo <host>/<owner>/<repo>`),
# so no gh default host is ever used. A pin written before hosts were recorded has a repo and an issue
# but no host: it refuses every record until the operator confirms the host once, with the same command
# (see "Records" below). A coordinator never pins, and an unpinned entry refuses every record. A
# verdict goes only to a PR that this coordinator registered with `review snapshot` or `review add`
# and `--pr`: the registration authorizes it, and no PR label is read. The body is validated before
# the post, and the post runs under the coordinators lock. A verdict's post also runs under the
# reviews lock, taken second, so `review remove` cannot drop its entry first. `takeover` copies the
# pins to the successor. See "Records" below.
#
# Coordinator lifecycle (entries of coordinator-threads.json):
#   active     --renew--> active (new generation, started_at kept, cancel_count kept)
#   active     --drain <marker>--> draining (15 minute drain deadline)
#   draining   --coordinator add <tid> --marker <m>--> tid is a candidate bound to the marker
#                 (without the marker: another slice enrolls as active, the drained slice is refused)
#   draining   --bind-candidate <tid>--> tid is a candidate (explicit, for an existing thread)
#   candidate  --takeover <pred> <marker>--> candidate becomes active, pred retired (one step)
#   draining   --abort <marker>--> active again, the bound candidate is retired
#   active     --retire (own thread, no live child, no open publish)--> retired
# A retired entry is never deleted by these commands; the guards keep it inert.
# `coordinator remove <candidate>` clears the predecessor's candidate pointer too.
# Several unsliced active coordinators are allowed (see coordinator_add).
#
# Registry files, read by the guards. Each is a map whose keys are thread ids, or
# absolute canonical directories for path registrations (see below):
#   coordinator: ${PLAYBOOK_COORDINATOR_REGISTRY:-$HOME/.local/state/agent-playbook/coordinator-threads.json}
#   review:      ${PLAYBOOK_REVIEW_REGISTRY:-$HOME/.local/state/agent-playbook/review-threads.json}
#   worker:      ${PLAYBOOK_WORKER_REGISTRY:-$HOME/.local/state/agent-playbook/worker-threads.json}
# Every change takes a lock and replaces the file atomically.
#
# Path registrations bind a child before its thread exists. `worker add --path`
# and `review snapshot --path` key the entry by the canonical worktree or snapshot
# root; `review snapshot --worktree` keys it by the review worktree root. Launch the
# child with that directory as its working directory, and its
# first tool call is guarded: the guards resolve the session directory with
# realpath and match the deepest registered directory that contains it. Remove the
# entry with `worker remove --path` or `review remove --path` once the child has
# finished. A removed entry unguards a still-running child, so remove it last. A removal is
# refused when its target is the caller's own worktree or branch (refuse_own_target): the
# target is resolved through git, so a subdirectory of a worktree names that worktree.
#
# `review snapshot` exports the head commit into a fresh directory, tree/, blob
# for blob: no checkout, no smudge, EOL or export-ignore attributes, no .git.
# With --with-base the base commit goes to base/ in the same directory. Gitlinks
# (submodules) and unknown modes are refused. REVIEW.patch (base..head) sits
# beside them, everything is made read-only, and the snapshot is registered: under
# its thread id, or under its root with --path. `review remove` unregisters it and
# deletes the snapshot only when it is the one `review snapshot` made.
#
# Branch registrations are the T3 Code form. T3 Code creates the child's worktree at
# launch and checks out exactly the branch the launch names, so the branch is known
# before the launch and the path is not. `worker add --branch <b>` and
# `review snapshot --branch <b>` key the entry "branch:<b>"; the guards match the
# branch of the session directory (see guard-lib.sh). Register before the launch,
# and remove the entry after the child has finished (`worker remove --branch`,
# `review remove --branch`). `worker remove --branch` also removes the worktree that holds the
# branch, but only when it is still on the branch, has nothing uncommitted or untracked, and every
# commit of the branch is on a remote-tracking ref (worker_removable). Otherwise it exits 1 and
# changes nothing: the worktree, the entry and its path key all stay. The branch itself is kept, so
# a fix round can relaunch a worker on it. The first match also pins the session thread id (a key
# with "pinned_to"), by branch or by path. The first match of a branch key records the worktree of
# the session as a path key in the same registry (sticky binding), so a detached HEAD
# in that worktree, during a rebase, stays guarded. Removing the branch removes that
# path key with it, in the same locked write. A second worktree on the same branch is
# refused by its guard, and nothing is recorded for it. A branch can be registered once
# per registry, and never a protected or the default branch. A review branch must start with `review/`. The
# review teardown removes the worktree T3 Code made on the review branch, without --force,
# and deletes the branch when it holds no commit beyond origin/<default>; a branch with
# commits is kept and named on stderr. When git refuses the worktree (dirty or locked) the
# teardown exits 1 before anything is unregistered or deleted. `--keep-branch` does the same
# but never deletes the branch. A caller
# that owns the branch (safe-cleanup) deletes it afterwards with `git branch -d`.
#
# `review snapshot --worktree` is the form for a reviewer launched into a T3 Code
# worktree (T3 accepts only git worktrees as a launch directory). It makes a detached
# review worktree of head-oid under $PLAYBOOK_WORKTREES_ROOT (default
# ~/.local/state/agent-playbook/worktrees), builds the snapshot in its
# .playbook-review/ subdirectory and registers the WORKTREE ROOT as the path key. The
# reviewer guard then confines Read, Grep and Glob to that subdirectory, so the
# worktree's .git and checkout stay unreadable. It prints the worktree root, then the
# snapshot root. `--worktree-dir <dir>` takes a review worktree that a coordinator
# created with `git worktree add --detach`, instead of making one. `review remove
# --path <worktree-root>` removes the snapshot, the registration and the worktree.
# `review remove --path <worktree-root> --no-force` is the non-forcing form that safe-cleanup
# uses. It first refuses a locked worktree or, while its directory exists, one that holds anything
# beyond the snapshot; only then does it delete the snapshot and run `git worktree remove` without
# --force. A refusal exits 1, and the worktree, its snapshot and its registration all stay, so the
# child stays guarded.

set -euo pipefail
here=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")
# shellcheck source=guard-lib.sh
. "$here/guard-lib.sh"

statedir=$HOME/.local/state/agent-playbook
coordinators=${PLAYBOOK_COORDINATOR_REGISTRY:-$statedir/coordinator-threads.json}
reviews=${PLAYBOOK_REVIEW_REGISTRY:-$statedir/review-threads.json}
workers=${PLAYBOOK_WORKER_REGISTRY:-$statedir/worker-threads.json}

# Effective lifecycle state of an entry: the `state` field, else from `draining`.
# Prepended to every filter that needs it.
JQ_STATE='def st: .state // (if .draining == true then "draining" else "active" end);'

LOCK=""
LOCK2=""
LOCK_TRAP=""

die() {
  printf 'playbook-registry: %s\n' "$1" >&2
  exit 1
}

usage() {
  sed -n '/^# Usage:/,/^# The calling/{s/^# //;/^The calling/d;p}' "${BASH_SOURCE[0]}" >&2
  exit 1
}

# need <count> <min> <max>: the argument count must be in range, else usage.
need() {
  [ "$1" -ge "$2" ] && [ "$1" -le "$3" ] || usage
}

now_iso() {
  date -u +%Y-%m-%dT%H:%M:%SZ
}

# lock_take <file>: take <file>.lock (a mkdir lock, see guard-lib.sh), waiting about 10 seconds.
# A lock is broken only when its owner is provably dead or its pid was reused. A live owner's
# lock is never broken, however old it is: the call refuses after the wait. The EXIT trap
# releases it if the process dies first; lock_release restores the trap the caller had.
lock_take() {
  local file=$1
  (umask 077 && mkdir -p -- "$(dirname -- "$file")")
  LOCK=$file.lock
  lock_acquire "$LOCK" 100 || die "cannot take the lock $LOCK: it is held, or its stale lock could not be broken; a message above, if any, says which"
  LOCK_TRAP=$(trap -p EXIT)
  trap '[ -z "${LOCK2:-}" ] || lock_free "$LOCK2"; [ -z "${LOCK:-}" ] || lock_free "$LOCK"' EXIT
}

# lock_take_second <file>: take <file>.lock while the lock of lock_take is held. The order is fixed
# and the only nesting in this file: the coordinators lock first, then the reviews lock (record_write
# for a verdict). No path takes them the other way round, so no two writers wait for each other.
# Returns 1, with nothing held, when the lock stays busy for the wait. lock_release drops it first.
lock_take_second() {
  LOCK2=$1.lock
  if ! lock_acquire "$LOCK2" 100; then
    LOCK2=""
    return 1
  fi
}

# lock_release: drop the lock now and put back the caller's EXIT trap. A second lock (lock_take_second)
# is dropped before the first, the reverse of the order it was taken in.
lock_release() {
  if [ -n "$LOCK2" ]; then
    lock_free "$LOCK2"
  fi
  LOCK2=""
  if [ -n "$LOCK" ]; then
    lock_free "$LOCK"
  fi
  LOCK=""
  trap - EXIT
  if [ -n "$LOCK_TRAP" ]; then
    eval "$LOCK_TRAP"
  fi
  LOCK_TRAP=""
}

# write_registry <file> <jq filter> [jq args...]: replace the registry with the
# filter's result. The caller holds the lock. Returns 1 when jq refuses.
write_registry() {
  local file=$1 filter=$2 tmp
  shift 2
  if [ ! -e "$file" ]; then
    (umask 077 && printf '{}\n' >"$file")
  fi
  jq -e 'type == "object" and (has("threads") | not)' "$file" >/dev/null 2>&1 \
    || die "$file is not a {\"<thread-id>\": {...}} object; fix or remove it"
  tmp=$(mktemp -- "$file.XXXXXX")
  if ! jq "$@" "$filter" "$file" >"$tmp"; then
    rm -f -- "$tmp"
    return 1
  fi
  mv -f -- "$tmp" "$file"
}

# update <file> <jq filter> [jq args...]: apply the filter to the registry under the lock.
update() {
  local file=$1
  lock_take "$file"
  if ! write_registry "$@"; then
    lock_release
    die "could not update $file"
  fi
  lock_release
}

# field <thread-id> <jq expression>: one value of a coordinator entry (caller holds the lock).
field() {
  jq -r --arg t "$1" ".[\$t] | $2" "$coordinators"
}

# registry_membership <doc> <key>: prints "present" or "missing" for the copy of a registry
# held in <doc>, or "invalid" when that copy is not exactly one JSON object (empty, malformed,
# an array, a scalar or several values). The slurp (-s) makes the one-object test part of the
# same read: an empty document has no value to test, so it is never taken for "no entry". Only
# "missing" comes from a valid registry without the key, so a failed read is never taken for
# an absent entry. Callers read the file once into <doc> and pass that copy to every check.
registry_membership() {
  local m=""
  m=$(printf '%s' "$1" | jq -r -s --arg k "$2" \
    'if length != 1 or (.[0] | type) != "object" then "invalid" elif (.[0] | has($k)) then "present" else "missing" end' 2>/dev/null) || m=""
  case $m in
    present | missing) printf '%s\n' "$m" ;;
    *) printf 'invalid\n' ;;
  esac
}

# registry_field <doc> <key> <jq expression>: the value of the expression applied to the entry
# under <key> in the copy held in <doc>. It exits 1 when the copy is not exactly one JSON object,
# so the caller dies instead of using an empty value.
registry_field() {
  printf '%s' "$1" | jq -r -s --arg k "$2" \
    'if length == 1 and (.[0] | type) == "object" then (.[0] | .[$k] | '"$3"') else error("not one object") end' 2>/dev/null
}

require_caller() {
  local tid
  tid=$(thread_id)
  [ -n "$tid" ] || die "this needs PLAYBOOK_THREAD_ID or T3CODE_THREAD_ID"
  printf '%s' "$tid"
}

# ── Coordinators ───────────────────────────────────────────────────────

# coordinator add <thread-id> [slice] [--marker <handoff-marker>]: enrolls a thread. An
# existing entry is never changed. While one shift is draining, the enrollment depends on
# the marker:
#   - with --marker <m> (the Handoff Packet's marker): the thread is the successor, bound as
#     the candidate of that shift. It cannot dispatch until `takeover`. Only one candidate
#     may be bound, and the slice must match the draining shift;
#   - without it, for a slice other than the draining one: the thread is enrolled as an
#     active coordinator, so an unrelated thread never takes the successor's place;
#   - without it, for the draining slice (or with no slice when the draining shift has none):
#     refused, because it could be the successor without the marker.
# Outside a drain, a marker matches nothing and is refused. An active enrollment refuses a
# slice that another active or draining coordinator already owns (the check of `takeover`).
# Several active coordinators without a slice are allowed on purpose: the registry keys
# ownership by slice only, so an unsliced coordinator owns no slice and cannot collide with
# another. Give a slice to make an owner unique.
coordinator_add() {
  local tid=$1 slice=${2:-} marker=${3:-}
  [ -n "$tid" ] || die "the thread id must not be empty"
  lock_take "$coordinators"
  if ! write_registry "$coordinators" "$JQ_STATE"'
    def enroll_active:
      if $s != "" and any(to_entries[]; (.key != $t) and ((.value | st) == "active" or (.value | st) == "draining")
                          and ((.value.slice // "") == $s))
      then error("coordinator add: slice \($s) already has an active or draining owner")
      else .[$t] = ({state: "active", draining: false, generation: 1, started_at: $now, cancel_count: 0}
                    + (if $s == "" then {} else {slice: $s} end))
      end;
    if has($t) then .
    else
      ([to_entries[] | select((.value | st) == "draining") | .key]) as $d
      | if ($d | length) > 1 then
          error("coordinator add: more than one shift is draining; the owner must resolve it")
        elif ($d | length) == 0 then
          if $m != "" then error("coordinator add: no shift is draining under handoff marker \($m)")
          else enroll_active end
        else ($d[0]) as $p
          | if $m != "" then
              if $m != (.[$p].handoff_marker // "") then
                error("coordinator add: the handoff marker does not match the draining shift \($p)")
              elif (.[$p].candidate // "") != "" then
                error("coordinator add: \($p) is already bound to candidate \(.[$p].candidate)")
              elif $s != "" and $s != (.[$p].slice // "") then
                error("coordinator add: slice \($s) is not the draining slice \(.[$p].slice // "")")
              else .[$p].candidate = $t
                | .[$t] = {state: "candidate", draining: false, predecessor: $p,
                           handoff_marker: (.[$p].handoff_marker // ""), slice: (.[$p].slice // ""),
                           generation: (.[$p].generation // 1), started_at: $now}
              end
            elif $s == (.[$p].slice // "") then
              error("coordinator add: slice \(if $s == "" then "(none)" else $s end) is draining under \($p); enroll the successor with --marker <handoff-marker>, or give another slice")
            else enroll_active
            end
        end
    end
  ' --arg t "$tid" --arg now "$(now_iso)" --arg s "$slice" --arg m "$marker"; then
    lock_release
    die "could not enroll $tid"
  fi
  lock_release
}

# coordinator_add_cmd <thread-id> [slice] [--marker <handoff-marker>]: parses the arguments
# of `coordinator add`, in any order after the thread id.
coordinator_add_cmd() {
  local tid=$1 slice="" marker="" slice_set=0
  shift
  while [ $# -gt 0 ]; do
    case $1 in
      --marker)
        [ $# -ge 2 ] && [ -n "$2" ] && [[ $2 != --* ]] || usage
        marker=$2
        shift 2
        ;;
      --*) usage ;;
      *)
        [ "$slice_set" = 0 ] || usage
        slice=$1
        slice_set=1
        shift
        ;;
    esac
  done
  coordinator_add "$tid" "$slice" "$marker"
}

# coordinator remove <thread-id>: refused while the entry has a pending candidate (a candidate
# still in its candidate state). Removing the predecessor would strand that candidate, which
# could then neither take over nor be retired by its predecessor. The owner runs `abort` (the
# predecessor resumes and the candidate is retired) or lets the candidate `takeover` first.
# Removing a candidate clears the candidate pointer of its predecessor (any entry that names
# the removed thread as its candidate), so the predecessor can bind another successor.
coordinator_remove() {
  [ -n "$1" ] || die "the thread id must not be empty"
  update "$coordinators" "$JQ_STATE"'
    (.[$t].candidate // "") as $c
    | if $c != "" and has($c) and ((.[$c] | st) == "candidate") then
        error("coordinator remove: \($t) has a pending candidate \($c); run abort, or let the candidate take over, first")
      else
        del(.[$t])
        | with_entries(if (.value | type) == "object" and .value.candidate == $t
                       then .value |= del(.candidate) else . end)
      end
  ' --arg t "$1"
}

# coordinator retire <own-thread-id> [--keep-task <task-id>]... --confirm-no-children --confirm-no-publishes:
# the active coordinator ends its shift. It replaces a hand unregistration at shift end, and it refuses
# unless all of these hold:
#   - the id is the caller's own thread and its entry is active. A draining or candidate
#     entry needs `abort` or `takeover` first. A retired entry is a no-op;
#   - no worker or review entry is registered. Those registries hold every child a guard
#     binds, so a live child of any shift on this host blocks the retire (host-local);
#   - --confirm-no-children: the caller read the host's task listing and it shows no live
#     child thread or delegated task. Subagents are never registered, so this flag records
#     that check and the registry cannot make it itself;
#   - --confirm-no-publishes: no publish is open. The registry does not track publishes.
# --keep-task <task-id> (repeatable) names a task the teardown must never delete: the id of each
# task on a held line of the final shift record, and its old id. It is stored as `kept_tasks` on
# the entry, so the teardown reads it from the registry: a retired shell may read the registry and
# not the record.
# A retired entry stays in the file, as `takeover` leaves a predecessor. The guard then
# keeps the thread inert (teardown and reads only). `retired_by: "retire"` marks a slice
# retirement, which the teardown tells apart from a takeover retirement.
coordinator_retire() {
  local want=$1 confirm_children=0 confirm_publishes=0 f keys tid kept_json
  local live=() kept=()
  shift
  while [ $# -gt 0 ]; do
    case $1 in
      --confirm-no-children) confirm_children=1 ;;
      --confirm-no-publishes) confirm_publishes=1 ;;
      --keep-task)
        [ $# -ge 2 ] || usage
        case $2 in '' | -* | *[[:space:]]*) usage ;; esac
        kept+=("$2")
        shift
        ;;
      *) usage ;;
    esac
    shift
  done
  kept_json=$(jq -nc '$ARGS.positional | unique' --args ${kept[@]+"${kept[@]}"})
  tid=$(require_caller)
  [ -n "$want" ] || die "coordinator retire needs the thread id"
  [ "$want" = "$tid" ] || die "coordinator retire: a coordinator retires only its own thread ($tid), not $want"
  [ "$confirm_children" = 1 ] && [ "$confirm_publishes" = 1 ] \
    || die "coordinator retire needs --confirm-no-children and --confirm-no-publishes, after the host task listing and the publish records show nothing open"
  for f in "$workers" "$reviews"; do
    [ -e "$f" ] || continue
    # One read that also checks the shape: empty, malformed, an array or several values are
    # unknown state, never "no children".
    keys=$(jq -r -s 'if length == 1 and (.[0] | type) == "object" then .[0] | keys | join(", ") else error("not one object") end' "$f" 2>/dev/null) \
      || die "cannot read $f; retire refuses until it is readable"
    [ -z "$keys" ] || live+=("$keys")
  done
  [ ${#live[@]} -eq 0 ] || die "coordinator retire refused: registered children are live: ${live[*]}"
  lock_take "$coordinators"
  if ! write_registry "$coordinators" "$JQ_STATE"'
    if has($t) | not then error("coordinator retire: \($t) is not registered")
    elif (.[$t] | st) == "retired" then .
    elif (.[$t] | st) != "active" then
      error("coordinator retire: \($t) is \(.[$t] | st); only an active coordinator retires (run abort, or let the candidate take over, first)")
    else .[$t] += {state: "retired", draining: true, retired_at: $now, retired_by: "retire", kept_tasks: $k}
    end
  ' --arg t "$tid" --arg now "$(now_iso)" --argjson k "$kept_json"; then
    lock_release
    die "could not retire $tid"
  fi
  lock_release
  printf 'retired: %s\n' "$tid"
}

# status [thread-id]: the lifecycle state of a coordinator, read only. Success prints the
# state (exit 0). A failure exits 1 and prints one of these on stderr; callers tell them
# apart by the text:
#   no coordinator registry at <path>                 the file is absent: confirmed unregistered
#   thread <id> is not registered                     the file is valid and has no entry: confirmed unregistered
#   cannot read or parse the coordinator registry ... unknown: stop and report, never unregistered
# Any other failure (for example, no caller thread id) is unknown as well. The file is read
# once: membership and the report both come from that copy, and nothing is printed on stdout
# unless the report was built from it.
status() {
  local tid=${1:-} doc="" member="" out=""
  [ -n "$tid" ] || tid=$(require_caller)
  [ -e "$coordinators" ] || die "no coordinator registry at $coordinators"
  doc=$(cat -- "$coordinators" 2>/dev/null) || doc=""
  member=$(registry_membership "$doc" "$tid")
  case $member in
    present) ;;
    missing) die "thread $tid is not registered" ;;
    *) die "cannot read or parse the coordinator registry at $coordinators" ;;
  esac
  out=$(printf '%s' "$doc" | jq -r --arg t "$tid" --arg now "$(now_iso)" "$JQ_STATE"'
    .[$t] as $e
    | ($e.started_at) as $s
    | (if $s then (($now | fromdateiso8601) - ($s | fromdateiso8601)) else null end) as $age
    | ([
        "thread: \($t)",
        "state: \($e | st)",
        "slice: \($e.slice // "")",
        "generation: \($e.generation // 1)",
        "started_at: \($s // "unknown")",
        "age_seconds: \($age // "unknown")",
        "cancel_count: \($e.cancel_count // 0)"
      ]
      + (if $e.drain_deadline then ["drain_deadline: \($e.drain_deadline)"] else [] end)
      + [(if ($age // -1) >= 21600 then "ROTATE_DUE: age>=6h" else "ROTATE_DUE: no" end)])
    | .[]
  ') || die "cannot read or parse the coordinator registry at $coordinators"
  printf '%s\n' "$out"
}

# renew: a registered active coordinator starts a new generation of its shift. The shift start
# (started_at) is kept: a renew is not a new shift, so it never hides an overdue shift from
# `status`. Only a real rotation (a takeover, or a committed shift record) starts a new shift.
renew() {
  local tid slice gen cc
  tid=$(require_caller)
  lock_take "$coordinators"
  if ! write_registry "$coordinators" "$JQ_STATE"'
    if has($t) and ((.[$t] | st) == "active") then
      .[$t] |= (.generation = ((.generation // 1) + 1) | .state = "active" | .draining = false)
    else error("renew: \($t) is not a registered active coordinator") end
  ' --arg t "$tid" --arg now "$(now_iso)"; then
    lock_release
    die "could not renew $tid"
  fi
  slice=$(field "$tid" '.slice // "(none)"')
  gen=$(field "$tid" '.generation // 1')
  cc=$(field "$tid" '.cancel_count // 0')
  lock_release
  cat <<EOF
recovery packet
  thread:       $tid
  slice:        $slice
  generation:   $gen
  cancel_count: $cc
  recovery:
    1. Read the slice brief, then the PRs, workers and scheduled tasks you own.
    2. Run: playbook-registry.sh status   (before any dispatch)
    3. Continue the slice; drain with a fresh handoff marker when a successor is needed.
EOF
}

# drain <marker> [--cancelled]: the calling coordinator starts its handoff.
drain() {
  local tid marker=$1 cancelled=0 deadline cc gen
  tid=$(require_caller)
  [ -n "$marker" ] && [[ $marker != --* ]] || die "the handoff marker must not be empty or an option"
  case ${2:-} in
    '') ;;
    --cancelled) cancelled=1 ;;
    *) usage ;;
  esac
  deadline=$(date -u -d '+15 minutes' +%Y-%m-%dT%H:%M:%SZ)
  lock_take "$coordinators"
  if ! write_registry "$coordinators" "$JQ_STATE"'
    if has($t) and ((.[$t] | st) != "retired" and (.[$t] | st) != "candidate") then
      .[$t] |= (. + {state: "draining", draining: true, handoff_marker: $m, drain_deadline: $deadline}
                | .cancel_count = ((.cancel_count // 0) + $c))
    else error("drain: \($t) is not a registered coordinator that can drain") end
  ' --arg t "$tid" --arg m "$marker" --arg deadline "$deadline" --argjson c "$cancelled"; then
    lock_release
    die "could not drain $tid"
  fi
  cc=$(field "$tid" '.cancel_count // 0')
  gen=$(field "$tid" '.generation // 1')
  lock_release
  printf 'drain_deadline: %s\ncancel_count: %s\n' "$deadline" "$cc"
  if [ "$cc" -ge 2 ]; then
    printf 'ESCALATE_OWNER: cancel_count is %s; the owner must decide before another drain\n' "$cc"
  fi
  cat <<EOF
handoff packet
  predecessor: $tid (generation $gen, cancel_count $cc)
  handoff_marker: $marker
  successor: launch a new thread with this packet as its first message (it carries
    the marker). Its first step is: playbook-registry.sh coordinator add <its-own-thread-id> --marker $marker
    which binds it as the candidate of this shift, since the shift is draining. Without the
    marker the call does not bind it.
  then the successor runs: playbook-registry.sh takeover $tid $marker
EOF
}

# bind-candidate <candidate-thread-id>: a draining coordinator names its successor.
bind_candidate() {
  local tid cand=$1
  tid=$(require_caller)
  [ -n "$cand" ] || die "the candidate thread id must not be empty"
  [ "$cand" != "$tid" ] || die "a coordinator cannot be its own candidate"
  lock_take "$coordinators"
  if ! write_registry "$coordinators" "$JQ_STATE"'
    if has($t) | not then error("bind-candidate: \($t) is not registered")
    elif (.[$t] | st) != "draining" then error("bind-candidate: \($t) is not draining")
    elif ((.[$t].candidate // "") != "" and .[$t].candidate != $c) then
      error("bind-candidate: \($t) is already bound to \(.[$t].candidate)")
    elif has($c) and ((.[$c] | st) != "candidate" or .[$c].predecessor != $t) then
      error("bind-candidate: \($c) is already registered (\(.[$c] | st))")
    else
      .[$t].candidate = $c
      | .[$c] = {state: "candidate", draining: false, predecessor: $t,
                 handoff_marker: (.[$t].handoff_marker // ""), slice: (.[$t].slice // ""),
                 generation: (.[$t].generation // 1), started_at: $now}
    end
  ' --arg t "$tid" --arg c "$cand" --arg now "$(now_iso)"; then
    lock_release
    die "could not bind $cand"
  fi
  lock_release
  printf 'candidate bound: %s (predecessor %s)\n' "$cand" "$tid"
  printf 'the candidate must now run: playbook-registry.sh takeover %s <handoff-marker>\n' "$tid"
}

# takeover <predecessor-thread-id> <handoff-marker>: the candidate becomes the
# active coordinator and the predecessor is retired, in one locked write.
takeover() {
  local tid pred=$1 marker=$2 gen
  tid=$(require_caller)
  [ -n "$pred" ] && [ -n "$marker" ] || die "takeover needs <predecessor-thread-id> <handoff-marker>"
  [ "$pred" != "$tid" ] || die "a coordinator cannot take over from itself"
  lock_take "$coordinators"
  if ! write_registry "$coordinators" "$JQ_STATE"'
    (.[$p].slice // "") as $s
    | if has($t) and (.[$t] | st) == "active" and (.[$t].predecessor // "") == $p
         and has($p) and (.[$p] | st) == "retired" and (.[$p].successor // "") == $t then
        .
      elif has($p) | not then error("takeover: predecessor \($p) is not registered")
      elif (.[$p] | st) != "draining" then error("takeover: predecessor \($p) is not draining")
      elif (.[$p].handoff_marker // "") != $m then error("takeover: the handoff marker does not match")
      elif ((.[$p].candidate // "") != "" and .[$p].candidate != $t) then
        error("takeover: \($p) is bound to candidate \(.[$p].candidate), not \($t)")
      elif has($t) and (.[$t] | st) != "candidate" then error("takeover: \($t) is \(.[$t] | st), not a candidate")
      elif $s != "" and any(to_entries[];
              .key != $p and .key != $t and ((.value | st) == "active" or (.value | st) == "draining")
              and ((.value.slice // "") == $s)) then
        error("takeover: slice \($s) already has an active or draining owner")
      else
        .[$t] = ({state: "active", draining: false, generation: ((.[$p].generation // 1) + 1),
                  started_at: $now, cancel_count: (.[$p].cancel_count // 0), predecessor: $p, slice: $s}
                 + (.[$p] | {record_host, record_repo, shift_issue} | with_entries(select(.value != null and .value != ""))))
        | .[$p] += {state: "retired", draining: true, retired_at: $now, successor: $t, retired_by: "takeover"}
      end
  ' --arg t "$tid" --arg p "$pred" --arg m "$marker" --arg now "$(now_iso)"; then
    lock_release
    die "could not take over from $pred"
  fi
  gen=$(field "$tid" '.generation // 1')
  lock_release
  printf 'took over from %s: %s is active at generation %s\n' "$pred" "$tid" "$gen"
}

# abort <handoff-marker>: the draining coordinator resumes; its candidate is retired.
abort() {
  local tid marker=$1
  tid=$(require_caller)
  [ -n "$marker" ] || die "the handoff marker must not be empty"
  lock_take "$coordinators"
  if ! write_registry "$coordinators" "$JQ_STATE"'
    if has($t) | not then error("abort: \($t) is not registered")
    elif (.[$t] | st) != "draining" or (.[$t].handoff_marker // "") != $m then
      error("abort: \($t) is not draining under this handoff marker")
    else
      (.[$t].candidate // "") as $c
      | (if $c != "" and has($c) and (.[$c] | st) == "candidate"
           then .[$c] += {state: "retired", draining: true, retired_at: $now, retired_by: "abort"}
           else . end)
      | .[$t] |= (del(.handoff_marker, .drain_deadline, .candidate) | .state = "active" | .draining = false)
    end
  ' --arg t "$tid" --arg m "$marker" --arg now "$(now_iso)"; then
    lock_release
    die "could not abort the handoff of $tid"
  fi
  lock_release
  printf 'handoff aborted: %s is active again\n' "$tid"
}

# ── Workers ────────────────────────────────────────────────────────────

# path_key <dir>: the canonical directory a path registration keys on. It must be an
# existing directory, and not the file-system root, the home directory, or a
# directory that contains the calling shell: such a key would guard unrelated
# sessions, the coordinator included. Call it as `key=$(path_key "$x") || exit 1`.
path_key() {
  local d here home=""
  d=$(realpath -e -- "$1" 2>/dev/null) || d=""
  [ -n "$d" ] && [ -d "$d" ] || die "$1 is not a directory"
  [ "$d" != / ] || die "the file-system root cannot be registered by path"
  if [ -n "${HOME:-}" ]; then home=$(realpath -e -- "$HOME" 2>/dev/null) || home=""; fi
  [ -z "$home" ] || [ "$d" != "$home" ] || die "$d is the home directory; register a worktree instead"
  here=$(realpath -m -- "$PWD")
  path_inside "$here" "$d" && die "$d contains this shell ($here); register the worktree, not a directory above the caller"
  printf '%s' "$d"
}

# worker add <thread-id> <worktree> [branch]: the thread form, for a thread that
# already exists. A thread id never starts with "/", so it cannot collide with a
# path key.
worker_add() {
  local tid=$1 wt branch=${3:-}
  [ -n "$tid" ] || die "the thread id must not be empty"
  case $tid in /*) die "a thread id must not start with /" ;; esac
  wt=$(realpath -e -- "$2" 2>/dev/null) || wt=""
  [ -n "$wt" ] && [ -d "$wt" ] || die "worktree $2 is not a directory"
  update "$workers" '.[$t] = {worktree: $wt} + (if $b == "" then {} else {branch: $b} end)' \
    --arg t "$tid" --arg wt "$wt" --arg b "$branch"
}

# worker add --path <worktree> [branch]: keyed by the canonical worktree, before the
# child is launched into it. Its first tool call is then guarded.
worker_add_path() {
  local key branch=${2:-}
  key=$(path_key "$1") || exit 1
  update "$workers" '.[$k] = {worktree: $k} + (if $b == "" then {} else {branch: $b} end)' \
    --arg k "$key" --arg b "$branch"
}

worker_remove() {
  [ -n "$1" ] || die "the thread id must not be empty"
  update "$workers" 'del(.[$t])' --arg t "$1"
}

# worker remove --path <worktree>: unregister the directory. Run it after the child
# has finished, because the child is unguarded from this moment on.
worker_remove_path() {
  local key
  [ -n "$1" ] || die "the worktree must not be empty"
  key=$(realpath -m -- "$1") || die "cannot resolve $1"
  update "$workers" "$JQ_KEY_DROP" --arg k "$key"
}

# ── Branches ───────────────────────────────────────────────────────────

# check_branch <name>: a plain branch name that git accepts, which is neither HEAD,
# nor protected, nor the default branch. Dies otherwise.
check_branch() {
  local name=$1 default=${PLAYBOOK_DEFAULT_BRANCH:-main}
  case $name in
    '' | -*) die "the branch name must not be empty or start with -" ;;
  esac
  git check-ref-format --branch "$name" >/dev/null 2>&1 || die "$name is not a valid branch name"
  [ "$name" != HEAD ] || die "HEAD is not a branch name"
  if protected_branch "$name" || [ "$name" = "$default" ]; then
    die "$name is protected or the default branch; a branch registration must not name it"
  fi
}

# branch_registered <file> <branch>: die when the registry already keys <branch>.
branch_registered() {
  local file=$1 doc=""
  [ -e "$file" ] || return 0
  doc=$(cat -- "$file" 2>/dev/null) || doc=""
  case $(registry_membership "$doc" "branch:$2") in
    missing) ;;
    present) die "branch $2 is already registered in $file" ;;
    *) die "cannot read or parse $file; branch $2 cannot be checked" ;;
  esac
}

# worker add --branch <branch>: registers the branch of a worker that T3 Code launches
# on it. The branch must not already key an entry, nor be the branch of another worker
# entry (a thread-form or path-form one), because two bindings would push the same branch.
worker_add_branch() {
  local b=$1
  check_branch "$b"
  branch_registered "$workers" "$b"
  update "$workers" '
    if has($k) or any(.[]; (.branch // "") == $b) then error("worker add: branch \($b) is already registered to an entry")
    else .[$k] = {branch: $b} end
  ' --arg k "branch:$b" --arg b "$b"
}

# JQ_BRANCH_DROP: drops the branch key $k, and every entry that a branch binding recorded
# for $b: its path key and the thread pins (guard-lib.sh, record_sticky_path). Used with
# --arg k "branch:<b>" and --arg b "<b>", in one locked write. A worktree's pins go with
# it, so a stale pin never binds a later worktree on the same branch.
JQ_BRANCH_DROP='
  with_entries(select((.key == $k or (((.value | type) == "object") and (.value.branch_bound == true) and (.value.branch == $b))) | not))
'

# JQ_KEY_DROP: drops the key $k and the thread pins that point at it (pinned_to == $k), in
# one locked write. Used with --arg k "<key>".
JQ_KEY_DROP='
  with_entries(select((.key == $k or (((.value | type) == "object") and (.value.pinned_to == $k))) | not))
'

# worker_removable <common-dir> <worktree> <branch>: 0 when the worktree is still on <branch>, has
# nothing uncommitted or untracked, and every commit of the branch is reachable from a remote-tracking
# ref (pushed). Otherwise it names the reason on stderr and returns 1.
worker_removable() {
  local common=$1 wt=$2 name=$3 head="" status="" ahead=""
  head=$(git -C "$wt" symbolic-ref -q HEAD 2>/dev/null) || head=""
  if [ "$head" != "refs/heads/$name" ]; then
    echo "playbook-registry: $wt is not on $name (detached or switched); kept" >&2
    return 1
  fi
  status=$(git -C "$wt" status --porcelain 2>/dev/null) \
    || { echo "playbook-registry: cannot read the status of $wt; kept" >&2; return 1; }
  if [ -n "$status" ]; then
    echo "playbook-registry: $wt has uncommitted or untracked changes; kept" >&2
    return 1
  fi
  ahead=$(git --git-dir="$common" rev-list --count "refs/heads/$name" --not --remotes 2>/dev/null) || ahead=""
  case $ahead in
    0) return 0 ;;
    '') echo "playbook-registry: cannot count the commits of $name that are not pushed; kept" >&2 ;;
    *) echo "playbook-registry: $name has $ahead commit(s) that are not pushed; kept" >&2 ;;
  esac
  return 1
}

# worker remove --branch <branch>: the teardown of a branch-keyed worker. The worktree that holds the
# branch is removed first, and only when worker_removable accepts it; git's own refusal (a locked
# worktree) also stops it. Any refusal exits 1 before the registration is touched, so the entry, its
# path key and the worktree all stay, and the worktree stays guarded. The branch itself is kept, so a
# fix round can relaunch a worker on it. Run it after the worker has finished, because the worker is
# unguarded once its entry is removed.
worker_remove_branch() {
  local name=$1 doc="{}" member="" bound="" p common="" wt="" key="branch:$1"
  [ -n "$name" ] || die "the branch must not be empty"
  lock_take "$workers"
  if [ -e "$workers" ]; then
    doc=$(cat -- "$workers" 2>/dev/null) || { lock_release; die "cannot read $workers; nothing is removed"; }
  fi
  member=$(registry_membership "$doc" "$key")
  if [ "$member" = invalid ]; then
    lock_release
    die "cannot read or parse $workers; nothing is removed"
  fi
  # The paths this branch's guard bound (sticky path keys). Any of them names the repository.
  bound=$(printf '%s' "$doc" | jq -r --arg b "$name" \
    '[to_entries[] | select((.value | type) == "object" and .value.branch_bound == true and .value.branch == $b) | .key] | .[]')
  while IFS= read -r p; do
    [ -n "$p" ] && [ -d "$p" ] || continue
    common=$(git -C "$p" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || common=""
    [ -z "$common" ] || break
  done <<<"$bound"
  if [ -z "$common" ]; then
    common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || common=""
  fi
  if [ -n "$common" ]; then
    # Every existing worktree that the branch's guard bound must pass the checks, and a detached one
    # too: git lists a detached worktree without its branch, so the listing below cannot find it.
    while IFS= read -r p; do
      [ -n "$p" ] && [ -d "$p" ] || continue
      pc=$(git -C "$p" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || pc=""
      [ "$pc" = "$common" ] || continue
      if ! worker_removable "$common" "$p" "$name"; then
        lock_release
        die "the worktree $p of branch $name is kept, so the registration is kept too"
      fi
    done <<<"$bound"
    wt=$(branch_worktree "$common" "$name") || { lock_release; die "cannot list the worktrees of $common; nothing is removed"; }
    if [ -n "$wt" ] && [ ! -d "$wt" ]; then
      # Its directory is gone, so only git's record of it blocks the branch: prune that record.
      git --git-dir="$common" worktree prune >&2 || { lock_release; die "cannot prune the worktree record of $wt; nothing is removed"; }
      wt=""
    fi
    if [ -n "$wt" ]; then
      if ! worker_removable "$common" "$wt" "$name"; then
        lock_release
        die "the worktree $wt of branch $name is kept, so the registration is kept too"
      fi
      if ! drop_branch_worktree "$common" "$name"; then
        lock_release
        die "git refused to remove the worktree $wt of branch $name; it and the registration are kept"
      fi
    fi
  else
    echo "playbook-registry: no repository or bound worktree for $name here; no worktree is removed" >&2
  fi
  if ! write_registry "$workers" "$JQ_BRANCH_DROP" --arg k "$key" --arg b "$name"; then
    lock_release
    die "could not update $workers"
  fi
  lock_release
}

# ── Review snapshots ───────────────────────────────────────────────────

# snapshot_package <root>: the package_id recorded in a snapshot's marker file.
snapshot_package() {
  sed -n 's/^package_id=//p' -- "$1/.playbook-snapshot"
}

# discard <root>: remove a snapshot directory, which may be read-only.
discard() {
  chmod -R u+w -- "$1" 2>/dev/null || true
  rm -rf -- "$1"
}

# export_tree <repo> <commit> <dest>: write every file of the commit to dest exactly
# as stored: blob bytes, no checkout filters, no export-ignore, no .git. Returns 1
# on a gitlink, an unsafe path, an unknown mode or an incomplete export.
export_tree() {
  local repo=$1 commit=$2 dest=$3 rec meta path mode blob target expected seen=0
  mkdir -p -- "$dest" || return 1
  expected=$(git -C "$repo" ls-tree -rz "$commit" | tr -cd '\0' | wc -c) || return 1
  while IFS= read -r -d '' rec; do
    meta=${rec%%$'\t'*}
    path=${rec#*$'\t'}
    read -r mode _ blob <<<"$meta"
    case $path in
      '' | /* | ../* | */../* | */.. | ..)
        echo "playbook-registry: unsafe path in the tree: $path" >&2
        return 1
        ;;
    esac
    case $mode in
      160000)
        echo "playbook-registry: $path is a submodule; review it another way" >&2
        return 1
        ;;
      120000 | 100644 | 100755) ;;
      *)
        echo "playbook-registry: $path has an unsupported mode $mode" >&2
        return 1
        ;;
    esac
    case $path in */*) mkdir -p -- "$dest/${path%/*}" || return 1 ;; esac
    if [ "$mode" = 120000 ]; then
      target=$(git -C "$repo" cat-file blob "$blob" && printf x) || return 1
      target=${target%x}
      ln -s -- "$target" "$dest/$path" || return 1
    else
      git -C "$repo" cat-file blob "$blob" >"$dest/$path" || return 1
      if [ "$mode" = 100755 ]; then
        chmod +x -- "$dest/$path" || return 1
      fi
    fi
    seen=$((seen + 1))
  done < <(git -C "$repo" ls-tree -rz "$commit")
  if ((seen != expected)); then
    echo "playbook-registry: the export of $commit is incomplete" >&2
    return 1
  fi
}

# build_snapshot <repo> <base> <head> <root> <with-base>: fill a snapshot directory.
# Every step is checked explicitly: callers run this inside `if !`, where set -e is off.
build_snapshot() {
  local repo=$1 base=$2 head=$3 root=$4 with_base=$5
  git -C "$repo" diff --no-color --no-ext-diff --no-textconv "$base" "$head" >"$root/REVIEW.patch" || return 1
  export_tree "$repo" "$head" "$root/tree" || return 1
  if [ "$with_base" = 1 ]; then
    export_tree "$repo" "$base" "$root/base" || return 1
  fi
  printf 'package_id=%s\nbase=%s\nhead=%s\n' "$(basename -- "$root")" "$base" "$head" >"$root/.playbook-snapshot" || return 1
  chmod -R a-w -- "$root" || return 1
}

# REVIEW_PR_JSON: the PR fields a review entry records, {} when the call names no PR. review_pr_bind
# sets it before a registration, and every registration merges it into the entry.
REVIEW_PR_JSON='{}'

# review_pr_bind [<host>/]<owner>/<repo>#<number>: the PR the review is for, and the thread that
# registers it. The entry carries pr and coordinator, and record_write authorizes a verdict only for an
# entry whose pr names the PR and whose coordinator is the verdict's author. A github.com PR keeps the
# hostless key that entries have always had; any other host is written with its host prefix. A caller
# is required. A caller whose shift is pinned to a host registers only PRs on that host: a verdict
# posts only there, so a review of another host could never authorize one. The check runs before any
# snapshot is built, so a refused registration leaves nothing behind.
review_pr_bind() {
  local tid pr entry pin_host=""
  record_parse "$1"
  tid=$(require_caller)
  entry=$(registry_entry "$coordinators" "$tid" 2>/dev/null) || entry=""
  if [ -n "$entry" ]; then
    pin_host=$(printf '%s' "$entry" | jq -r '.record_host // ""')
  fi
  if [ -n "$pin_host" ] && [ "$pin_host" != "$REC_HOST" ]; then
    die "this shift is pinned to $pin_host; the review of $REC_HOST/$REC_REPO#$REC_NUM cannot be registered for it, so name the PR on $pin_host"
  fi
  pr="$REC_REPO#$REC_NUM"
  [ "$REC_HOST" = github.com ] || pr="$REC_HOST/$pr"
  REVIEW_PR_JSON=$(jq -nc --arg p "$pr" --arg c "$tid" '{pr: $p, coordinator: $c}')
}

# register_review <thread-id> <root> <package-id>: point the reviewer at its snapshot.
register_review() {
  local status=0
  lock_take "$reviews"
  write_registry "$reviews" '.[$t] = {snapshot_root: $r, package_id: $p} + $x' \
    --arg t "$1" --arg r "$2" --arg p "$3" --argjson x "$REVIEW_PR_JSON" || status=1
  lock_release
  return "$status"
}

# drop_worktree <common-dir> <worktree> [force]: remove a review worktree. Only a worktree under
# the worktrees root is removed; anything else is left in place with a warning. force = 1
# (the default) passes --force; force = 0 lets git refuse a dirty or locked worktree. Returns
# git's status; the caller decides whether a refusal is fatal.
drop_worktree() {
  local common=$1 wt=$2 force=${3:-1} root
  root=$(realpath -m -- "$(worktrees_root)") || die "cannot resolve the worktrees root"
  if [ "$wt" = "$root" ] || ! path_inside "$wt" "$root"; then
    echo "playbook-registry: $wt is outside $root; left in place" >&2
    return 0
  fi
  if [ "$force" = 1 ]; then
    git -c core.hooksPath=/dev/null --git-dir="$common" worktree remove --force "$wt" >&2
  else
    git -c core.hooksPath=/dev/null --git-dir="$common" worktree remove "$wt" >&2
  fi
}

# worktree_locked <common-dir> <worktree>: 0 when git lists the worktree as locked. A listing that
# cannot be read counts as locked, so the caller refuses rather than deletes. git lists the path it
# was given, so both sides are compared after realpath.
worktree_locked() {
  local listing line path=""
  listing=$(git --git-dir="$1" worktree list --porcelain) || return 0
  while IFS= read -r line; do
    case $line in
      'worktree '*) path=$(realpath -m -- "${line#worktree }") ;;
      locked | 'locked '*)
        if [ "$path" = "$2" ]; then return 0; fi
        ;;
    esac
  done <<<"$listing"
  return 1
}

# worktree_clean <worktree>: 0 when the worktree holds nothing but its snapshot, read the same way
# as the safe-cleanup preflight. A status that cannot be read is not clean.
worktree_clean() {
  local status
  status=$(git -C "$1" status --porcelain -- . ':(exclude).playbook-review') || return 1
  [ -z "$status" ]
}

# drop_snapshot <root> <package-id>: delete a snapshot directory only when this package made
# it. A snapshot that is already gone, or belongs to another package, is left alone.
drop_snapshot() {
  local root=$1 pid=$2
  if [ -n "$root" ] && [ -n "$pid" ] && [ -f "$root/.playbook-snapshot" ] \
    && [ "$(snapshot_package "$root")" = "$pid" ]; then
    discard "$root"
  fi
}

# undo_review <common-dir> <worktree> <created> <snapshot>: undo a failed review
# worktree. The snapshot is removed only if this call made it (<snapshot> is then
# non-empty); the worktree only if this call created it (<created> is 1).
undo_review() {
  [ -z "$4" ] || discard "$4"
  if [ "$3" = 1 ]; then
    drop_worktree "$1" "$2" || die "could not remove the review worktree $2; remove it with git"
  fi
}

# review_worktree <repo> <base> <head> <with-base> [<existing-worktree>]: builds the
# snapshot inside a review worktree and registers the worktree root as its path key.
# Without an existing worktree a new detached one is made at <head> under the
# worktrees root; with one, it must be a clean, detached worktree of <repo> at <head>
# under that root. Prints the worktree root, then the snapshot root.
review_worktree() {
  local repo=$1 base=$2 head=$3 with_base=$4 given=${5:-} root common wt snap pid created=0
  root=$(realpath -m -- "$(worktrees_root)") || die "cannot resolve the worktrees root"
  common=$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir) \
    || die "$repo is not a git repository"
  if [ -n "$given" ]; then
    wt=$(realpath -e -- "$given" 2>/dev/null) || wt=""
    [ -n "$wt" ] && [ -d "$wt" ] || die "review worktree $given is not a directory"
    if [ "$wt" = "$root" ] || ! path_inside "$wt" "$root"; then
      die "review worktree $wt must lie under the worktrees root $root"
    fi
    [ "$(git -C "$wt" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" = "$common" ] \
      || die "$wt is not a worktree of $repo"
    [ "$(git -C "$wt" rev-parse HEAD 2>/dev/null)" = "$head" ] \
      || die "review worktree $wt is not at $head"
    if git -C "$wt" symbolic-ref -q HEAD >/dev/null 2>&1; then
      die "review worktree $wt must be detached, not on a branch"
    fi
    [ -z "$(git -C "$wt" status --porcelain 2>/dev/null)" ] || die "review worktree $wt is not clean"
  else
    mkdir -p -- "$root" || die "cannot create the worktrees root $root"
    wt=$(mktemp -d -p "$root" review.XXXXXX) || die "cannot create a review worktree directory"
    if ! git -c core.hooksPath=/dev/null -C "$repo" worktree add --detach "$wt" "$head" >&2; then
      rmdir -- "$wt" 2>/dev/null || true
      die "could not create a review worktree at $head"
    fi
    created=1
    wt=$(realpath -e -- "$wt")
  fi
  snap=$wt/.playbook-review
  if [ -e "$snap" ] || ! mkdir -- "$snap"; then
    undo_review "$common" "$wt" "$created" ""
    die "cannot create the snapshot directory $snap"
  fi
  if ! build_snapshot "$repo" "$base" "$head" "$snap" "$with_base"; then
    undo_review "$common" "$wt" "$created" "$snap"
    die "could not build the snapshot of $head (see above)"
  fi
  pid=$(basename -- "$snap")
  lock_take "$reviews"
  if ! write_registry "$reviews" '
    if has($k) then error("review: \($k) is already registered")
    else .[$k] = {snapshot_root: $r, package_id: $p, worktree: $k, common_dir: $c} + $x end
  ' --arg k "$wt" --arg r "$snap" --arg p "$pid" --arg c "$common" --argjson x "$REVIEW_PR_JSON"; then
    lock_release
    undo_review "$common" "$wt" "$created" "$snap"
    die "could not register the review worktree $wt"
  fi
  lock_release
  printf '%s\n%s\n' "$wt" "$snap"
}

# review_snapshot [--path | --worktree | --worktree-dir <dir>] [--with-base] [--fetch <remote> <ref>] [<thread-id>] <repo> <base-oid> <head-oid>
# With --path the snapshot is keyed by its root and no thread id is given. With
# --worktree or --worktree-dir the snapshot lives in a review worktree (review_worktree).
review_snapshot() {
  local with_base=0 fetch=0 by_path=0 by_wt=0 wt_given=0 wt_dir="" fetch_remote="" fetch_ref=""
  local by_branch=0 branch="" common="" pr_arg=""
  local tid="" repo base head root pid oid
  while [ $# -gt 0 ]; do
    case $1 in
      --pr)
        [ $# -ge 2 ] || usage
        pr_arg=$2
        shift 2
        ;;
      --path)
        by_path=1
        shift
        ;;
      --worktree)
        by_path=1
        by_wt=1
        shift
        ;;
      --worktree-dir)
        [ $# -ge 2 ] || usage
        by_path=1
        by_wt=1
        wt_given=1
        wt_dir=$2
        shift 2
        ;;
      --branch)
        [ $# -ge 2 ] || usage
        by_path=1
        by_branch=1
        branch=$2
        shift 2
        ;;
      --with-base)
        with_base=1
        shift
        ;;
      --fetch)
        [ $# -ge 3 ] || usage
        fetch=1
        fetch_remote=$2
        fetch_ref=$3
        shift 3
        ;;
      *) break ;;
    esac
  done
  if [ -n "$pr_arg" ]; then review_pr_bind "$pr_arg"; fi
  if [ "$by_branch" = 1 ]; then
    [ $# -eq 3 ] || usage
    [ "$by_wt" = 0 ] || die "--branch cannot be combined with --worktree or --worktree-dir"
    check_review_branch "$branch"
    repo=$1 base=$2 head=$3
  elif [ "$by_path" = 1 ]; then
    [ $# -eq 3 ] || usage
    repo=$1 base=$2 head=$3
  else
    [ $# -eq 4 ] || usage
    tid=$1 repo=$2 base=$3 head=$4
    [ -n "$tid" ] || die "the thread id must not be empty"
    case $tid in /*) die "a thread id must not start with /" ;; esac
  fi
  if [ "$fetch" = 1 ]; then
    [ -n "$fetch_remote" ] && [ -n "$fetch_ref" ] || die "--fetch needs a remote and a ref"
    git -c core.hooksPath=/dev/null -C "$repo" fetch --no-tags -- "$fetch_remote" "$fetch_ref" >&2 \
      || die "could not fetch $fetch_ref from $fetch_remote"
  fi
  for oid in "$base" "$head"; do
    [[ $oid =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || die "$oid is not a full commit id"
    git -C "$repo" cat-file -e "$oid^{commit}" 2>/dev/null || die "$oid is not a commit in $repo"
  done
  if [ "$by_branch" = 1 ]; then
    common=$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir) \
      || die "$repo is not a git repository"
  fi
  if [ "$by_wt" = 1 ]; then
    if [ "$wt_given" = 1 ] && [ -z "$wt_dir" ]; then die "--worktree-dir needs a directory"; fi
    review_worktree "$repo" "$base" "$head" "$with_base" "$wt_dir"
    return
  fi
  root=$(mktemp -d -t playbook-review.XXXXXX) || die "cannot create a snapshot directory"
  if ! build_snapshot "$repo" "$base" "$head" "$root" "$with_base"; then
    discard "$root"
    die "could not build the snapshot of $head (see above)"
  fi
  root=$(realpath -e -- "$root")
  pid=$(basename -- "$root")
  if [ "$by_branch" = 1 ]; then
    if ! register_branch_review "$branch" "$root" "$pid" "$common"; then
      discard "$root"
      die "could not register the review branch $branch"
    fi
  elif [ "$by_path" = 1 ]; then
    if ! register_review "$root" "$root" "$pid"; then
      discard "$root"
      die "could not register the snapshot root $root"
    fi
  elif ! register_review "$tid" "$root" "$pid"; then
    discard "$root"
    die "could not register the snapshot for $tid"
  fi
  printf '%s\n' "$root"
}

# review_remove_key <key> [no-force]: read the entry under the lock, so a concurrent rebind is not
# clobbered, then tear it down: the snapshot if this entry made it, the review worktree if the
# entry has one, and last the entry itself.
# A worktree git would refuse stops the teardown before anything is changed. The snapshot sits
# inside the worktree (review_worktree), so the check is made first, not by git: with no-force = 1
# (safe-cleanup) the worktree must be unlocked and, while its directory exists, hold nothing but the
# snapshot; only then is the snapshot deleted and the worktree removed without --force. An absent
# directory has no status to read, so git alone decides there. The forced teardown refuses only
# a locked worktree, which --force does not override. A refusal exits 1, and the worktree, the
# entry and the snapshot all stay, so the child stays guarded.
review_remove_key() {
  local key=$1 no_force=${2:-0} doc="" member="" root="" pid="" wt="" common=""
  lock_take "$reviews"
  if [ -e "$reviews" ]; then
    # One read of the registry under the lock: the membership and every field come from $doc.
    doc=$(cat -- "$reviews" 2>/dev/null) || doc=""
    member=$(registry_membership "$doc" "$key")
    case $member in
      present)
        root=$(registry_field "$doc" "$key" '.snapshot_root // ""') \
          && pid=$(registry_field "$doc" "$key" '.package_id // ""') \
          && wt=$(registry_field "$doc" "$key" '.worktree // ""') \
          && common=$(registry_field "$doc" "$key" '.common_dir // ""') \
          || { lock_release; die "cannot read the review entry for $key in $reviews; nothing is removed"; }
        ;;
      missing)
        echo "playbook-registry: no review registration for $key; a review worktree is removed by its root" >&2
        ;;
      *)
        lock_release
        die "cannot read or parse $reviews; nothing is removed"
        ;;
    esac
  fi
  if [ -n "$wt" ] && [ -n "$common" ]; then
    if [ "$no_force" = 1 ]; then
      # With the directory gone there is no status to read: git alone decides (it refuses a lock,
      # and removes an unlocked record), and the entry is dropped only after git has succeeded.
      if worktree_locked "$common" "$wt" || { [ -e "$wt" ] && ! worktree_clean "$wt"; }; then
        lock_release
        die "review worktree $wt is dirty, locked or not removable without --force; it is kept and stays registered, and its snapshot is kept too"
      fi
      drop_snapshot "$root" "$pid"
      if ! drop_worktree "$common" "$wt" 0; then
        lock_release
        die "review worktree $wt was refused after its snapshot was deleted; it is kept and stays registered"
      fi
      wt=""
    elif worktree_locked "$common" "$wt"; then
      lock_release
      die "review worktree $wt is locked; it is kept and stays registered, and its snapshot is kept too"
    fi
  fi
  if ! write_registry "$reviews" "$JQ_KEY_DROP" --arg k "$key"; then
    lock_release
    die "could not update $reviews"
  fi
  lock_release
  drop_snapshot "$root" "$pid"
  if [ -n "$wt" ] && [ -n "$common" ]; then
    drop_worktree "$common" "$wt" || die "could not remove the review worktree $wt; remove it with git"
  fi
}

# check_review_branch <branch>: a review branch is named review/<pr>-<short-head>, and
# it must be a plain branch that is not protected and not registered yet.
check_review_branch() {
  case $1 in
    review/*) ;;
    *) die "a review branch must start with review/, not $1" ;;
  esac
  check_branch "$1"
  branch_registered "$reviews" "$1"
}

# register_branch_review <branch> <root> <package-id> <common-dir>: the branch key of a
# review. The caller holds nothing; the registration takes the lock itself.
register_branch_review() {
  local status=0
  lock_take "$reviews"
  write_registry "$reviews" '
    if has($k) then error("review: branch \($b) is already registered")
    else .[$k] = {snapshot_root: $r, package_id: $p, branch: $b, common_dir: $c} + $x end
  ' --arg k "branch:$1" --arg b "$1" --arg r "$2" --arg p "$3" --arg c "$4" --argjson x "$REVIEW_PR_JSON" || status=1
  lock_release
  return "$status"
}

# branch_worktree <common-dir> <branch>: prints the linked worktree that has <branch> checked out. It
# prints nothing when no linked worktree holds it, or when only the main worktree does (the main
# worktree is never removed). Returns 1 when the worktrees cannot be listed.
branch_worktree() {
  local common=$1 name=$2 listing main
  listing=$(git --git-dir="$common" worktree list --porcelain) || return 1
  main=$(sed -n '1s/^worktree //p' <<<"$listing")
  awk -v r="branch refs/heads/$name" -v m="$main" '/^worktree /{p=substr($0, 10)} $0 == r && p != m {print p; exit}' <<<"$listing"
}

# drop_branch_worktree <common-dir> <branch>: remove the worktree that holds the branch (T3 Code made
# it) without --force, so git refuses a dirty or locked one. A branch that no linked worktree holds has
# nothing to remove. Returns git's status, or 1 when the worktrees cannot be listed.
drop_branch_worktree() {
  local common=$1 name=$2 wt
  wt=$(branch_worktree "$common" "$name") || return 1
  if [ -z "$wt" ]; then
    return 0
  fi
  git -c core.hooksPath=/dev/null --git-dir="$common" worktree remove "$wt" >&2
}

# drop_review_branch <common-dir> <branch> [keep]: delete the branch when it has no commit beyond
# origin/<default>. Anything else is kept and named on stderr. With keep = 1 the branch is never
# deleted here (review remove --keep-branch). Its worktree was removed by drop_branch_worktree.
drop_review_branch() {
  local common=$1 name=$2 keep=${3:-0} ref default=${PLAYBOOK_DEFAULT_BRANCH:-main} ahead
  ref="refs/heads/$name"
  [ "$keep" = 1 ] && return 0
  git --git-dir="$common" rev-parse -q --verify "$ref" >/dev/null 2>&1 || return 0
  if ! git --git-dir="$common" rev-parse -q --verify "refs/remotes/origin/$default" >/dev/null 2>&1; then
    echo "playbook-registry: refs/remotes/origin/$default is missing; $ref is kept" >&2
    return 0
  fi
  ahead=$(git --git-dir="$common" rev-list --count "$ref" --not "refs/remotes/origin/$default") || return 0
  if [ "$ahead" != 0 ]; then
    echo "playbook-registry: $ref has $ahead commit(s) beyond origin/$default; kept" >&2
    return 0
  fi
  git -c core.hooksPath=/dev/null --git-dir="$common" branch -D -- "$name" >&2 || echo "playbook-registry: could not delete $ref" >&2
}

# review_remove_branch <branch> [keep]: the teardown of a branch-keyed review. The worktree that holds
# the branch goes first, without --force. If git refuses it (dirty or locked), nothing else changes:
# the registration, the snapshot and the branch all stay, and the command exits 1. Otherwise the
# registry entry is read and removed under one lock, the snapshot is deleted when this review made
# it, and the branch is deleted unless keep = 1 (drop_review_branch).
review_remove_branch() {
  local name=$1 keep=${2:-0} key doc="" member="" root="" pid="" common=""
  key="branch:$name"
  lock_take "$reviews"
  if [ -e "$reviews" ]; then
    # One read of the registry under the lock: the membership and every field come from $doc.
    doc=$(cat -- "$reviews" 2>/dev/null) || doc=""
    member=$(registry_membership "$doc" "$key")
    case $member in
      present)
        root=$(registry_field "$doc" "$key" '.snapshot_root // ""') \
          && pid=$(registry_field "$doc" "$key" '.package_id // ""') \
          && common=$(registry_field "$doc" "$key" '.common_dir // ""') \
          || { lock_release; die "cannot read the review entry for branch $name in $reviews; nothing is removed"; }
        ;;
      missing)
        echo "playbook-registry: no review registration for branch $name" >&2
        ;;
      *)
        lock_release
        die "cannot read or parse $reviews; nothing is removed"
        ;;
    esac
  fi
  if [ -n "$common" ] && ! drop_branch_worktree "$common" "$name"; then
    lock_release
    die "review worktree of branch $name is dirty, locked or not removable; the branch, its worktree, its registration and its snapshot are kept"
  fi
  if ! write_registry "$reviews" "$JQ_BRANCH_DROP" --arg k "$key" --arg b "$name"; then
    lock_release
    die "could not update $reviews"
  fi
  lock_release
  drop_snapshot "$root" "$pid"
  if [ -n "$common" ]; then
    drop_review_branch "$common" "$name" "$keep"
  fi
}

# review_remove <thread-id> | --path <snapshot-root> | --branch <branch> [--keep-branch]
review_remove() {
  local key a
  for a in "$@"; do
    if [ "$a" = --keep-branch ]; then
      [ $# -eq 3 ] && [ "$1" = --branch ] && [ -n "$2" ] && [ "$3" = --keep-branch ] \
        || die "--keep-branch goes only after review remove --branch <branch>"
      review_remove_branch "$2" 1
      return
    fi
    if [ "$a" = --no-force ]; then
      [ $# -eq 3 ] && [ "$1" = --path ] && [ -n "$2" ] && [ "$3" = --no-force ] \
        || die "--no-force goes only after review remove --path <snapshot-root>"
      key=$(realpath -m -- "$2") || die "cannot resolve $2"
      review_remove_key "$key" 1
      return
    fi
  done
  # A stray argument is refused: an unrecognised option must not fall through to the forced teardown.
  if [ "$1" = --path ]; then
    [ -n "${2:-}" ] || die "the snapshot root must not be empty"
    [ $# -eq 2 ] || die "review remove --path takes one snapshot root; --no-force is the only option after it"
    key=$(realpath -m -- "$2") || die "cannot resolve $2"
    review_remove_key "$key"
    return
  fi
  if [ "$1" = --branch ]; then
    [ -n "${2:-}" ] || die "the branch must not be empty"
    [ $# -eq 2 ] || die "review remove --branch takes one branch; --keep-branch is the only option after it"
    review_remove_branch "$2" 0
    return
  fi
  [ -n "$1" ] || die "the thread id must not be empty"
  review_remove_key "$1"
}

# review add <thread-id> <snapshot-root> [--pr <owner>/<repo>#<n>]: register a reviewer for a
# snapshot root that the caller prepared. --pr binds the entry to a PR, as review snapshot does.
review_add() {
  local tid=$1 root
  [ -n "$tid" ] || die "the thread id must not be empty"
  root=$(realpath -e -- "$2" 2>/dev/null) || root=""
  [ -n "$root" ] && [ -d "$root" ] || die "snapshot root $2 is not a directory"
  case $# in
    2) REVIEW_PR_JSON='{}' ;;
    4) [ "$3" = --pr ] || usage; review_pr_bind "$4" ;;
    *) usage ;;
  esac
  update "$reviews" '.[$t] = {snapshot_root: $r} + $x' --arg t "$tid" --arg r "$root" --argjson x "$REVIEW_PR_JSON"
}

# show <coordinator|review|worker>
show() {
  local file
  case $1 in
    coordinator) file=$coordinators ;;
    review) file=$reviews ;;
    worker) file=$workers ;;
    *) usage ;;
  esac
  if [ -e "$file" ]; then jq . "$file"; else echo '{}'; fi
}

# toplevel_or_self <dir>: the git toplevel of <dir> when it lies in a repository, else the
# canonical <dir>. A worktree and any directory below it name the same toplevel.
toplevel_or_self() {
  local d top
  d=$(realpath -m -- "$1") || return 1
  if top=$(git -C "$d" rev-parse --show-toplevel 2>/dev/null) && [ -n "$top" ]; then
    realpath -m -- "$top"
  else
    printf '%s' "$d"
  fi
}

# refuse_own_target <worker|review> remove <--path <dir> | --branch <branch> | <thread-id>>:
# a session may not remove the entry of its own worktree, even when no binding matches it.
# The target is resolved through git: a path, or the worktree of a thread's entry, names its
# toplevel (a subdirectory of a worktree names the worktree); a branch names itself. The
# session's directories are $PWD and $PLAYBOOK_WORKER_WORKTREE. Refused when one of them lies
# inside the target, or, for a branch, when a session directory is on that branch.
refuse_own_target() {
  local kind=$1 mode=${3:-} val=${4:-} file="" tid="" target="" branch="" entry_wt="" entry_br="" cand own cur doc=""
  case $kind in
    worker) file=$workers ;;
    review) file=$reviews ;;
  esac
  case $mode in
    --path) target=$(toplevel_or_self "$val") || die "cannot resolve $val" ;;
    --branch) branch=$val ;;
    *)
      tid=$mode
      if [ -n "$tid" ] && [ -e "$file" ]; then
        # A file that cannot be read is refused, never taken as "no entry": the caller could
        # then remove its own worktree. One read of the file feeds both fields.
        doc=$(cat -- "$file" 2>/dev/null) || doc=""
        case $(registry_membership "$doc" "$tid") in
          present)
            entry_wt=$(registry_field "$doc" "$tid" '.worktree // .snapshot_root // ""') \
              && entry_br=$(registry_field "$doc" "$tid" '.branch // ""') \
              || die "cannot read the entry for $tid in $file; this session's own entry cannot be checked"
            ;;
          missing) ;;
          *) die "cannot read or parse $file; this session's own entry cannot be checked" ;;
        esac
      fi
      if [ -n "$entry_wt" ]; then target=$(toplevel_or_self "$entry_wt"); fi
      branch=$entry_br
      ;;
  esac
  for cand in "${PWD:-}" "${PLAYBOOK_WORKER_WORKTREE:-}"; do
    [ -n "$cand" ] && [ -d "$cand" ] || continue
    if [ -n "$target" ]; then
      own=$(toplevel_or_self "$cand") || continue
      if path_inside "$own" "$target"; then
        die "$target is this session's own worktree; a session may not remove its own entry"
      fi
    fi
    if [ -n "$branch" ]; then
      cur=$(git -C "$cand" symbolic-ref --short -q HEAD 2>/dev/null) || cur=""
      if [ "$cur" = "$branch" ]; then
        die "branch $branch is this session's own branch; a session may not remove its own entry"
      fi
    fi
  done
}

# refuse_if_bound [<args>]: a session that a worker or review entry binds may not change the
# guard registries, so a worker cannot remove its own entry. The caller is checked with
# find_session_entry on both registries, in read-only mode (nothing is recorded), before
# any lock is taken. Any answer but "not bound" refuses the write. A removal is refused too
# when its target is the caller's own worktree or branch (refuse_own_target), so an unbound
# caller that stands in its worktree cannot remove that worktree's entry.
refuse_if_bound() {
  local file rc
  for file in "$workers" "$reviews"; do
    rc=0
    FSE_READONLY=1 find_session_entry "$file" || rc=$?
    if [ "$rc" -ne 1 ]; then
      die "this session is bound by a worker or review entry, or its directory is gone and cannot be matched ($file); the guard registries are not writable from it"
    fi
  done
  case ${1:-}:${2:-} in
    worker:remove | review:remove) refuse_own_target "$@" ;;
  esac
}

# ── Records ────────────────────────────────────────────────────────────

# A coordinator posts its own records through `record`. The entry must be pinned first: the
# operator runs `coordinator pin` once, which sets the host, the repo, the shift issue and the slice
# that the records are checked against. The host is part of the pin: a pin with no recorded host
# (written before hosts were recorded) is never read as github.com. It refuses every record until the
# operator confirms its host once, with the same command. No coordinator can pin (the guard refuses
# `pin`, and so does this command for any caller that has a thread id), and a record never writes the
# registry. A verdict also
# needs a review entry that this coordinator registered for the PR (review_registered). Every check
# and the post run under the coordinators lock, the lock that takeover, drain, retire and pin also
# take, so a state change cannot land between the check and the post. The body is read before the
# lock is taken. The lock is never broken from a live owner (guard-lib.sh), so a record that waits
# behind another writer is refused rather than run in parallel with it.
REC_MAX_BYTES=65536
REC_POST_TIMEOUT=15
REC_TS='[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{2}:[0-9]{2}'
REC_TOK='[^[:space:]|]+'
REC_N='[0-9]+'
REC_WHY=""
REC_HOST=""
REC_REPO=""
REC_NUM=""
BODY=""

# record_parse [<host>/]<owner>/<repo>#<number>: sets REC_HOST, REC_REPO and REC_NUM, or dies. A
# target with no host is on github.com. The repo part cannot be "." or "..", so the target always
# names a repository.
record_parse() {
  if ! [[ $1 =~ ^(([A-Za-z0-9][A-Za-z0-9.-]*)/)?([A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_][A-Za-z0-9_.-]*)#([1-9][0-9]*)$ ]]; then
    die "the target must be [<host>/]<owner>/<repo>#<number>, not $1"
  fi
  REC_HOST=${BASH_REMATCH[2]:-github.com}
  REC_REPO=${BASH_REMATCH[3]}
  REC_NUM=${BASH_REMATCH[4]}
}

# record_die <message>: releases the coordinators lock, then exits.
record_die() {
  lock_release
  die "$1"
}

# record_read_body <kind> <target>: reads the body from stdin into BODY, before any lock. It
# refuses a terminal, an empty body and one larger than REC_MAX_BYTES bytes. Trailing newlines
# are dropped, so the post adds exactly one.
record_read_body() {
  local raw
  [ ! -t 0 ] || die "record reads the body from stdin; pipe it in, for example: echo '<body>' | playbook-registry.sh record $1 $2"
  raw=$(head -c $((REC_MAX_BYTES + 1)); printf x)
  raw=${raw%x}
  [ "$(printf '%s' "$raw" | wc -c)" -le "$REC_MAX_BYTES" ] \
    || die "the body on stdin is larger than $REC_MAX_BYTES bytes; nothing is posted"
  BODY=$(printf '%s' "$raw")
  [ -n "$BODY" ] || die "the body on stdin is empty"
}

# rec_line <required 0|1> <regex> <what>: when the next line of the body matches <regex>, it is
# consumed and MATCH holds the match. A required line that does not match makes the record
# invalid, and REC_WHY names it. An optional line that does not match consumes nothing. It reads
# the caller's L (the lines), NL (their count) and I (the next index).
rec_line() {
  local required=$1 re=$2 what=$3
  if [ "$I" -lt "$NL" ] && [[ ${L[I]} =~ $re ]]; then
    MATCH=("${BASH_REMATCH[@]}")
    I=$((I + 1))
    return 0
  fi
  if [ "$required" = 1 ]; then
    if [ "$I" -ge "$NL" ]; then
      REC_WHY="the record ends before line $((I + 1)), which must be $what (a truncated record is invalid)"
    else
      REC_WHY="line $((I + 1)) must be $what"
    fi
  fi
  return 1
}

# rec_group <prefix> <regex> <what>: every line that starts with <prefix> must match <regex>, in a
# run, before any other kind of line. The policy lines come in this fixed order, several of a kind.
rec_group() {
  while [ "$I" -lt "$NL" ] && [[ ${L[I]} == "$1"* ]]; do
    rec_line 1 "$2" "$3" || return 1
  done
  return 0
}

# rec_task: one task line of the four forms in shift-record.md, "Policy and ledger lines".
rec_task() {
  rec_line 0 "^task [|] ($REC_TOK) -> pending [|] [^|]+ [|] recreating$" '' && return 0
  rec_line 0 "^task [|] ($REC_TOK) -> ($REC_TOK) [|] [^|]+ [|] verified sha256:[0-9a-f]{64}$" '' && return 0
  rec_line 0 "^task [|] ($REC_TOK) -> ($REC_TOK) [|] [^|]+ [|] (recreated|held)$" '' && return 0
  rec_line 0 "^task [|] ($REC_TOK) [|] [^|]+ [|] ($REC_TOK) [|] planned$" '' && return 0
  REC_WHY="line $((I + 1)) is not a task line of the shift record"
  return 1
}

# record_shift_check <body> <caller> <slice>: sets REC_WHY and returns 1 unless the body is a valid
# shift record for this caller and this shift's slice. The checks are the reader's, in the order
# of shift-record.md, "Validation": the header, the field lines, the renewal lines, at most one
# pending line, then the handoff, the takeover line, the policy lines, the child, PR and task
# lines, and the optional final line. Any other line makes the record invalid.
record_shift_check() {
  local -a L=() MATCH=()
  local NL=0 I=0 pending=0 child_re pr_re
  mapfile -t L <<<"$1"
  NL=${#L[@]}
  rec_line 1 "^Shift record [|] slice ([^|]+) [|] written ($REC_TS)$" 'the header Shift record | slice <milestone> | written <timestamp>' || return 1
  [ "${MATCH[1]}" = "$3" ] || { REC_WHY="the milestone on line 1 must be this shift's slice, $3"; return 1; }
  rec_line 1 "^Shift: ([0-9a-f]{12}|${REC_TS})$" 'Shift: <shift-id>, 12 lowercase hex characters or a legacy timestamp' || return 1
  rec_line 1 "^Active coordinator: (${REC_TOK})$" 'Active coordinator: <thread-id>' || return 1
  [ "${MATCH[1]}" = "$2" ] || { REC_WHY="Active coordinator must be the caller, $2"; return 1; }
  rec_line 1 "^Side chat: (${REC_TOK}|none)$" 'Side chat: <thread-id, or none>' || return 1
  rec_line 1 "^Predecessor: (${REC_TOK}|none)$" 'Predecessor: <thread-id, or none>' || return 1
  rec_line 1 '^Generation: ([1-9][0-9]*)$' 'Generation: <n>' || return 1
  rec_line 1 "^Generation started: ($REC_TS)$" 'Generation started: <ISO 8601 with offset>' || return 1
  rec_line 1 "^Baseline: runs ($REC_N|unknown), items ($REC_N|unknown)$" 'Baseline: runs <r|unknown>, items <i|unknown>' || return 1
  rec_line 0 '^Role lanes: missing [(]legacy[)]$' '' || true
  rec_line 0 "^Rotation pending: generation [1-9][0-9]* since $REC_TS; triggers .+; state .+$" '' && pending=1
  rec_line 0 "^Handoff: ${REC_TOK} [|] (soft|fenced) [|] (open|aborting|complete) [|] ${REC_TS}$" '' || true
  if rec_line 0 "^Takeover complete: (${REC_TOK}) ${REC_TS}$" ''; then
    [ "${MATCH[1]}" = "$2" ] || { REC_WHY="a Takeover complete line must name the Active coordinator, $2"; return 1; }
  fi
  rec_group 'Holds: ' '^Holds: [^|]+ [|] [^|]+ [|] [^|]+ [|] [^|]+ [|] [^|]+$' 'Holds: <scope> | <reason> | <set by> | <date> | <release condition>' || return 1
  rec_group 'Lanes: ' "^Lanes: [^|]+ / [^|]+ [|] (verified|failed|unverified) [|] ${REC_TS} [|] [^|]+$" 'Lanes: <host> / <lane> | <status> | <ISO 8601 with offset> | <evidence>' || return 1
  rec_group 'Decisions: ' "^Decisions: ${REC_TOK}/${REC_TOK} [|] [^|]+ [|] [^|]+ [|] [^|]+$" 'Decisions: <shift-id>/<E-id> | <date> | <link> | <summary>' || return 1
  rec_group 'Cancel: ' "^Cancel: ${REC_TOK} [|] ${REC_N}$" 'Cancel: <handoff-marker> | <cancel_count>' || return 1
  rec_group 'Asked: ' "^Asked: ${REC_TOK} [|] ${REC_TS}$" 'Asked: <question key> | <ISO 8601 with offset>' || return 1
  child_re="^child [|] (${REC_TOK}|none) [|] (${REC_TOK}) [|] [^|]+ [|] [^|]+ [|] PR #([1-9][0-9]*|none) [|] (${REC_TOK}) [|] (launching|running|done|unmatched|cancelled|closed|reported)$"
  pr_re="^pr [|] #([1-9][0-9]*) [|] (${REC_TOK}) [|] (${REC_TOK})$"
  while [ "$I" -lt "$NL" ]; do
    case ${L[I]} in
      'child | '*) rec_line 1 "$child_re" 'a child line' || return 1 ;;
      'pr | '*) rec_line 1 "$pr_re" 'a pr line' || return 1 ;;
      'task | '*) rec_task || return 1 ;;
      *) break ;;
    esac
  done
  if rec_line 0 "^Shift ended: ${REC_TS}$" ''; then
    [ "$pending" = 0 ] || { REC_WHY="Shift ended is invalid with a Rotation pending line"; return 1; }
  fi
  # The end marker is the last line of every record. A record cut short anywhere before it has
  # no marker, so it is invalid and is never the newest one.
  rec_line 1 '^End of shift record$' 'the last line, End of shift record' || return 1
  if [ "$I" -lt "$NL" ]; then
    REC_WHY="line $((I + 1)) is after End of shift record, which must be the last line"
    return 1
  fi
  return 0
}

# record_verdict_check <body> <pr>: sets REC_WHY and returns 1 unless the body starts with a valid
# verdict header for this PR. A review verdict has the five record lines of blind-review section 5,
# with its Tuple naming this PR. A carry-forward record (publish-pr section 3A) has its six lines.
# Lines after a review's header are the reviewer's own output and are not checked here.
record_verdict_check() {
  local -a L=() MATCH=()
  local NL=0 I=0 verdict
  mapfile -t L <<<"$1"
  NL=${#L[@]}
  rec_line 1 '^Verdict: (APPROVE|REQUEST_CHANGES|BLOCKED|CARRY_FORWARD)$' 'the Verdict line: APPROVE, REQUEST_CHANGES, BLOCKED or CARRY_FORWARD' || return 1
  verdict=${MATCH[1]}
  rec_line 1 '^Tuple: #?([1-9][0-9]*) [0-9a-f]{40}[.][.][0-9a-f]{40}$' 'the Tuple line: <PR> <base_oid>..<head_oid>' || return 1
  [ "${MATCH[1]}" = "$2" ] || { REC_WHY="the Tuple names PR ${MATCH[1]}, not PR $2"; return 1; }
  if [ "$verdict" = CARRY_FORWARD ]; then
    rec_line 1 '^From: [0-9a-f]{40}[.][.][0-9a-f]{40}, APPROVE comment .+$' 'the From line' || return 1
    rec_line 1 '^Classification: MECHANICAL_CARRY_FORWARD$' 'the Classification line' || return 1
    rec_line 1 '^Evidence: .+$' 'the Evidence line' || return 1
    rec_line 1 "^Recorded by: ${REC_TOK}\$" 'the Recorded by line' || return 1
    [ "$I" -ge "$NL" ] || { REC_WHY="a carry-forward record has exactly six lines"; return 1; }
    return 0
  fi
  rec_line 1 '^Reviewer: [^()]+ / [^()]+ / [^()]+ [(][^()]+[)]$' 'the Reviewer line: <provider> / <model> / <effort> (<route>)' || return 1
  rec_line 1 '^Severity bar: (HIGH|MED|LOW) [(]source: [^()]+[)]$' 'the Severity bar line' || return 1
  # A BLOCKED record is the one prescribed when no snapshot can be read (blind-review section 0,
  # check 1: "snapshot unavailable") or when the coordinator's digest check fails (check 2, the
  # standard form with the snapshot root). Every other verdict names its snapshot.
  if [ "$verdict" = BLOCKED ]; then
    rec_line 1 '^Read scope: (snapshot unavailable|snapshot .+; [.]git reads: none)$' 'the Read scope line: snapshot unavailable, or snapshot <root>; .git reads: none' || return 1
  else
    rec_line 1 '^Read scope: snapshot .+; [.]git reads: none$' 'the Read scope line' || return 1
  fi
  return 0
}

# review_registered [<host>/]<owner>/<repo>#<number> <thread-id>: 0 when the review registry holds an
# entry whose pr names that PR and whose coordinator is the thread. Both keys carry their host, and an
# entry whose pr has no host (written before hosts were recorded) is on github.com. That entry is the
# authorization: it exists while the review is registered (`review remove` deletes it), and no PR label
# is read. A review registry that cannot be read refuses.
review_registered() {
  local doc
  [ -e "$reviews" ] || return 1
  doc=$(cat -- "$reviews" 2>/dev/null) || return 1
  printf '%s' "$doc" | jq -e -s --arg p "$1" --arg c "$2" \
    'def canon: if test("^[^/]+/[^/]+/[^/]+#") then . else "github.com/" + . end;
     length == 1 and (.[0] | type) == "object"
     and ([.[0][] | objects | select((((.pr // "") | canon) == ($p | canon)) and .coordinator == $c)] | length > 0)' >/dev/null 2>&1
}

# record_state_recheck <thread-id> <state>: run under the lock, just before the post. It reads the
# entry again and dies unless its state is still the one the checks used. Every writer of the
# coordinators file takes this lock, so this only refuses a write that another writer bypassed.
record_state_recheck() {
  local now_state
  now_state=$(registry_entry "$coordinators" "$1" | jq -r '.state // (if .draining == true then "draining" else "active" end)' 2>/dev/null) || now_state=""
  [ "$now_state" = "$2" ] || record_die "this coordinator changed to ${now_state:-unknown} while the record was checked; nothing is posted"
}

# record_write <kind> [<host>/]<owner>/<repo>#<number>: posts the caller's record.
#   shift-comment    a `Shift record |` comment on the shift issue. Allowed while the coordinator is
#                    active or draining, because a handoff posts its lines while it drains.
#   verdict-comment  a `Verdict:` comment on a PR that this coordinator registered (review_registered).
#                    Active only.
# The coordinator must be pinned (`coordinator pin`), the target must match the pins, the body must
# be a valid record for this caller and slice, and for a verdict the PR must have a review entry
# that this coordinator registered. All of it runs under the coordinators lock, with the post. A verdict
# also takes the reviews lock second (lock order: coordinators, then reviews) and holds it across the
# entry check and the post, so a concurrent `review remove` waits for the post or is refused. The state
# is checked again just before the post. Nothing is written to the registry.
record_write() {
  local kind=$1 target=$2 tid entry st first pin_host pin_repo pin_issue slice
  tid=$(require_caller)
  case $kind in
    shift-comment | verdict-comment) ;;
    *) die "record kind must be shift-comment or verdict-comment, not $kind" ;;
  esac
  record_parse "$target"
  record_read_body "$kind" "$target"
  first=${BODY%%$'\n'*}
  case $kind in
    shift-comment) [[ $first == "Shift record |"* ]] || die 'a shift-comment body must start with "Shift record |"' ;;
    verdict-comment) [[ $first == "Verdict:"* ]] || die 'a verdict-comment body must start with "Verdict:"' ;;
  esac
  lock_take "$coordinators"
  entry=$(registry_entry "$coordinators" "$tid") || record_die "this thread is not a registered coordinator; nothing is recorded"
  st=$(printf '%s' "$entry" | jq -r '.state // (if .draining == true then "draining" else "active" end)')
  case $kind:$st in
    shift-comment:active | shift-comment:draining | verdict-comment:active) ;;
    *) record_die "record $kind is not allowed while this coordinator is $st" ;;
  esac
  pin_host=$(printf '%s' "$entry" | jq -r '.record_host // ""')
  pin_repo=$(printf '%s' "$entry" | jq -r '.record_repo // ""')
  pin_issue=$(printf '%s' "$entry" | jq -r '.shift_issue // ""')
  slice=$(printf '%s' "$entry" | jq -r '.slice // ""')
  if [ -z "$pin_repo" ] || [ -z "$pin_issue" ] || [ -z "$slice" ]; then
    record_die "this coordinator has no pinned record target; the operator pins it once with: playbook-registry.sh coordinator pin <thread-id> <slice> <host>/<owner>/<repo>#<shift-issue>"
  fi
  if [ -z "$pin_host" ]; then
    record_die "this shift's pin has no recorded host (it was pinned before hosts were recorded), so nothing is posted; the operator confirms the host once with: playbook-registry.sh coordinator pin $tid $slice <host>/$pin_repo#$pin_issue"
  fi
  [ "$pin_host" = "$REC_HOST" ] && [ "$pin_repo" = "$REC_REPO" ] \
    || record_die "this shift records only in $pin_host/$pin_repo, not $REC_HOST/$REC_REPO"
  if [ "$kind" = shift-comment ] && [ "$pin_issue" != "$REC_NUM" ]; then
    record_die "this shift's record issue is #$pin_issue, not #$REC_NUM"
  fi
  if [ "$kind" = shift-comment ]; then
    record_shift_check "$BODY" "$tid" "$slice" || record_die "the shift record is invalid: $REC_WHY; nothing is posted"
    record_state_recheck "$tid" "$st"
    printf '%s\n' "$BODY" | timeout "$REC_POST_TIMEOUT" gh issue comment "$REC_NUM" --repo "$REC_HOST/$REC_REPO" --body-file - \
      || record_die "gh could not post the shift record to #$REC_NUM, or it timed out; it may have posted, so read the issue before you retry"
  else
    record_verdict_check "$BODY" "$REC_NUM" || record_die "the verdict is invalid: $REC_WHY; nothing is posted"
    # The reviews lock is taken second and held across the entry check and the post, so a concurrent
    # `review remove` (which takes only the reviews lock) waits for the post or is refused. It cannot
    # delete the entry that authorizes the verdict between the check and the post.
    lock_take_second "$reviews" || record_die "cannot take the lock $reviews.lock: it is held, or its stale lock could not be broken; nothing is posted"
    review_registered "$REC_HOST/$REC_REPO#$REC_NUM" "$tid" \
      || record_die "PR #$REC_NUM in $REC_HOST/$REC_REPO has no review entry that this coordinator registered (review snapshot or review add with --pr); nothing is posted"
    record_state_recheck "$tid" "$st"
    printf '%s\n' "$BODY" | timeout "$REC_POST_TIMEOUT" gh pr comment "$REC_NUM" --repo "$REC_HOST/$REC_REPO" --body-file - \
      || record_die "gh could not post the verdict to #$REC_NUM, or it timed out; it may have posted, so read the PR before you retry"
  fi
  lock_release
}

# coordinator_pin <thread-id> <slice> <host>/<owner>/<repo>#<shift-issue>: the operator's command.
# It sets the record target of a live coordinator (its host, repo and shift issue). The pin is set once.
#   - An unpinned entry takes the host, repo and issue given.
#   - The host must be named: a target with no host is refused, because a pin is the only write of a
#     host and a hostless target would store github.com, a host nobody named. This holds for a fresh
#     pin and for a legacy pin's confirmation alike, and a refusal writes nothing.
#   - A legacy pin (a repo and an issue, but no host, written before hosts were recorded) takes the
#     host given, once, and only when its repo and issue match the command. Confirming it is the only
#     way a legacy pin gets a host; the repo and the issue are never changed by it.
#   - A pin with a host keeps that host, repo and issue. The same values again are a no-op; another
#     host, repo or issue is refused.
# The slice is the entry's own slice, or, for an entry enrolled without one (an older startup), the
# slice the operator gives here (the startup's `coordinator add` may omit it). Setting it refuses a
# slice that another active or draining entry owns, the same rule as enrollment. The command is the
# operator's: it runs with no thread id. The guard refuses `coordinator pin` for every coordinator,
# and this command refuses any caller that has a thread id, so no thread pins itself or another entry.
coordinator_pin() {
  local tid=$1 slice=$2 target=$3 caller
  [ -n "$tid" ] || die "coordinator pin needs the thread id"
  [ -n "$slice" ] || die "coordinator pin needs the slice"
  record_parse "$target"
  # The host is named or the pin is refused, before the lock and any write: record_parse alone would
  # read a hostless target as github.com, and the pin would store that host.
  [[ $target == */*/* ]] || die "coordinator pin needs the host named, <host>/<owner>/<repo>#<shift-issue>, not $target; a target with no host is never stored as github.com"
  caller=$(thread_id)
  lock_take "$coordinators"
  if [ -n "$caller" ]; then
    record_die "coordinator pin is the operator's command, run with no thread id; the caller $caller may not pin"
  fi
  if ! write_registry "$coordinators" "$JQ_STATE"'
    if has($t) | not then error("coordinator pin: \($t) is not registered")
    elif (.[$t] | st) == "retired" then error("coordinator pin: \($t) is retired; pins go on a live entry")
    elif ((.[$t].slice // "") != "") and (.[$t].slice != $s) then
      error("coordinator pin: the slice of \($t) is \(.[$t].slice), not \($s)")
    elif ((.[$t].slice // "") == "") and any(to_entries[]; .key != $t
          and ((.value | st) == "active" or (.value | st) == "draining") and ((.value.slice // "") == $s)) then
      error("coordinator pin: slice \($s) already has an active or draining owner")
    elif ((.[$t].record_repo // "") != "")
      and (.[$t].record_repo != $r or ((.[$t].shift_issue // "") | tostring) != $n)
    then error("coordinator pin: \($t) is pinned to \(.[$t].record_repo) #\(.[$t].shift_issue // ""); the repo and the issue of a pin are never changed")
    elif ((.[$t].record_host // "") != "") and (.[$t].record_host != $h) then
      error("coordinator pin: \($t) is pinned to the host \(.[$t].record_host); a host is set once and never changed")
    else .[$t] += {slice: $s}
      + (if ((.[$t].record_host // "") == "") then {record_host: $h, record_repo: $r, shift_issue: ($n | tonumber)} else {} end)
    end
  ' --arg t "$tid" --arg s "$slice" --arg h "$REC_HOST" --arg r "$REC_REPO" --arg n "$REC_NUM"; then
    record_die "could not pin $tid"
  fi
  lock_release
  printf 'pinned: %s records in %s/%s#%s, slice %s\n' "$tid" "$REC_HOST" "$REC_REPO" "$REC_NUM" "$slice"
}

# ── Dispatch ───────────────────────────────────────────────────────────

[ $# -ge 1 ] || usage
case $1 in
  status | show) ;;
  *) refuse_if_bound "$@" ;;
esac
case $1 in
  coordinator)
    need $# 2 999
    case $2 in
      add)
        need $# 3 6
        coordinator_add_cmd "${@:3}"
        ;;
      remove)
        need $# 3 3
        coordinator_remove "$3"
        ;;
      retire)
        need $# 3 999
        coordinator_retire "$3" "${@:4}"
        ;;
      pin)
        need $# 5 5
        coordinator_pin "$3" "$4" "$5"
        ;;
      *) usage ;;
    esac
    ;;
  status)
    need $# 1 2
    status "${2:-}"
    ;;
  renew)
    need $# 1 1
    renew
    ;;
  drain)
    need $# 2 3
    drain "$2" "${3:-}"
    ;;
  bind-candidate)
    need $# 2 2
    bind_candidate "$2"
    ;;
  takeover)
    need $# 3 3
    takeover "$2" "$3"
    ;;
  abort)
    need $# 2 2
    abort "$2"
    ;;
  worker)
    need $# 2 5
    case $2 in
      add)
        if [ "${3:-}" = --branch ]; then
          need $# 4 4
          worker_add_branch "$4"
        elif [ "${3:-}" = --path ]; then
          need $# 4 5
          worker_add_path "${4:-}" "${5:-}"
        else
          need $# 4 5
          worker_add "$3" "$4" "${5:-}"
        fi
        ;;
      remove)
        if [ "${3:-}" = --branch ]; then
          need $# 4 4
          worker_remove_branch "$4"
        elif [ "${3:-}" = --path ]; then
          need $# 4 4
          worker_remove_path "$4"
        else
          need $# 3 3
          worker_remove "$3"
        fi
        ;;
      *) usage ;;
    esac
    ;;
  review)
    need $# 2 999
    case $2 in
      add)
        need $# 4 6
        review_add "${@:3}"
        ;;
      snapshot)
        shift 2
        review_snapshot "$@"
        ;;
      remove)
        if [ "${5:-}" = --keep-branch ]; then need $# 5 5
        elif [ "${5:-}" = --no-force ]; then need $# 5 5
        else need $# 3 4; fi
        review_remove "${@:3}"
        ;;
      *) usage ;;
    esac
    ;;
  record)
    need $# 3 3
    record_write "$2" "$3"
    ;;
  show)
    need $# 2 2
    show "$2"
    ;;
  *) usage ;;
esac
