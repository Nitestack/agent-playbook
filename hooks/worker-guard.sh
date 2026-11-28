#!/usr/bin/env bash
# PreToolUse guard for implementation workers.
#
# Active when $PLAYBOOK_WORKER_WORKTREE is set, or when the calling thread
# ($PLAYBOOK_THREAD_ID, else $T3CODE_THREAD_ID) is listed in the worker registry
# (${PLAYBOOK_WORKER_REGISTRY:-$HOME/.local/state/agent-playbook/worker-threads.json},
# entry {"worktree": ..., "branch": ...}), or when the session directory ($PWD,
# resolved with realpath) is a registered worktree or lies inside one, or when the
# session's branch (`git -C "$PWD" symbolic-ref --short -q HEAD`) is registered under
# the key "branch:<name>" by `playbook-registry.sh worker add --branch`. A path key
# is the canonical worktree written by `playbook-registry.sh worker add --path`;
# the deepest one wins. Precedence, decided by find_session_entry in guard-lib.sh:
# the environment, then the thread entry, then the path key, then the branch key.
# A branch-bound session's worktree is the toplevel of its session directory, so
# on T3 Code the guard binds the worktree T3 created on that branch. A detached
# HEAD or a directory outside a repository matches no branch key. The first match of
# a branch key records the session's worktree toplevel as a branch-bound path key in
# the same registry, so a detached HEAD in that worktree (a rebase) stays bound. The first match
# by branch or by path also pins the session thread id, so the binding follows the thread
# whatever its shell directory (see README, sticky path binding). A second
# worktree on the same branch is denied with the reason; a registry that cannot be locked
# or written denies the call. A branch-bound worker may not switch, rename or delete its
# branch, because that would unbind it. Otherwise exit 0 before reading stdin. The
# worktree is resolved with realpath; if it does not resolve to a directory every tool
# call is denied (fail closed). A
# session whose directory was removed is denied while any path or branch key is
# registered.
#
# Relative paths count from the directory the tool runs in: the call's
# `workdir`/`cwd` (Codex) or the session `cwd` (Claude Code), else the worktree.
# A `cd` earlier on the same command line moves that directory.
#
# Writes must stay inside the worktree:
#   - Edit, Write, MultiEdit, NotebookEdit and apply_patch: every target path
#     must resolve (symlinks included) inside the worktree.
#   - Bash: `cd` must enter the worktree; file-writing commands (rm rmdir mv cp
#     mkdir touch ln chmod chown install tee truncate dd rsync unlink shred, and
#     sed -i) may only name paths inside it. `env`, `builtin`, `command`, `exec`,
#     `nice`, `nohup` and `timeout` are looked through; `find` with -delete, -exec or -ok must
#     search inside the worktree, and its -exec command is checked the same way;
#     `sh -c`, `bash -c`, `eval` and writes through `xargs` are refused. A leading
#     $PLAYBOOK_WORKER_WORKTREE or ${PLAYBOOK_WORKER_WORKTREE} is expanded; any
#     other variable in a path is refused. Output redirections (other than
#     /dev/null) and substitutions are refused by the strict parser: write files
#     with the edit tools instead.
#   - No GIT_* variable that moves git to another repository, work tree or config
#     (GIT_DIR, GIT_WORK_TREE, GIT_INDEX_FILE, GIT_CONFIG*, ...) and no CDPATH may be set by any form (a prefix, a bare
#     assignment, `env NAME=`, `export`, `declare -x`, `typeset -x`), and `set -a`
#     is refused: git would act on another repository, or `cd` would enter an
#     unchecked directory. Plain `export NAME=value` for other names is allowed.
#   - git: mutating subcommands must name the worktree with `git -C <worktree>`,
#     and every -C directory must resolve inside it. Read-only git runs anywhere.
#   - git worktree (except `list`), git config writes, pushd, popd and `cd -` are refused,
#     and playbook-registry.sh, also when a shell runs it by its basename (`bash
#     <path>/playbook-registry.sh`), may run only `show` and `status`: a worker that
#     moved or unregistered its own worktree would unbind itself.
#   - git push: --all, --mirror and --tags are denied. A push must not reach a
#     protected branch ($PLAYBOOK_PROTECTED_BRANCHES, default "main master
#     develop"), whether named directly, in a refspec, inside --force-with-lease=,
#     through HEAD while the worktree is on one, or by a plain push from one; this
#     holds even for a bound worker. With $PLAYBOOK_WORKER_BRANCH set (or the
#     branch of its registry entry), a push must also name a remote and that branch
#     as its only destination (`push origin <branch>`, `HEAD:<branch>`, or `HEAD`
#     while on it).
#
# Reads are unrestricted. Interpreters (python, node, ...) are not inspected.
# Not a defense against a determined adversary; it stops a well-meaning worker
# from writing outside its worktree or pushing to a shared branch.

