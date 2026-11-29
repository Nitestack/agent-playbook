# shellcheck shell=bash
# PARSE_ERR, CMDS, W and the GIT_* results are read by the guards that source this file.
# shellcheck disable=SC2034
# Shared helpers for the PreToolUse guards. Sourced by the guards, never run.
# Needs bash 4 or newer, jq, git and GNU coreutils (`realpath -e` and `-m`).
#
# Contract of every guard: read the hook JSON on stdin, exit 0 to allow, or
# call `deny` (exit 2 with the reason on stderr, which Claude Code and Codex
# both feed back to the model; the JSON on stdout serves clients that read it).
# A guard that is not active for the current session must exit 0 before it
# reads anything, so ordinary interactive sessions are never disturbed.

# ── Decisions ──────────────────────────────────────────────────────────

deny() {
  jq -cn --arg reason "$1" '{
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "deny",
      permissionDecisionReason: $reason
    }
  }'
  printf '%s\n' "$1" >&2
  exit 2
}

# ── Registries ─────────────────────────────────────────────────────────

# thread_id: the identity of the current agent thread. PLAYBOOK_THREAD_ID wins;
# T3 Code sets T3CODE_THREAD_ID for every thread it runs, which is the fallback.
thread_id() {
  printf '%s' "${PLAYBOOK_THREAD_ID:-${T3CODE_THREAD_ID:-}}"
}