set -uo pipefail
here=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")
# shellcheck source=guard-lib.sh
. "$here/guard-lib.sh"

# The environment binds first; then the worker registry entry of this thread; then
# the path-keyed entry of the session directory (a worktree registered before its
# child was launched into it); then the branch key of the session's branch (a
# worktree T3 Code created on a registered branch, whose toplevel is the worktree).
# All lookups happen before stdin is read, so an inactive guard never blocks.
WORKTREE=${PLAYBOOK_WORKER_WORKTREE:-}
ENTRY_BRANCH=""
SESSION_BRANCH=""
if [ -z "$WORKTREE" ]; then
  wreg=${PLAYBOOK_WORKER_REGISTRY:-$HOME/.local/state/agent-playbook/worker-threads.json}
  prc=0
  find_session_entry "$wreg" || prc=$?
  case $prc in
    0) ;;
    1) exit 0 ;;
    3) deny "worker-guard: $SESSION_DENY" ;;
    *)
      # The session directory is gone, so it cannot be matched. Refuse while a
      # worktree or branch is registered; otherwise this session is not ours.
      deny "worker-guard: the session directory was removed and cannot be matched to a registered worktree or branch; refusing all tools"
      ;;
  esac
  WORKTREE=$(jq -r '.worktree // ""' <<<"$ENTRY")
  ENTRY_BRANCH=$(jq -r '.branch // ""' <<<"$ENTRY")
  if [ -n "$SESSION_BRANCH" ]; then
    WORKTREE=$SESSION_TOPLEVEL
    ENTRY_BRANCH=$SESSION_BRANCH
  fi
fi

WT=$(realpath -e -- "$WORKTREE" 2>/dev/null) || WT=""
HOOK_INPUT=$(cat)
if [ -z "$WT" ] || [ ! -d "$WT" ]; then
  deny "worker-guard: the worktree ($WORKTREE) does not resolve to a directory; refusing all tools"
fi
tool=$(jq -r '.tool_name // ""' <<<"$HOOK_INPUT") || deny "worker-guard: unreadable hook input"
BRANCH=${PLAYBOOK_WORKER_BRANCH:-$ENTRY_BRANCH}

# BASE: the directory relative paths count from.
BASE=$(tool_cwd)
[ -n "$BASE" ] || BASE=$WT
BASE=$(realpath -m -- "$BASE")

REASON=""

# expand_wt <word>: print the word with a leading $PLAYBOOK_WORKER_WORKTREE (or
# ${PLAYBOOK_WORKER_WORKTREE}) replaced by the worktree. Return 1 for any other
# variable or substitution, because such a path cannot be verified.
expand_wt() {
  # The quoted `$PLAYBOOK_WORKER_WORKTREE` patterns below are literal text to match.
  # shellcheck disable=SC2016
  local w=$1
  case $w in
    '$PLAYBOOK_WORKER_WORKTREE' | '${PLAYBOOK_WORKER_WORKTREE}') printf '%s' "$WT" ;;
    '$PLAYBOOK_WORKER_WORKTREE/'*) printf '%s' "$WT${w#'$PLAYBOOK_WORKER_WORKTREE'}" ;;
    '${PLAYBOOK_WORKER_WORKTREE}/'*) printf '%s' "$WT${w#'${PLAYBOOK_WORKER_WORKTREE}'}" ;;
    *'$'* | *'`'*) return 1 ;;
    *) printf '%s' "$w" ;;
  esac
}

# resolve_word <word>: the canonical path a word names, from BASE; 1 if unverifiable.
resolve_word() {
  local p
  p=$(expand_wt "$1") || return 1
  [ -n "$p" ] || return 1
  case $p in '~'*) return 1 ;; esac
  canon_path "$p" "$BASE"
}

# inside_wt <word>: true when the path the word names resolves inside the worktree.
inside_wt() {
  local p
  p=$(resolve_word "$1") || return 1
  path_inside "$p" "$WT"
}