# registry_entry <file> <thread-id>
# Print the registry entry (a JSON object) of a thread and return 0, or return
# 1 when the file is missing, unreadable, malformed or does not list the
# thread. Accepted layouts: {"<thread-id>": {...}}, {"threads": {...}} and
# [{"thread_id": "<thread-id>", ...}] (also `threadId` / `id`).
registry_entry() {
  local file=$1 tid=$2 entry
  [ -r "$file" ] || return 1
  entry=$(jq -c --arg t "$tid" '
    def pick($t):
      if type == "array" then
        map(select(type == "object" and ((.thread_id // .threadId // .id) == $t))) | first
      elif type == "object" and ((.threads | type) as $ty | $ty == "object" or $ty == "array") then
        .threads | pick($t)
      elif type == "object" then .[$t]
      else null end;
    pick($t) // empty | if type == "object" then . else {} end
  ' "$file" 2>/dev/null) || return 1
  [ -n "$entry" ] || return 1
  printf '%s' "$entry"
}

# Path keys: a registry may also hold entries keyed by an absolute canonical
# directory (a worktree or a snapshot root). Such an entry covers that directory
# and everything below it, so it binds a child launched into the directory before
# the child has a thread id. Thread ids never start with "/", so the two key
# spaces cannot collide. The deepest registered directory that contains the
# session directory wins.

# registry_path_key <file> <canonical-dir>: print the key of the deepest path key that
# equals <canonical-dir> or contains it; return 1 when there is none.
registry_path_key() {
  local file=$1 dir=$2 key
  [ -r "$file" ] || return 1
  key=$(jq -r --arg d "$dir" '
    [ keys[] as $k | select(($k | startswith("/")) and (($d == $k) or ($d | startswith($k + "/")))) | $k ]
    | sort_by(length) | last // empty
  ' "$file" 2>/dev/null) || return 1
  [ -n "$key" ] || return 1
  printf '%s' "$key"
}

# pwd_path_key <file>: registry_path_key for the session directory, which is the
# guard's $PWD (set by the harness; bash validates it on startup). Returns 0 with the
# key, 1 when no path key contains the directory, and 2 when $PWD is empty: bash
# leaves it empty once the directory was removed, so it cannot be named and the
# caller must decide without a match.
pwd_path_key() {
  local here
  [ -n "${PWD:-}" ] || return 2
  here=$(realpath -m -- "$PWD") || return 2
  registry_path_key "$1" "$here"
}

# registry_has_session_keys <file>: true when the registry holds a path key or a
# branch key, that is, an entry that can bind a session without its thread id.
registry_has_session_keys() {
  [ -r "$1" ] && jq -e 'keys | any(startswith("/") or startswith("branch:"))' "$1" >/dev/null 2>&1
}

# Branch keys: a registry may also hold entries keyed by "branch:<name>". Such an
# entry binds the session whose current branch is <name>. T3 Code creates a child's
# worktree at launch, so its path is unknown beforehand, but its branch is known and
# the registration can precede the launch. The branch is read from the session
# directory with symbolic-ref: a detached HEAD, or a directory outside any repository,
# matches nothing. Thread ids never start with "branch:", so the key spaces are disjoint.

# registry_has_branch_keys <file>: true when the registry holds any branch key.
registry_has_branch_keys() {
  [ -r "$1" ] && jq -e 'keys | any(startswith("branch:"))' "$1" >/dev/null 2>&1
}

# registry_branch_entry <file> <branch>: print the entry keyed branch:<branch>; return
# 1 when the file is missing or holds no such entry.
registry_branch_entry() {
  local file=$1 entry
  [ -r "$file" ] || return 1
  entry=$(jq -c --arg k "branch:$2" '.[$k] | select(type == "object")' "$file" 2>/dev/null) || return 1
  [ -n "$entry" ] || return 1
  printf '%s' "$entry"
}

# session_branch: print the branch the session directory ($PWD, resolved with
# realpath) is on, then the toplevel of its worktree on the next line. Fails when
# $PWD is empty or gone, outside a repository, or on a detached HEAD.
session_branch() {
  local here top branch
  [ -n "${PWD:-}" ] || return 1
  here=$(realpath -m -- "$PWD") || return 1
  branch=$(git -C "$here" symbolic-ref --short -q HEAD 2>/dev/null) || return 1
  [ -n "$branch" ] || return 1
  top=$(git -C "$here" rev-parse --show-toplevel 2>/dev/null) || return 1
  top=$(realpath -e -- "$top") || return 1
  printf '%s\n%s\n' "$branch" "$top"
}

# ── Locks ──────────────────────────────────────────────────────────────
#
# A registry lock is a directory made with mkdir, "<registry>.lock". Its holder writes
# "<pid> <epoch-seconds> <process start>" into <lock>/owner. The start is field 22 of
# /proc/<pid>/stat (proc_start), so the owner names one process even after a pid is reused.
#
# A lock is broken only when its owner is provably gone:
#   - kill -0 fails for the recorded pid (the process is dead), or
#   - the pid is alive but its start time differs from the recorded one (the pid was reused).
# A live owner keeps its lock however old the lock is: the waiter waits, and lock_acquire
# refuses after its tries. The age rule applies only to a lock with no usable owner, where the
# writer died before it wrote one, or is about to write it. The writer of a registry change
# holds the lock across its whole check and write, so a stale break can never land inside it.
#
# Limit (documented, not fixed): kill -0 answers only for a pid in this PID namespace. A
# live owner in another namespace, such as a container, looks dead, so its lock is broken.
# Without /proc the start time is unknown, and only kill -0 decides.
#
# A stale lock is broken only under a second lock, "<lock>.break", taken with mkdir. The break-lock
# holder reads the owner of <lock> again and removes <lock> only when that text is exactly the
# owner the waiter judged, and lock_stale still holds for it. No live lock is ever renamed, so a
# live replacement stays on its path: a stale judgment cannot vacate it, and no third process can
# take the path from under its holder. A waiter that finds the break-lock held by a live breaker
# retries later.
# A break-lock is never recovered automatically. One whose owner is dead, whose pid was reused, or
# that has no usable owner and is older than the stale window is abandoned: the waiter refuses at
# once, prints "abandoned break-lock <path>; operator: verify no live owner, then remove it", and
# touches neither lock. The operator removes the break-lock by hand. Until then registry writes are
# refused (fail closed).
# Limit (documented, not fixed): bash has no compare-and-remove. A breaker killed inside its
# few-millisecond section leaves an abandoned break-lock, and the registry then refuses every break
# of that lock until the operator removes it. The registry itself stays atomic (a temporary file,
# then mv), so it is never left half-written.

LOCK_STALE_SECONDS=30

# proc_start <pid>: the start time of a process (field 22 of /proc/<pid>/stat, clock ticks since
# boot), or nothing when /proc does not give it. It is compared, never printed to a user.
proc_start() {
  local stat rest
  local -a fields=()
  stat=$(cat -- "/proc/$1/stat" 2>/dev/null) || return 0
  rest=${stat##*) }
  read -r -a fields <<<"$rest" || true
  if [ "${#fields[@]}" -ge 20 ]; then printf '%s' "${fields[19]}"; fi
  return 0
}

# lock_stale <lock> <owner-text>: true when the lock may be broken. See the notes above.
lock_stale() {
  local lock=$1 owner=$2 pid="" stamp="" start="" now cur
  now=$(date +%s)
  read -r pid stamp start _ <<<"$owner" || true
  if [[ $pid =~ ^[0-9]+$ && $stamp =~ ^[0-9]+$ ]]; then
    kill -0 "$pid" 2>/dev/null || return 0
    if [[ $start =~ ^[0-9]+$ ]]; then
      cur=$(proc_start "$pid")
      if [ -n "$cur" ] && [ "$cur" != "$start" ]; then return 0; fi
    fi
    return 1
  fi
  stamp=$(stat -c %Y -- "$lock" 2>/dev/null) || return 1
  [ $((now - stamp)) -gt "$LOCK_STALE_SECONDS" ]
}

# lock_break <lock> <judged-owner>: break a stale lock, or do nothing. <judged-owner> is the owner
# text the caller read before it judged the lock stale. The break runs under "<lock>.break", taken
# with mkdir: while it is held, nobody else removes <lock>, and <lock> cannot be re-created (mkdir
# fails while it exists), so the owner text read under the break-lock is the text that stays on the
# path. It is removed only when that text equals <judged-owner> and lock_stale still holds for it,
# which a fresh replacement by a live writer never does: its owner text differs, and for a lock with
# no owner yet its directory is new. When the break-lock is held by a live breaker this call returns
# 0 at once and the caller retries. When the break-lock is abandoned (lock_stale holds for it) this
# call removes nothing, prints the "abandoned break-lock" message and returns 2: the operator removes
# it. Nothing here renames a lock.
# The single-argument form has no judgment to check: its caller asserts the lock is dead, and the
# lock is removed under the break-lock without reading its owner. lock_acquire never uses it.
lock_break() {
  local lock=$1 judged=${2-} brk bowner cur
  brk="$lock.break"
  if ! mkdir -- "$brk" 2>/dev/null; then
    bowner=$(cat -- "$brk/owner" 2>/dev/null) || bowner=""
    if lock_stale "$brk" "$bowner"; then
      printf 'abandoned break-lock %s; operator: verify no live owner, then remove it\n' "$brk" >&2
      return 2
    fi
    return 0
  fi
  printf '%s %s %s\n' "$$" "$(date +%s)" "$(proc_start "$$")" >"$brk/owner" || true
  if [ "$#" -lt 2 ]; then
    rm -rf -- "$lock"
  else
    cur=$(cat -- "$lock/owner" 2>/dev/null) || cur=""
    if [ "$cur" = "$judged" ] && lock_stale "$lock" "$cur"; then
      rm -rf -- "$lock"
    fi
  fi
  rm -rf -- "$brk"
  return 0
}

# lock_acquire <lock> <tries>: take the lock, waiting 0.1 s per try and breaking a stale
# one. Returns 1 when it is still held after <tries> tries. A live owner's lock is never
# broken, so a waiter that outlasts its tries is refused instead. An abandoned break-lock is
# never removed, so the waiter returns 1 at once, with the "abandoned break-lock" message.
lock_acquire() {
  local lock=$1 max=$2 tries=0 owner
  until mkdir -- "$lock" 2>/dev/null; do
    owner=$(cat -- "$lock/owner" 2>/dev/null) || owner=""
    if lock_stale "$lock" "$owner"; then
      lock_break "$lock" "$owner" || return 1
    fi
    tries=$((tries + 1))
    if ((tries >= max)); then return 1; fi
    sleep 0.1
  done
  printf '%s %s %s\n' "$$" "$(date +%s)" "$(proc_start "$$")" >"$lock/owner" || true
  return 0
}

# lock_free <lock>: release the lock when this process holds it.
lock_free() {
  if [ "$(cut -d' ' -f1 -- "$1/owner" 2>/dev/null)" = "$$" ]; then
    rm -rf -- "$1"
  fi
}

# registry_commit <registry> <result-json>: write the "registry" member of a result
# atomically (a temporary file, then mv). The caller holds the lock. Returns 1 on failure
# and leaves no temporary file behind.
registry_commit() {
  local file=$1 res=$2 tmp
  tmp=$(mktemp -- "$file.XXXXXX") || return 1
  if jq -c '.registry' <<<"$res" >"$tmp" && mv -f -- "$tmp" "$file"; then
    return 0
  fi
  rm -f -- "$tmp"
  return 1
}

# ── Sticky binding ─────────────────────────────────────────────────────
#
# The first time a session matches a registry entry, the binding is recorded in the same
# registry, so later calls match the recorded keys first:
#   - on a branch match, the worktree toplevel becomes a path key. Its value is the branch
#     entry plus "worktree" and "branch_bound": true, so a detached HEAD in that worktree
#     (a rebase) stays bound, and a second worktree on the branch is refused;
#   - on a branch or a path match, the session's thread id becomes a key too: a pin. Its
#     value is the same entry plus "pinned_to": <the path key>. The thread then stays bound
#     whatever its directory is, so a shell that moves its directory cannot leave the binding.
# `playbook-registry.sh worker|review remove --branch` drops the branch's keys and pins
# (JQ_BRANCH_DROP); `--path` drops the path key and its pins (JQ_KEY_DROP).

# record_sticky_path <registry> <branch> <toplevel> [<thread-id>]: record the path key of a
# branch-bound worktree and, when a thread id is given, its pin, in one locked write.
# Returns:
#   0  recorded, or both keys already hold exactly those values (idempotent);
#   3  refused: the branch is bound to another worktree, or a key is held by another entry;
#      an existing key is never overwritten;
#   4  cannot record: the lock is held for about 3 seconds, the registry is unreadable,
#      not a {...} map, has no branch key for <branch>, or cannot be written.
# The caller denies the call on any code but 0. Nothing is written on a failure.
record_sticky_path() {
  local file=$1 branch=$2 top=$3 tid=${4:-} res verdict rc=4
  [ -r "$file" ] || return 4
  lock_acquire "$file.lock" 30 || return 4
  res=$(jq -c --arg b "$branch" --arg t "$top" --arg th "$tid" '
    (.["branch:" + $b]) as $be
    | ($be + {worktree: $t, branch_bound: true}) as $val
    | ($val + {pinned_to: $t}) as $pin
    | if ($be | type) != "object" then {verdict: "missing"}
      elif (has($t) and .[$t] != $val) or ($th != "" and has($th) and .[$th] != $pin) then
        {verdict: "taken"}
      elif (has($t) | not) and any(to_entries[]; (.key | startswith("/")) and ((.value | type) == "object")
                and (.value.branch_bound == true) and (.value.branch == $b)) then {verdict: "other"}
      elif has($t) and ($th == "" or has($th)) then {verdict: "same"}
      else {verdict: "ok", registry: (.[$t] = $val | if $th == "" then . else .[$th] = $pin end)}
      end
  ' "$file" 2>/dev/null) || res=""
  verdict=$(jq -r '.verdict // ""' <<<"$res" 2>/dev/null) || verdict=""
  case $verdict in
    same) rc=0 ;;
    taken | other) rc=3 ;;
    ok) registry_commit "$file" "$res" && rc=0 ;;
  esac
  lock_free "$file.lock"
  return "$rc"
}

# pin_thread <registry> <path-key> <thread-id>: pin a thread to the entry under the path key
# it matched first. The thread key holds that entry plus "pinned_to": <path-key>, in one
# locked write. Returns 0 when pinned, or already pinned to exactly that, 3 when the thread
# id holds another value, and 4 when the lock or the write fails. Nothing is written on a
# failure.
pin_thread() {
  local file=$1 key=$2 tid=$3 res verdict rc=4
  [ -r "$file" ] || return 4
  lock_acquire "$file.lock" 30 || return 4
  res=$(jq -c --arg k "$key" --arg th "$tid" '
    (.[$k]) as $e
    | if ($e | type) != "object" then {verdict: "missing"}
      else ($e + {pinned_to: $k}) as $pin
      | if has($th) then {verdict: (if .[$th] == $pin then "same" else "taken" end)}
        else {verdict: "ok", registry: (.[$th] = $pin)} end
      end
  ' "$file" 2>/dev/null) || res=""
  verdict=$(jq -r '.verdict // ""' <<<"$res" 2>/dev/null) || verdict=""
  case $verdict in
    same) rc=0 ;;
    taken) rc=3 ;;
    ok) registry_commit "$file" "$res" && rc=0 ;;
  esac
  lock_free "$file.lock"
  return "$rc"
}

# coordinator_registry_file: the coordinator registry, as the coordinator guard names it.
coordinator_registry_file() {
  printf '%s' "${PLAYBOOK_COORDINATOR_REGISTRY:-${HOME:-}/.local/state/agent-playbook/coordinator-threads.json}"
}

# is_coordinator <thread-id>: true when the coordinator registry holds an entry for the
# thread, in any state. A coordinator is never bound as a worker or a reviewer, so it is
# never pinned either: a pin would keep it under the worker guard.
is_coordinator() {
  [ -n "$1" ] && registry_entry "$(coordinator_registry_file)" "$1" >/dev/null
}

# session_binding_from_entry: when ENTRY is a branch-bound entry, set SESSION_BRANCH and
# SESSION_TOPLEVEL from it, so the guards know the session may not leave its branch.
session_binding_from_entry() {
  if [ "$(jq -r '.branch_bound // false' <<<"$ENTRY")" = true ]; then
    SESSION_BRANCH=$(jq -r '.branch // ""' <<<"$ENTRY")
    SESSION_TOPLEVEL=$(jq -r '.worktree // ""' <<<"$ENTRY")
  fi
}

# find_session_entry <registry>: the registry entry that binds this session, by
# precedence: the thread id, then the deepest path key that holds the session directory,
# then the branch key of the session's branch. A path match pins the thread id, and a
# branch match records the worktree as a path key and pins the thread id too
# (record_sticky_path), so later calls match the thread id first, wherever the shell is.
# A thread id with an entry in the coordinator registry is never bound and never pinned: the
# answer is 1 (not bound), whatever the directory is.
# Sets ENTRY (the entry JSON), SESSION_BRANCH (the branch the session is bound to by a
# branch key or a branch-bound entry, else empty), SESSION_TOPLEVEL (the worktree root of
# that branch, else empty) and SESSION_DENY (the reason when the binding is refused).
# Returns 0 when bound, 1 when nothing binds the session, 2 when the session directory is
# gone while a path or branch key exists, and 3 when the binding is refused or cannot be
# recorded. 2 and 3 mean the caller must deny every tool; a deny is safe because nothing is
# written on a refusal. With FSE_READONLY=1 nothing is recorded: a match is reported only,
# which is how the registry script checks its own caller.
find_session_entry() {
  local file=$1 tid prc=0 key info branch top rec=0
  ENTRY=""
  SESSION_BRANCH=""
  SESSION_TOPLEVEL=""
  SESSION_DENY=""
  tid=$(thread_id)
  # A coordinator is never bound, by thread, path or branch, and no pin is written for it.
  # A pin recorded before this rule keeps no force either.
  if is_coordinator "$tid"; then return 1; fi
  if [ -n "$tid" ] && ENTRY=$(registry_entry "$file" "$tid"); then
    session_binding_from_entry
    return 0
  fi
  key=$(pwd_path_key "$file") || prc=$?
  case $prc in
    0)
      ENTRY=$(jq -c --arg k "$key" '.[$k]' "$file" 2>/dev/null) || ENTRY=""
      if [ -n "$tid" ] && [ "${FSE_READONLY:-0}" != 1 ]; then
        if ! pin_thread "$file" "$key" "$tid"; then
          ENTRY=""
          SESSION_DENY="could not record the thread $tid against $key: the registry is locked or cannot be written"
          return 3
        fi
      fi
      session_binding_from_entry
      return 0
      ;;
    2)
      if registry_has_session_keys "$file"; then return 2; fi
      return 1
      ;;
  esac
  if registry_has_branch_keys "$file" && info=$(session_branch); then
    branch=${info%%$'\n'*}
    top=${info#*$'\n'}
    if ENTRY=$(registry_branch_entry "$file" "$branch"); then
      if [ "${FSE_READONLY:-0}" = 1 ]; then
        SESSION_BRANCH=$branch
        SESSION_TOPLEVEL=$top
        return 0
      fi
      record_sticky_path "$file" "$branch" "$top" "$tid" || rec=$?
      if [ "$rec" = 0 ]; then
        SESSION_BRANCH=$branch
        SESSION_TOPLEVEL=$top
        return 0
      fi
      if [ "$rec" = 3 ]; then
        SESSION_DENY="branch $branch is already bound to another worktree, or $top is held by another registry entry; this worktree cannot take the branch. If the bound session is finished, unregister the branch with playbook-registry.sh (worker or review remove --branch $branch) and register it again. Otherwise use a new branch name for this worktree"
      else
        SESSION_DENY="could not record the worktree $top for branch $branch: the registry is locked or cannot be written"
      fi
      ENTRY=""
      return 3
    fi
  fi
  ENTRY=""
  return 1
}

# ── Hook input ─────────────────────────────────────────────────────────

# tool_command: the shell command of a Bash-like tool call. Codex passes
# `["bash", "-lc", "<script>"]`; that is reduced to the script.
tool_command() {
  jq -r '
    (.tool_input.command // .tool_input.cmd // "")
    | if type == "array" then
        (if length >= 3 and (.[0] | test("(^|/)(ba|z|da)?sh$")) and (.[1] | test("^-[a-z]*c$"))
         then .[2] else join(" ") end)
      else . end
  ' <<<"$HOOK_INPUT"
}

# ── Paths ──────────────────────────────────────────────────────────────

# tool_cwd: the directory a tool call runs in, or empty when the hook input does
# not say. Codex shell calls carry `workdir`; Claude Code passes the session `cwd`.
tool_cwd() {
  jq -r '.tool_input.workdir // .tool_input.cwd // .cwd // ""' <<<"$HOOK_INPUT"
}

# canon_path <path> <base-dir>: absolute path with `.`/`..` and every existing
# symlink resolved; the path itself need not exist.
canon_path() {
  local p=$1 base=$2
  case $p in
    /*) ;;
    *) p="$base/$p" ;;
  esac
  realpath -m -- "$p"
}

# path_inside <canonical-path> <canonical-root>
path_inside() {
  [ "$1" = "$2" ] || [[ $1 == "${2%/}"/* ]]
}

# has_dotdot <path>: true when a path component is `..`.
has_dotdot() {
  [[ $1 == .. || $1 == ../* || $1 == */.. || $1 == */../* ]]
}

# worktrees_root: where a coordinator may create worker worktrees, and where
# review worktrees are made: $PLAYBOOK_WORKTREES_ROOT, default
# ~/.local/state/agent-playbook/worktrees. Resolve it with realpath -m before use.
worktrees_root() {
  printf '%s' "${PLAYBOOK_WORKTREES_ROOT:-${HOME:-}/.local/state/agent-playbook/worktrees}"
}

# ── Branches ───────────────────────────────────────────────────────────

# protected_branch <name>: true when <name> is one of $PLAYBOOK_PROTECTED_BRANCHES
# (default "main master develop"). Shared by the worker and coordinator guards.
protected_branch() {
  local b
  local -a list
  read -ra list <<<"${PLAYBOOK_PROTECTED_BRANCHES:-main master develop}"
  for b in "${list[@]}"; do
    [ "$1" = "$b" ] && return 0
  done
  return 1
}

# ── Shell command parsing ──────────────────────────────────────────────
#
# parse_command <string> splits a shell command line into simple commands.
# It honors quotes, escapes, separators (; & | newline and parentheses) and
# comments, which is enough to match on words without being fooled by quoted
# text. It is a guard, not a shell: it refuses what it cannot follow, and
# callers fail closed. Refused: command and process substitution ($( ),
# backticks, <( )), input redirection and here-documents, and every output
# redirection except `2>&1`-style duplication and `>/dev/null`.
#
# Result: CMDS holds one element per simple command: its words joined by US, then RS, then one
# flag digit per word (a bit set, see WX below). split_cmd <element> fills the array W with its
# words and WX with their flags. Neither US nor RS may appear in the command text (refused), so
# the separators are exact.
#
# WX matters for the screened text tools. A word's flag is a bit set:
#   1: a character the shell would expand is unquoted: glob characters * ? [, brace {, a tilde ~ at
#      the start of a word or right after an = or : (see the '~' case), and a $ that starts an
#      expansion (see _dollar_expands; the double-quoted $ too, and a $'
#      inside double quotes, which is literal to the shell but refused as an ANSI-C look-alike).
#      Backslash-escaped and quoted characters are literal and not flagged. The shell passes such
#      a word to the program as the words it expands to, so the argv can differ from W:
#      `uniq *.txt` can become two operands, `sort $X` can become an option.
#   2: a line continuation (backslash-newline) inside the word. The shell removes it before it
#      recognises an expansion, so `$\<newline>HOME` expands although the parser reads a literal $.
#   4: a $"…" locale string. The shell translates it, so its text can differ from the text read.
# Backticks and process substitution are refused by the parser itself.
#
# ANSI-C $'…' is decoded by the parser (see _ansi_escape), so its text is literal and the option
# checks see the decoded argument.

US=$'\x1f'
RS=$'\x1e'
CMDS=()
W=()
WX=()
PARSE_ERR=""

# _dollar_expands <next>: true when a $ followed by <next> starts an expansion: a parameter name,
# a digit, {, [ (arithmetic) or a special parameter. Any other next character (a quote, a space,
# the end of the word) leaves the $ literal. The caller refuses $( before asking.
_dollar_expands() {
  case $1 in
    [A-Za-z_0-9] | '{' | '[' | '@' | '*' | '#' | '?' | '-' | '$' | '!') return 0 ;;
  esac
  return 1
}

# _ansi_escape <s> <i>: decode the ANSI-C escape whose backslash is s[i], inside $'...'. Sets
# ESC_CHAR to the decoded text and ESC_NEXT to the index just after the escape. Supported:
# \\ \' \" \? \a \b \e \E \f \n \r \t \v, \NNN (1 to 3 octal digits) and \xHH (1 or 2 hex digits).
# Any other escape is refused with a reason rather than guessed. A NUL (bash would truncate the
# word) and a US or RS byte (the separators of parse_command) are refused too.
ESC_CHAR=""
ESC_NEXT=0
_ansi_escape() {
  local s=$1 i=$2 n=${#1} c j v=0 k=0 base=0 maxd=0 digit
  c=${s:i+1:1}
  case $c in
    '\' | "'" | '"' | '?') ESC_CHAR=$c ;;
    a) ESC_CHAR=$'\a' ;;
    b) ESC_CHAR=$'\b' ;;
    e | E) ESC_CHAR=$'\e' ;;
    f) ESC_CHAR=$'\f' ;;
    n) ESC_CHAR=$'\n' ;;
    r) ESC_CHAR=$'\r' ;;
    t) ESC_CHAR=$'\t' ;;
    v) ESC_CHAR=$'\v' ;;
    [0-7]) base=8 maxd=3 ;;
    x) base=16 maxd=2 ;;
    *)
      PARSE_ERR="unsupported ANSI-C escape \\$c in \$'...'; quote the argument without \$'...'"
      return 1
      ;;
  esac
  if ((base)); then
    j=$((i + 1))
    if ((base == 16)); then j=$((i + 2)); fi
    while ((k < maxd && j < n)); do
      digit=${s:j:1}
      if ((base == 8)); then
        [[ $digit == [0-7] ]] || break
      else
        [[ $digit == [0-9a-fA-F] ]] || break
      fi
      v=$((v * base + ${base}#${digit}))
      k=$((k + 1))
      j=$((j + 1))
    done
    if ((k == 0)); then
      PARSE_ERR="ANSI-C \\x needs one or two hex digits; quote the argument without \$'...'"
      return 1
    fi
    v=$((v & 255))
    if ((v == 0)); then
      PARSE_ERR="a NUL byte in an ANSI-C string is not supported; quote the argument without \$'...'"
      return 1
    fi
    printf -v ESC_CHAR "\\$((v / 64))$((v / 8 % 8))$((v % 8))"
    ESC_NEXT=$j
  else
    ESC_NEXT=$((i + 2))
  fi
  if [ "$ESC_CHAR" = "$US" ] || [ "$ESC_CHAR" = "$RS" ]; then
    PARSE_ERR="an ANSI-C escape decodes to control byte 0x1e or 0x1f, which is not allowed"
    return 1
  fi
  return 0
}

# The helpers below read and write the locals of parse_command (dynamic scoping).
_flush_word() {
  if ((inword)); then
    words+=("$cur")
    xflags+=("$curx")
  fi
  cur=""
  curx=0
  inword=0
}

_flush_cmd() {
  local w x joined="" flags="" first=1
  if ((${#words[@]} > 0)); then
    for w in "${words[@]}"; do
      if ((first)); then
        joined=$w
        first=0
      else
        joined+="$US$w"
      fi
    done
    for x in "${xflags[@]}"; do flags+=$x; done
    CMDS+=("$joined$RS$flags")
  fi
  words=()
  xflags=()
}

parse_command() {
  local s=$1 n i=0 cur="" curx=0 inword=0 words=() xflags=() q="" c nxt rest redir_len
  local re_dup='^(>&[0-9]+)($|[[:space:];|&)])'
  local re_null='^(>>?[[:space:]]*/dev/null)($|[[:space:];|&)])'
  n=${#s}
  CMDS=()
  PARSE_ERR=""
  if [[ $s == *"$US"* || $s == *"$RS"* ]]; then
    PARSE_ERR="control bytes 0x1e and 0x1f are not allowed"
    return 1
  fi
  while ((i < n)); do
    c=${s:i:1}
    if [ "$q" = "'" ]; then
      if [ "$c" = "'" ]; then q=""; else cur+=$c; fi
    elif [ "$q" = ansi ]; then
      # $'...': the escapes are decoded, and the decoded text is literal.
      case $c in
        "'") q="" ;;
        '\')
          _ansi_escape "$s" "$i" || return 1
          cur+=$ESC_CHAR
          i=$((ESC_NEXT - 1))
          ;;
        *) cur+=$c ;;
      esac
    elif [ "$q" = '"' ]; then
      case $c in
        '"') q="" ;;
        '\')
          nxt=${s:i+1:1}
          case $nxt in
            '"' | '\' | '$' | '`')
              cur+=$nxt
              i=$((i + 1))
              ;;
            $'\n')
              # The shell removes a line continuation inside double quotes too (see WX).
              curx=$((curx | 2))
              i=$((i + 1))
              ;;
            *) cur+=$c ;;
          esac
          ;;
        '`')
          PARSE_ERR="backtick substitution is not allowed here"
          return 1
          ;;
        '$')
          if [ "${s:i+1:1}" = "(" ]; then
            PARSE_ERR="command substitution is not allowed here"
            return 1
          fi
          cur+=$c
          # Bash keeps a $ before ' literal inside double quotes. It is flagged anyway: the same text
          # unquoted would be an ANSI-C string, so the guard refuses the look-alike rather than guess.
          if _dollar_expands "${s:i+1:1}" || [ "${s:i+1:1}" = "'" ]; then curx=$((curx | 1)); fi
          ;;
        *) cur+=$c ;;
      esac
    else
      case $c in
        "'")
          q="'"
          inword=1
          ;;
        '"')
          q='"'
          inword=1
          ;;
        '\')
          nxt=${s:i+1:1}
          i=$((i + 1))
          if [ "$nxt" != $'\n' ]; then
            cur+=$nxt
            inword=1
          elif ((inword)); then
            # A continuation inside a word is removed by the shell before it reads an expansion.
            curx=$((curx | 2))
          fi
          ;;
        '`')
          PARSE_ERR="backtick substitution is not allowed here"
          return 1
          ;;
        '$')
          nxt=${s:i+1:1}
          case $nxt in
            '(')
              PARSE_ERR="command substitution is not allowed here"
              return 1
              ;;
            "'")
              # $'...' (ANSI-C): the quote is consumed here and the next state decodes it.
              q=ansi
              inword=1
              i=$((i + 1))
              ;;
            '"')
              # $"..." is a locale string: the shell translates it, so the word is flagged (see WX)
              # and the screened tools refuse it. Otherwise it reads as a double-quoted string.
              q='"'
              inword=1
              curx=$((curx | 4))
              i=$((i + 1))
              ;;
            *)
              cur+=$c
              inword=1
              if _dollar_expands "$nxt"; then curx=$((curx | 1)); fi
              ;;
          esac
          ;;
        '*' | '?' | '[' | '{')
          # Glob and brace characters: the shell may expand them (see the header note).
          cur+=$c
          inword=1
          curx=$((curx | 1))
          ;;
        '~')
          # A tilde expands at the start of a word and after = or : (x=~, PATH=a:~/b, --opt=~), since
          # bash expands it in assignment-shaped words, arguments included. HEAD~1 and main~3 stay literal.
          # A quoted or escaped = or : before the ~ is flagged too: conservative, the parser does not
          # track the quoting of the character before the ~.
          if [ -z "$cur" ] || [[ $cur == *[=:] ]]; then curx=$((curx | 1)); fi
          cur+=$c
          inword=1
          ;;
        ' ' | $'\t' | $'\r') _flush_word ;;
        $'\n' | ';' | '|' | '&' | '(' | ')')
          _flush_word
          _flush_cmd
          ;;
        '#')
          if ((inword)); then
            cur+=$c
          else
            while ((i + 1 < n)) && [ "${s:i+1:1}" != $'\n' ]; do i=$((i + 1)); done
          fi
          ;;
        '<')
          PARSE_ERR="input redirection, here-documents and process substitution are not allowed here"
          return 1
          ;;
        '>')
          rest=${s:i}
          if [[ $rest =~ $re_dup || $rest =~ $re_null ]]; then
            # Redirection to a descriptor or /dev/null; drop a glued `2` of `2>&1`.
            # Read BASH_REMATCH before any other [[ =~ ]] overwrites it.
            redir_len=${#BASH_REMATCH[1]}
            if [[ $cur =~ ^[0-9]+$ ]]; then
              cur=""
              curx=0
              inword=0
            fi
            i=$((i + redir_len - 1))
          else
            PARSE_ERR="output redirection is not allowed here"
            return 1
          fi
          ;;
        *)
          cur+=$c
          inword=1
          ;;
      esac
    fi
    i=$((i + 1))
  done
  if [ -n "$q" ]; then
    PARSE_ERR="unterminated quote"
    return 1
  fi
  _flush_word
  _flush_cmd
}

# split_cmd <element of CMDS>: fill W with the words of one simple command, and WX with one flag
# digit per word (the bits listed in parse_command).
split_cmd() {
  local t=$1 f="" k
  W=()
  WX=()
  if [[ $t == *"$RS"* ]]; then
    f=${t##*"$RS"}
    t=${t%"$RS"*}
  fi
  while [[ $t == *"$US"* ]]; do
    W+=("${t%%"$US"*}")
    t=${t#*"$US"}
  done
  W+=("$t")
  for ((k = 0; k < ${#f}; k++)); do
    WX+=("${f:k:1}")
  done
}

# ── git ────────────────────────────────────────────────────────────────

GIT_DIRS=()
GIT_SUB=""
GIT_ARGS=()
GIT_BAD=""

# git_parse: analyze W (W[0] is git). Sets GIT_DIRS (the -C values in order),
# GIT_SUB, GIT_ARGS and GIT_BAD (non-empty when an option before the
# subcommand cannot be analyzed: `-c`, `--git-dir`, `--exec-path`, ...).
git_parse() {
  local i=1 n=${#W[@]} w
  GIT_DIRS=()
  GIT_SUB=""
  GIT_ARGS=()
  GIT_BAD=""
  while ((i < n)); do
    w=${W[i]}
    case $w in
      -C)
        if ((i + 1 >= n)); then
          GIT_BAD="git -C needs a directory"
          return 0
        fi
        GIT_DIRS+=("${W[i + 1]}")
        i=$((i + 2))
        ;;
      --no-pager | --no-optional-locks | -P) i=$((i + 1)) ;;
      -*)
        GIT_BAD="git option $w before the subcommand cannot be analyzed"
        if [ "$w" = -c ]; then
          GIT_BAD+="; for a commit identity set GIT_AUTHOR_NAME, GIT_AUTHOR_EMAIL, GIT_COMMITTER_NAME and GIT_COMMITTER_EMAIL in the environment instead of -c user.name/-c user.email"
        fi
        return 0
        ;;
      *)
        GIT_SUB=$w
        GIT_ARGS=("${W[@]:i+1}")
        return 0
        ;;
    esac
  done
}

# git_is_readonly: true when the parsed git command (GIT_SUB, GIT_ARGS) cannot
# change the repository, its index, its config or any file, and runs no
# program named on the command line.
git_is_readonly() {
  local a has_list=0 positional=0 i n=${#GIT_ARGS[@]}
  case $GIT_SUB in
    status | log | diff | show | rev-parse | merge-base | rev-list | ls-files | ls-tree | cat-file | \
      range-diff | patch-id | describe | for-each-ref | blame | shortlog | show-ref | ls-remote | \
      name-rev | check-ignore | diff-tree | version)
      for a in "${GIT_ARGS[@]}"; do
        case $a in
          --output | --output=*) return 1 ;;
          # ls-remote runs the program these options name.
          --upload-pack | --upload-pack=* | --exec | --exec=*) return 1 ;;
          # External diff and text conversion drivers run programs too.
          --ext-diff | --textconv) return 1 ;;
        esac
      done
      return 0
      ;;
    branch)
      i=0
      while ((i < n)); do
        a=${GIT_ARGS[i]}
        case $a in
          --list | -l | --show-current) has_list=1 ;;
          --merged | --no-merged | --contains | --no-contains | --points-at)
            # These take an optional commit; consume it so it is not read as a new branch name.
            if ((i + 1 < n)) && [[ ${GIT_ARGS[i + 1]} != -* ]]; then i=$((i + 1)); fi
            has_list=1
            ;;
          --merged=* | --no-merged=* | --contains=* | --no-contains=* | --points-at=*) has_list=1 ;;
          -a | -r | -v | -vv | --all | --remotes | --verbose | --sort=* | --format=* | --color | --no-color) ;;
          -*) return 1 ;;
          *) positional=1 ;;
        esac
        i=$((i + 1))
      done
      ((has_list == 1 || positional == 0))
      ;;
    worktree) [ "${GIT_ARGS[0]:-}" = list ] ;;
    config)
      # A query only: a --get* or --list read with no option that writes. A write names a
      # key and a value, or one of the write options below.
      local has_read=0
      for a in "${GIT_ARGS[@]}"; do
        case $a in
          --get | --get-all | --get-regexp | --get-urlmatch | --get-color | --get-colorbool | --list | -l) has_read=1 ;;
          --add | --replace-all | --unset | --unset-all | --rename-section | --remove-section | --edit | -e) return 1 ;;
        esac
      done
      ((has_read))
      ;;
    *) return 1 ;;
  esac
}