# short_ref <ref>: a branch name without refs/heads/ or a remote prefix.
short_ref() {
  local r=${1#+}
  r=${r#refs/heads/}
  r=${r#refs/remotes/origin/}
  r=${r#origin/}
  printf '%s' "$r"
}

# push_allowed: W[0..] is `git ... push`; GIT_ARGS holds the words after `push`.
push_allowed() {
  local a part dir current="" sub dst parts=() pos=() lease=()
  dir=$(expand_wt "${GIT_DIRS[0]:-$WT}") || dir=$WT
  for a in "${GIT_ARGS[@]}"; do
    case $a in
      --all | --mirror | --tags)
        REASON="git push $a is not allowed for workers"
        return 1
        ;;
      --force-with-lease=*) lease+=("${a#--force-with-lease=}") ;;
      -*) ;;
      *) pos+=("$a") ;;
    esac
  done
  current=$(git -C "$dir" symbolic-ref --short -q HEAD 2>/dev/null) || current=""

  # Protected branches are refused first, bound or not, so a worker bound to
  # main cannot push main. HEAD counts as the branch the worktree is on.
  for a in "${lease[@]}" "${pos[@]:1}"; do
    sub=${a#+}
    read -ra parts <<<"${sub//:/ }"
    for part in "${parts[@]}"; do
      if [ "$part" = HEAD ]; then part=$current; fi
      if protected_branch "$(short_ref "$part")"; then
        REASON="git push must not target $(short_ref "$part"); workers push only their own branch"
        return 1
      fi
    done
  done

  if [ -n "$BRANCH" ]; then
    # Bound worker: an explicit remote and exactly its own branch as destination.
    if [ "${#pos[@]}" -lt 2 ]; then
      REASON="name the remote and the branch: git -C \"\$PLAYBOOK_WORKER_WORKTREE\" push origin $BRANCH"
      return 1
    fi
    for a in "${pos[@]:1}"; do
      dst=${a##*:}
      if [ "$dst" = HEAD ]; then dst=$current; fi
      if [ "$(short_ref "$dst")" != "$BRANCH" ]; then
        REASON="workers push only their own branch $BRANCH; refused destination: $a"
        return 1
      fi
    done
    for a in "${lease[@]}"; do
      if [ "$(short_ref "${a%%:*}")" != "$BRANCH" ]; then
        REASON="--force-with-lease must name $BRANCH; refused: $a"
        return 1
      fi
    done
    return 0
  fi

  # Unbound worker: a plain push, or one naming HEAD, pushes the worktree's own branch.
  local push_current=0
  if [ "${#pos[@]}" -le 1 ]; then push_current=1; fi
  for a in "${pos[@]:1}"; do
    [ "$a" = HEAD ] && push_current=1
  done
  if [ "$push_current" = 1 ] && [ -n "$current" ] && protected_branch "$current"; then
    REASON="this worktree is on $current; workers must not push it"
    return 1
  fi
  return 0
}

# git_allowed: W is a git command. Sets REASON and returns 1 when it is denied.
git_allowed() {
  local d a
  git_parse
  if [ -n "$GIT_BAD" ]; then
    REASON=$GIT_BAD
    return 1
  fi
  # A worktree is made, moved, locked, repaired or removed by the coordinator only. A
  # worker that moved its worktree would unbind its path key, so every worktree subcommand
  # is refused except `list`, whatever the directory.
  if [ "$GIT_SUB" = worktree ] && [ "${GIT_ARGS[0]:-}" != list ]; then
    REASON="git worktree ${GIT_ARGS[0]:-} is not allowed for workers; the coordinator creates and removes worktrees"
    return 1
  fi
  if git_is_readonly; then return 0; fi
  # Config writes change the repository that every worktree shares, including the
  # core.hooksPath that the coordinator's git commands would run. Reads stay allowed.
  if [ "$GIT_SUB" = config ]; then
    REASON="git config may not write: a worker must not change the shared repository config (--get and --list are fine)"
    return 1
  fi
  # A branch-bound session is found by its branch. Moving off that branch would drop
  # the session out of the guard, so such a worker may not switch or rename branches.
  if [ -n "$SESSION_BRANCH" ]; then
    case $GIT_SUB in
      checkout | switch | symbolic-ref | update-ref)
        REASON="this worker is bound to branch $SESSION_BRANCH; git $GIT_SUB could leave it. Keep the branch (git restore changes files)"
        return 1
        ;;
      branch)
        for a in "${GIT_ARGS[@]}"; do
          case $a in
            -m | -M | -c | -C | -d | -D | -f | --move | --copy | --delete | --force | --move=* | --copy=*)
              REASON="this worker is bound to branch $SESSION_BRANCH; git branch $a would rename or delete it"
              return 1
              ;;
          esac
        done
        ;;
    esac
  fi
  if [ "${#GIT_DIRS[@]}" -eq 0 ]; then
    REASON="mutating git must name the worktree: git -C \"\$PLAYBOOK_WORKER_WORKTREE\" $GIT_SUB ..."
    return 1
  fi
  for d in "${GIT_DIRS[@]}"; do
    if ! inside_wt "$d"; then
      REASON="git $GIT_SUB targets a directory outside the worktree: $d"
      return 1
    fi
  done
  if [ "$GIT_SUB" = push ]; then push_allowed || return 1; fi
  return 0
}

# check_targets <cmd> <word>...: every non-option word must be inside the worktree.
check_targets() {
  local cmd=$1 a
  shift
  for a in "$@"; do
    case $a in
      -*) continue ;;
      of=*) a=${a#of=} ;;
    esac
    if ! inside_wt "$a"; then
      REASON="$cmd may only write inside the worktree; cannot verify or outside: $a"
      return 1
    fi
  done
}

# sed_allowed: W is a sed command. Only in-place edits write; their file
# operands (not the script) must be inside the worktree.
sed_allowed() {
  local i=1 n=${#W[@]} a inplace=0 script_given=0 files=()
  while ((i < n)); do
    a=${W[i]}
    case $a in
      --in-place | --in-place=*) inplace=1 ;;
      -e | --expression | -f | --file | -l | --line-length)
        [[ $a == -e || $a == --expression || $a == -f || $a == --file ]] && script_given=1
        i=$((i + 1))
        ;;
      --expression=* | --file=*) script_given=1 ;;
      --*) ;;
      -?*)
        # A short option cluster such as -i, -ni, -Ei or -i.bak. Letters after
        # `e`, `f` or `l` are that option's value; `i` takes the rest as a suffix.
        local k ch
        for ((k = 1; k < ${#a}; k++)); do
          ch=${a:k:1}
          case $ch in
            i)
              inplace=1
              break
              ;;
            e | f)
              script_given=1
              [ $((k + 1)) -lt ${#a} ] || i=$((i + 1))
              break
              ;;
            l)
              [ $((k + 1)) -lt ${#a} ] || i=$((i + 1))
              break
              ;;
          esac
        done
        ;;
      *)
        if ((script_given)); then files+=("$a"); else script_given=1; fi
        ;;
    esac
    i=$((i + 1))
  done
  ((inplace)) || return 0
  check_targets sed "${files[@]}"
}

# find_allowed: W is a find command. Actions that write must search inside the worktree.
find_allowed() {
  local i=1 n=${#W[@]} a writes=0 starts=() sub=() saved=()
  while ((i < n)) && [[ ${W[i]} != -* && ${W[i]} != '(' && ${W[i]} != '!' ]]; do
    starts+=("${W[i]}")
    i=$((i + 1))
  done
  [ "${#starts[@]}" -gt 0 ] || starts=(.)
  while ((i < n)); do
    a=${W[i]}
    case $a in
      -delete | -fprint | -fprint0 | -fprintf | -fls) writes=1 ;;
      -exec | -execdir | -ok | -okdir)
        writes=1
        sub=()
        i=$((i + 1))
        while ((i < n)) && [ "${W[i]}" != ';' ] && [ "${W[i]}" != '+' ]; do
          if [ "${W[i]}" = '{}' ]; then sub+=("$WT"); else sub+=("${W[i]}"); fi
          i=$((i + 1))
        done
        if [ "${#sub[@]}" -gt 0 ]; then
          saved=("${W[@]}")
          W=("${sub[@]}")
          segment_allowed || return 1
          W=("${saved[@]}")
        fi
        ;;
    esac
    i=$((i + 1))
  done
  ((writes)) || return 0
  for a in "${starts[@]}"; do
    if ! inside_wt "$a"; then
      REASON="find with -delete, -exec or -ok must search inside the worktree; refused: $a"
      return 1
    fi
  done
}

# forbidden_var <name>: true for a variable a worker may not set. These GIT_* variables
# move git to another repository, work tree, index, object store or config, and CDPATH
# changes where `cd` lands; the guard follows neither once they are set. Other GIT_*
# variables (GIT_EDITOR, GIT_PAGER, GIT_TERMINAL_PROMPT, GIT_AUTHOR_*, ...) stay allowed.
forbidden_var() {
  case $1 in
    GIT_DIR | GIT_WORK_TREE | GIT_INDEX_FILE | GIT_COMMON_DIR | GIT_OBJECT_DIRECTORY | \
      GIT_ALTERNATE_OBJECT_DIRECTORIES | GIT_NAMESPACE | GIT_CEILING_DIRECTORIES | \
      GIT_DISCOVERY_ACROSS_FILESYSTEM | GIT_CONFIG* | CDPATH) return 0 ;;
    *) return 1 ;;
  esac
}

# is_registry_tool <word>: true when the word names the registry script, by its basename.
is_registry_tool() {
  case ${1##*/} in
    playbook-registry | playbook-registry.sh) return 0 ;;
    *) return 1 ;;
  esac
}

# unwrap: drop wrappers that run the next command (env, command, builtin, exec, nice,
# nohup, timeout) from the front of W. An env operand or a builtin's assignment that names a
# forbidden variable is refused here.
unwrap() {
  local cmd
  while ((${#W[@]} > 0)); do
    cmd=${W[0]##*/}
    case $cmd in
      env)
        W=("${W[@]:1}")
        while ((${#W[@]} > 0)) && [[ ${W[0]} == -* || ${W[0]} == *=* ]]; do
          case ${W[0]} in
            -u | --unset | -C | --chdir | -S | --split-string)
              REASON="env ${W[0]} cannot be analyzed"
              return 1
              ;;
            *=*)
              if forbidden_var "${W[0]%%=*}"; then
                REASON="env would set ${W[0]%%=*}; a worker may not set GIT_* variables that move git to another repository, work tree or config, or CDPATH"
                return 1
              fi
              ;;
          esac
          W=("${W[@]:1}")
        done
        ;;
      builtin)
        W=("${W[@]:1}")
        ;;
      exec)
        # exec -a <name> takes a value; -c and -l take none.
        W=("${W[@]:1}")
        while ((${#W[@]} > 0)) && [[ ${W[0]} == -* ]]; do
          if [ "${W[0]}" = -a ]; then W=("${W[@]:1}"); fi
          W=("${W[@]:1}")
        done
        ;;
      command | nohup)
        W=("${W[@]:1}")
        while ((${#W[@]} > 0)) && [[ ${W[0]} == -* ]]; do W=("${W[@]:1}"); done
        ;;
      nice)
        W=("${W[@]:1}")
        while ((${#W[@]} > 0)) && [[ ${W[0]} == -* ]]; do
          [ "${W[0]}" = -n ] && W=("${W[@]:1}")
          W=("${W[@]:1}")
        done
        ;;
      timeout)
        W=("${W[@]:1}")
        while ((${#W[@]} > 0)) && [[ ${W[0]} == -* ]]; do
          case ${W[0]} in -s | --signal | -k | --kill-after) W=("${W[@]:1}") ;; esac
          W=("${W[@]:1}")
        done
        W=("${W[@]:1}") # the duration
        ;;
      *) return 0 ;;
    esac
  done
}

# registry_call_allowed: W is a playbook-registry command, with W[0] the script. A worker may
# read the guard registries and never change them: a worker that removed its own entry would
# unguard itself. Sets REASON and returns 1 when denied.
registry_call_allowed() {
  case ${W[1]:-} in
    show | status) return 0 ;;
    *)
      REASON="a worker may not change the guard registries (playbook-registry ${W[1]:-?}); only show and status"
      return 1
      ;;
  esac
}

# segment_allowed: W is one simple command. Sets REASON and returns 1 when denied.
segment_allowed() {
  local cmd a dir i name
  unwrap || return 1
  ((${#W[@]} > 0)) || return 0
  while [[ ${W[0]} =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; do
    name=${W[0]%%=*}
    if forbidden_var "$name"; then
      REASON="a worker may not set $name: it changes which repository, work tree or config git uses, or where cd lands, and the guard cannot follow that (for a non-interactive editor use EDITOR=true or GIT_EDITOR=true)"
      return 1
    fi
    W=("${W[@]:1}")
    ((${#W[@]} > 0)) || return 0
    unwrap || return 1
  done
  cmd=${W[0]##*/}
  case $cmd in
    git) git_allowed ;;
    cd)
      # `cd -` returns to the previous directory, which the guard did not check.
      if [ "${#W[@]}" -ne 2 ] || [ "${W[1]}" = - ] || ! inside_wt "${W[1]}"; then
        REASON="cd must enter a directory inside the worktree (cd - is not checked)"
        return 1
      fi
      dir=$(resolve_word "${W[1]}") && BASE=$dir
      ;;
    pushd | popd)
      # The session binding follows the shell's directory. These move it to a directory the
      # guard does not check, so a worker uses cd inside the worktree, or git -C.
      REASON="$cmd moves the shell directory without a check; use cd inside the worktree or git -C"
      return 1
      ;;
    export | declare | typeset)
      # export, and declare or typeset with -x, mark a variable for every child process.
      # Naming a forbidden variable, or one whose name is not known up front, is refused.
      local exporting=0
      [ "$cmd" = export ] && exporting=1
      for a in "${W[@]:1}"; do
        case $a in -*x*) exporting=1 ;; esac
      done
      for a in "${W[@]:1}"; do
        case $a in -*) continue ;; esac
        name=${a%%=*}
        if ((exporting)) && { forbidden_var "$name" || [[ $name == *\$* ]]; }; then
          REASON="$cmd would export $name; a worker may not export GIT_* variables that move git to another repository, work tree or config, or CDPATH"
          return 1
        fi
      done
      ;;
    set)
      # set -a (allexport) exports every later assignment, GIT_* included.
      for a in "${W[@]:1}"; do
        case $a in
          -a | -?*a* | allexport)
            REASON="set -a (allexport) would export every later assignment, GIT_* included; a worker may not use it"
            return 1
            ;;
        esac
      done
      ;;
    playbook-registry | playbook-registry.sh) registry_call_allowed ;;
    sh | bash | zsh | dash | ksh | eval | . | source)
      for a in "${W[@]:1}"; do
        if [[ $cmd == eval || $a == -*c* ]]; then
          REASON="$cmd runs a command line the guard cannot check; run the command directly"
          return 1
        fi
      done
      # A shell that runs the registry script, by its basename, is the registry call.
      for ((i = 1; i < ${#W[@]}; i++)); do
        if is_registry_tool "${W[i]}"; then
          W=("${W[@]:i}")
          registry_call_allowed
          return
        fi
      done
      ;;
    xargs)
      for a in "${W[@]:1}"; do
        case ${a##*/} in
          rm | rmdir | mv | cp | mkdir | touch | ln | chmod | chown | install | tee | truncate | dd | \
            rsync | unlink | shred | sed | sh | bash | git)
            REASON="xargs $a takes its paths from input the guard cannot check"
            return 1
            ;;
        esac
      done
      ;;
    find) find_allowed ;;
    sed) sed_allowed ;;
    rm | rmdir | mv | cp | mkdir | touch | ln | chmod | chown | install | tee | truncate | dd | rsync | unlink | shred)
      check_targets "$cmd" "${W[@]:1}"
      ;;
  esac
}

# check_bash: validate every simple command of a shell line.
check_bash() {
  local cmdline element
  cmdline=$(tool_command)
  if ! parse_command "$cmdline"; then
    deny "worker-guard: cannot verify the command ($PARSE_ERR). Workers write with the edit tools; keep Bash to simple commands inside the worktree."
  fi
  for element in "${CMDS[@]}"; do
    split_cmd "$element"
    REASON=""
    if ! segment_allowed; then
      deny "worker-guard: ${W[*]:0:4}: $REASON"
    fi
  done
}

# check_path <path>: deny unless the path is inside the worktree.
check_path() {
  if [ -z "$1" ]; then
    deny "worker-guard: $tool call names no path; cannot verify it stays inside the worktree"
  fi
  if ! inside_wt "$1"; then
    deny "worker-guard: $tool may only write inside the worktree ($WT); refused: $1"
  fi
}

case $tool in
  Edit | Write | MultiEdit | NotebookEdit)
    p=$(jq -r '.tool_input.file_path // .tool_input.notebook_path // .tool_input.path // ""' <<<"$HOOK_INPUT")
    check_path "$p"
    exit 0
    ;;
  apply_patch)
    patch=$(jq -r '(.tool_input.input // .tool_input.command // .tool_input.patch // "") | if type == "array" then join("\n") else . end' <<<"$HOOK_INPUT")
    patch_files=$(sed -n -e 's/^\*\*\* \(Add\|Update\|Delete\) File: //p' -e 's/^\*\*\* Move to: //p' <<<"$patch")
    if [ -z "$patch_files" ]; then
      deny "worker-guard: apply_patch names no file; cannot verify it stays inside the worktree"
    fi
    while IFS= read -r p; do check_path "$p"; done <<<"$patch_files"
    exit 0
    ;;
  Bash | shell | local_shell | exec_command | unified_exec)
    check_bash
    exit 0
    ;;
  *) exit 0 ;;
esac
