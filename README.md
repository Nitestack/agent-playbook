# agent-playbook

A portable kit for agent-driven development: workflow skills, repo bootstrap templates, `PreToolUse` guard hooks, and an architecture archive. It is plain files. Nix is optional.

## Overview page

A visual overview of the whole repository (structure, tiers, the shift workflow, every skill, guard hooks with an interactive simulator, setup, the R1 to R15 archive and how to adopt it) is published at <https://nitestack.github.io/agent-playbook/>; the source is [`site/index.html`](site/index.html), which also opens straight from a checkout. It uses Google Fonts (Fraunces, Plus Jakarta Sans, JetBrains Mono, with system fallbacks) and zero external scripts or tracking, and its file links point to this repository on GitHub.

## What is inside

| Path | Contents |
|---|---|
| `skills/` | Ten workflow skills, each a single `SKILL.md`. `bootstrap-repo` also ships templates in `references/`. |
| `hooks/` | Bash guards for coordinator, worker and reviewer roles, a shared library, and `playbook-registry.sh`, which writes the guard registries. |
| `hooks/tests/test-hooks.sh` | The guard test suite. Run it with `bash hooks/tests/test-hooks.sh`. |
| `docs/universal-blueprint.md` | The living architecture: tiers, orchestration, guards, publishing. |
| `docs/archive/` | Frozen reference material: the full v15 spec, the decision log and the research evidence. Grep it; do not read it in full. |
| `site/` | The overview page. |

## Tiers

Adopt the tiers in order, and move up only when the trigger is real.

- **Tier 0 (solo or quick repo):** a short `AGENTS.md` with verifiable commands, a `CLAUDE.md` that points to it, and repo-scoped stack skills.
- **Tier 1 (active product repo):** Tier 0, plus a shift-based orchestrator, the role guards, `blind-review`, and `browser-verify` for UI repos.
- **Tier 2 (multi-host publishing):** Tier 1, plus brokered publishing where workers hold no push credentials, an owner gate for policy paths, and per-host admission control.

Details: [`docs/universal-blueprint.md`](docs/universal-blueprint.md).

## Requirements

The skills and templates are Markdown and need nothing. The guard hooks need **bash 4 or newer**, **jq**, **git** and **GNU coreutils** (`realpath -e` and `-m`). On macOS, install bash and coreutils first (for example `brew install bash coreutils jq`) and put the GNU tools first on `PATH`; with the BSD `realpath` the worker and reviewer guards deny every call.

## Install with Nix

Add the playbook as a non-flake input and pass it to your Home Manager configuration (for example with `extraSpecialArgs = { inherit agent-playbook; };`):

```nix
{
  inputs.agent-playbook = {
    url = "github:Nitestack/agent-playbook";
    flake = false;
  };
}
```

Then link every skill into the agent's skill directory from a Home Manager module:

```nix
{ lib, agent-playbook, ... }:
let
  skills = lib.filterAttrs (_: type: type == "directory") (builtins.readDir "${agent-playbook}/skills");
in
{
  home.file = lib.mapAttrs' (name: _:
    lib.nameValuePair ".claude/skills/${name}" { source = "${agent-playbook}/skills/${name}"; }
  ) skills;
}
```

Use `.codex/skills/` or `.agents/skills/` for other agents. CI keeps `skills/` Markdown-only, so linking whole skill directories deploys no scripts. Apply the same `.md`-only rule to third-party skill packs. In the hook configuration below, use `${agent-playbook}/hooks/<guard>.sh` as the command path.

**Local development loop.** Test a local checkout without pushing:

```bash
nix flake check --override-input agent-playbook git+file:///path/to/agent-playbook
```

## Install without Nix

Symlink the skills you want into your agent's skill directory. The loop creates the directory and replaces only the links that point into this checkout, so a rerun refreshes its own links. It skips and reports everything else: a real file or directory with the name, and a link (dangling or not) that points anywhere outside this checkout.

```bash
src_root=$(readlink -f /path/to/agent-playbook)
dest=~/.claude/skills
mkdir -p "$dest"
for s in "$src_root"/skills/*/; do
  s=${s%/}
  name=$(basename "$s")
  link=$dest/$name
  if [ -L "$link" ]; then
    owner=$(readlink -f "$link")
    case $owner in
      "$src_root"/*) ln -sfn "$s" "$link" ;;
      *) echo "skip $name: $link is a link to $owner, not to this checkout" ;;
    esac
  elif [ -e "$link" ]; then
    echo "skip $name: $link exists and is not a link"
  else
    ln -s "$s" "$link"
  fi
done
```

Other agents read their own skill directories; for example, `~/.codex/skills/` or `~/.agents/skills/`.

## Guard hooks

The three guards are `PreToolUse` hooks. Each one does nothing until it is activated for a thread, so you can register all three globally.

**Register them.** In Claude Code, add them to `~/.claude/settings.json`:

```json
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "*",
        "hooks": [
          { "type": "command", "command": "/path/to/agent-playbook/hooks/coordinator-guard.sh" },
          { "type": "command", "command": "/path/to/agent-playbook/hooks/worker-guard.sh" },
          { "type": "command", "command": "/path/to/agent-playbook/hooks/reviewer-guard.sh" }
        ]
      }
    ]
  }
}
```

In Codex, register the same three commands in `~/.codex/hooks.json`. Codex passes shell calls as `exec_command` with a `cmd` and a `workdir`; the guards read both.

```json
{
  "hooks": {
    "PreToolUse": [
      {
        "hooks": [
          { "type": "command", "command": "/path/to/agent-playbook/hooks/coordinator-guard.sh" },
          { "type": "command", "command": "/path/to/agent-playbook/hooks/worker-guard.sh" },
          { "type": "command", "command": "/path/to/agent-playbook/hooks/reviewer-guard.sh" }
        ]
      }
    ]
  }
}
```

**Activate them.** A guard acts only when its condition holds:

| Guard | Active when | Configuration |
|---|---|---|
| `coordinator-guard.sh` | the thread id is listed in the coordinator registry | registry path: `PLAYBOOK_COORDINATOR_REGISTRY`, default `~/.local/state/agent-playbook/coordinator-threads.json`; worktrees root for `git worktree add`: `PLAYBOOK_WORKTREES_ROOT`, default `~/.local/state/agent-playbook/worktrees`; the base branch of a worker worktree: `PLAYBOOK_DEFAULT_BRANCH`, default `main` |
| `worker-guard.sh` | `PLAYBOOK_WORKER_WORKTREE` is set in the worker's environment; or the thread id is listed in the worker registry; or the session directory is a worktree registered with `worker add --path`, or lies inside one; or the session's branch is registered with `worker add --branch` | `PLAYBOOK_WORKER_BRANCH` (the one branch it may push), `PLAYBOOK_PROTECTED_BRANCHES` (default `main master develop`); worker registry path: `PLAYBOOK_WORKER_REGISTRY`, default `~/.local/state/agent-playbook/worker-threads.json` |
| `reviewer-guard.sh` | the thread id is listed in the review registry with a `snapshot_root`; or the session directory is a snapshot root registered with `review snapshot --path`, or a review worktree registered with `review snapshot --worktree` (or lies inside one); or the session's branch is registered with `review snapshot --branch` | registry path: `PLAYBOOK_REVIEW_REGISTRY`, default `~/.local/state/agent-playbook/review-threads.json` |

The thread id is `PLAYBOOK_THREAD_ID`, or `T3CODE_THREAD_ID`, which T3 Code sets for every thread it runs. Outside T3 Code, start each guarded agent with its own `PLAYBOOK_THREAD_ID`. Without a thread id, the coordinator and reviewer guards stay inactive.

**Precedence.** The worker and reviewer guards bind a session by the first of these that matches: the environment (`PLAYBOOK_WORKER_WORKTREE`), the entry of its thread id, the deepest path key that holds its session directory, then the branch key of its session directory's branch. A branch match records the worktree as a path key (see below), so later lookups find it at the path step. Every lookup happens before stdin is read, so an unmatched session exits 0 at once.

**Path registrations bind a child before its thread exists.** A thread id is known only after the launch, but a guard must be active before the child's first tool call. So the coordinator registers the child's directory first and launches the child into it. The worker and reviewer guards resolve the session directory (`$PWD`, which the harness sets to the session's working directory; a `cd` inside a Bash call does not move it) with `realpath`, and match the deepest registered directory that contains it. A registered path with no matching thread is guarded from its first call. Symlinks, trailing slashes and nested directories resolve to the canonical path. A session whose directory was removed is refused while any path is registered, because it cannot be matched. The thread id and environment lookups still take precedence over the directory match. A review worktree is registered by its root, which is the directory T3 launches the reviewer into. The reviewer guard then confines the reviewer to the snapshot subdirectory inside it, so the worktree's `.git` link and checkout stay unreadable.

**Branch registrations bind a T3 Code child by its branch.** On T3 Code the worktree does not exist before the launch: T3 creates it at launch, on the branch the launch names. The branch does exist before the launch, so the coordinator registers it first with `worker add --branch <branch>` (or `review snapshot --branch`), then launches the child with `workspaceStrategy: {type: "worktree", branch: <branch>, ...}`. The worker and reviewer guards read the branch of the session directory with `git -C "$PWD" symbolic-ref --short -q HEAD` and match the `branch:<branch>` key. The worker's write boundary is the toplevel of that worktree, which is the worktree T3 created. A detached HEAD, or a directory outside any repository, matches no branch key. A worker bound by branch may not `checkout`, `switch`, `symbolic-ref`, `update-ref`, `worktree`, or rename or delete a branch, because any of those could leave the branch and the guard with it.

**Sticky path binding.** The first branch match also records the worktree toplevel of the session as a path key in the same registry, in one locked write, and the entry is marked `branch_bound`. From then on the session matches that path key first, so a detached HEAD in the same worktree (a `rebase` or `checkout --detach`) stays guarded. `worker remove --branch` and `review remove --branch` remove the path key with the branch key. The first match also pins the session's thread id (a key `pinned_to` the path key), whether it matched by branch or by path, so the thread stays bound wherever its shell's directory is; `worker remove --path` drops a path key's pins with it. Two rules guard the path key. A second worktree on the same branch is refused with a deny reason and gets no binding, and an existing path key is never overwritten. If the registry cannot be locked or written, the call is denied (fail closed), and nothing is written. A registry lock that stays held by a live writer for about three seconds also denies. A lock whose owner process is dead, or whose pid was reused by another process, is broken automatically, so a crashed writer never leaves the guards blocked. A lock held by a live owner is never broken, however old it is: a writer that hangs blocks registry writes until it exits, and the operator ends it. A stale lock is removed under a second lock, `<lock>.break`, and only while its owner text is still the one the waiter judged; no lock is ever renamed. A `<lock>.break` whose owner is dead, whose pid was reused, or which has no owner and is older than 30 seconds is never removed automatically: the waiter refuses at once and prints `abandoned break-lock <path>; operator: verify no live owner, then remove it`. While an abandoned break-lock exists, only the writes that must break a stale primary lock are refused; a write that takes a free lock still runs. The operator removes that break-lock by hand. Limit: `kill -0` sees only this PID namespace, so a live owner in another namespace (a container) looks dead and its lock is broken at once; no age rule guards that case. The 30-second age rule applies only to a lock or break-lock with no readable owner. A coordinator is never bound or pinned: a thread id with an entry in the coordinator registry matches no worker binding, so a coordinator standing in a worker worktree is not that worker, and a pin written before this rule is inert. A worker relaunched on its branch in a different worktree is refused while the branch stays registered with the first one's path key, so unregister the branch (`worker remove --branch`) before the relaunch. If the old binding cannot be removed, the refusal's reason says to use a new branch name for the new worktree instead.

The premise was checked on Claude Code 2.1.329: a PreToolUse hook's `$PWD` and the `cwd` field of its input were both the session directory, and a `cd` inside a Bash call left the hook's `$PWD` unchanged. Codex documents that hook commands run "with the session `cwd` as their working directory" (its hooks documentation, `developers.openai.com/codex/hooks`). The Codex side was not run locally.

**Write the registries with `playbook-registry.sh`**, never by hand. Writes take the registry lock and replace the file atomically. A guarded coordinator may run these commands, except removing its own entry. A worker may run only `show` and `status`, and a session that a worker or review entry binds cannot write the registries at all. A removal (`worker remove`, `review remove`) is also refused when its target is the caller's own worktree or branch, even for a caller that no binding matches: the target is resolved through git (its toplevel, or the caller's branch), and the caller's directory and `PLAYBOOK_WORKER_WORKTREE` are checked.

| Command | What it does |
|---|---|
| `coordinator add <thread-id> <slice> [--marker <handoff-marker>]` | Registers a coordinator for one shift. `slice` is the milestone of the shift, and the startup passes it: the record checks read it, and `coordinator pin` must agree with it. An active enrollment is refused when another active or draining coordinator owns that slice. A thread that starts `/orchestrate` runs this on itself as its first startup step, so the operator runs it by hand only for a thread that does not run `/orchestrate`. It is a no-op for an entry that already exists. While a shift is draining, only a thread that passes its `--marker` is bound to it, as the `candidate` (dispatch disabled). Only one candidate may be bound, and the slice must match. Without the marker, a thread for another slice enrolls as an active coordinator, and a thread for the draining slice is refused, since it might be the successor. |
| `coordinator remove <thread-id>` | Removes a coordinator entry. Refused while the entry has a pending candidate, so the candidate is never stranded: run `abort`, or let the candidate `takeover`, first. Removing a candidate also clears its predecessor's candidate pointer, so the predecessor can bind another successor. Several active coordinators without a slice are allowed on purpose: ownership is keyed by slice only, so give a slice to make an owner unique. |
| `status [thread-id]` | Prints the coordinator state, age, cancel count and `ROTATE_DUE` of one thread (defaults to the calling thread). |
| `renew` | Bumps the registry's generation for the calling active coordinator and keeps its `started_at`, the shift start. The shift protocol does not call it: in-place renewal is recorded in the shift record alone, so this command is an informational bump only. |
| `coordinator retire <own-thread-id> [--keep-task <task-id>]... --confirm-no-children --confirm-no-publishes` | Ends the calling coordinator's shift at slice completion, so no one unregisters it by hand. Refused unless the thread is active and its own, and while any worker or review entry is registered on the host. The two flags attest that the host's task listing and the publish records show nothing open, since the registry sees neither subagents nor publishes. Each `--keep-task` names a scheduled task the teardown must never delete (the ids of the held lines of the final shift record); they are stored as `kept_tasks`. The entry stays as `retired`, with `retired_by: "retire"`, which the guard keeps inert. |
| `drain <handoff-marker> [--cancelled]` | Marks the caller as draining, which freezes new dispatches, and stores the marker that lets its successor through. `--cancelled` records that the rotation had to cancel children; such a rotation counts toward the limit of two forced rotations. |
| `bind-candidate <candidate-thread-id>` | Binds an existing thread as the `candidate` of a draining shift, with dispatch disabled, so it can recover and attach its watches before it takes over. A successor launched with the Handoff Packet does not need it: its own `coordinator add` binds it. |
| `takeover <predecessor-thread-id> <handoff-marker>` | Atomically makes the candidate the coordinator and sets the predecessor to `state: "retired"`, with `successor` and `retired_by: "takeover"`. The predecessor's entry stays in place, so its guard keeps running. |
| `abort <handoff-marker>` | Ends a handoff that failed before `takeover`. The predecessor keeps the shift and the bound candidate is retired, with `retired_by: "abort"`. |
| `review snapshot --worktree [--pr <host>/<owner>/<repo>#<number> --for <coordinator-thread-id>] [--with-base] [--fetch <remote> <ref>] <repo> <base-oid> <head-oid>` | Makes a detached review worktree at the exact head under `PLAYBOOK_WORKTREES_ROOT`, exports a read-only snapshot into its `.playbook-review/` subdirectory, and registers the worktree root. Prints the worktree root, then the snapshot root. Launch the reviewer into the worktree root: T3 accepts it because it is a git worktree, and the reviewer is confined to the snapshot. Run it before the launch. |
| `review snapshot --worktree-dir <dir> [--pr <host>/<owner>/<repo>#<number> --for <coordinator-thread-id>] [--with-base] [--fetch <remote> <ref>] <repo> <base-oid> <head-oid>` | The same, for a review worktree that a coordinator created with `git -c core.hooksPath=/dev/null worktree add --detach <path> <oid>`. It must lie under the worktrees root and be a clean, detached worktree of `<repo>` at the head. |
| `review snapshot --branch <review/...> [--pr <host>/<owner>/<repo>#<number> --for <coordinator-thread-id>] [--with-base] [--fetch <remote> <ref>] <repo> <base-oid> <head-oid>` | The T3 Code form. Exports the exact head to a read-only snapshot in a temporary directory and registers it under `branch:<review branch>`, before the launch. The branch must start with `review/` and must not be protected. The reviewer is launched with `workspaceStrategy: {type: "worktree", branch: <review branch>, baseRef: "origin/<default>", startFromOrigin: true}`: its checkout is only a launch directory, and the guard confines Read, Grep and Glob to the snapshot. |
| `review snapshot --path [--pr <host>/<owner>/<repo>#<number> --for <coordinator-thread-id>] [--with-base] [--fetch <remote> <ref>] <repo> <base-oid> <head-oid>` | The CLI-only form. Exports the exact head to a read-only snapshot root in a temporary directory, prints its path and registers the root. The reviewer is guarded by its directory, so it can be launched into the root before it has a thread id. T3 cannot launch into it, because it is not a git worktree. |
| `review snapshot [--pr <host>/<owner>/<repo>#<number> --for <coordinator-thread-id>] [--with-base] [--fetch <remote> <ref>] <thread-id> <repo> <base-oid> <head-oid>` | Same, but registers the snapshot under a thread id (or a label, as for a Codex reviewer, which must not be guarded by path). `--with-base` builds the package as a single root that also includes the base. `--fetch` fetches the ref from the remote before exporting; it is opt-in. |
| `review add <thread-id> <snapshot-root> [--pr <host>/<owner>/<repo>#<number> --for <coordinator-thread-id>]` | Registers a reviewer thread for a snapshot root you prepared yourself. With `--pr` the entry names the PR, the coordinator given by `--for`, and the tuple the snapshot was built for (its `.playbook-snapshot` base and head). That authorizes that coordinator's verdicts on exactly that PR and tuple (`record verdict-comment`). `--pr` is registered only by a thread that is not a registered coordinator, and never by a coordinator itself: a coordinator that registered its own review would authorize its own verdict, so the registry and the coordinator guard both refuse it. The operator registers PR reviews. `--for` without `--pr`, or `--pr` without `--for`, is refused. |
| `review remove --path <snapshot-root or review worktree root>` \| `review remove <thread-id>` | Unregisters a reviewer and deletes the snapshot if `review snapshot` created it. For a review worktree it also removes the worktree, when it lies under the worktrees root. Use it after the reviewer has finished, because the reviewer is unguarded from then on, and after its verdict is posted and read back: `record verdict-comment` refuses a PR whose review entry is gone. |
| `review remove --branch <review branch>` | The T3 Code teardown. Unregisters the branch, deletes its snapshot, removes the worktree T3 Code made on that branch, and deletes the branch when it has no commit beyond `origin/<default>`. A branch with commits is kept and named on stderr. A dirty or locked worktree stops the teardown with exit 1, before anything is unregistered or deleted. |
| `review remove --branch <review branch> --keep-branch` | The same teardown without the branch deletion: it unregisters, deletes the snapshot and removes the clean worktree, and never runs `branch -D`. `safe-cleanup` uses it, then deletes the branch with `git branch -d` under its own rule. |
| `worker add --branch <branch>` | The T3 Code form. Registers a branch before the worker is launched on it with `workspaceStrategy: {type: "worktree", branch: <branch>}`, so the worker is guarded from its first call. Refuses a protected or the default branch, and a branch that is already registered, or named by another worker entry. |
| `worker add --path <worktree> [branch]` | Registers a worktree by its canonical path, before the worker is launched into it. The worker is then guarded from its first call. The path must exist and must not be the file-system root, the home directory, or a directory that contains the calling shell. |
| `worker add <thread-id> <worktree> [branch]` | Registers a worker for an existing thread (the registry fallback). A thread id must not start with `/`. |
| `worker remove --branch <branch>` \| `worker remove --path <worktree>` \| `worker remove <thread-id>` | Unregisters a worker. Run it after the worker has finished, because the worker is unguarded from then on. |
| `record shift-comment\|verdict-comment <host>/<owner>/<repo>#<number>` | Posts the calling coordinator's own record through `gh`, with the body on stdin: a `Shift record \|` comment on the shift issue (`shift-comment`, while active or draining) or a `Verdict:` comment on a PR (`verdict-comment`, while active, on every host). The entry must be pinned first (`coordinator pin`), and the target must match the pins. A verdict needs a review entry that a non-coordinator thread registered with `--pr` and `--for` naming this coordinator, for the PR and for the verdict's exact Tuple (base and head): no PR label is read, and a verdict on another head or base is refused. The body is checked before the post: a shift record by the `orchestrate` validation rules for this caller and the entry's slice, ending with `End of shift record`, and a verdict whose Tuple names this PR (a BLOCKED verdict may name no snapshot). The check, the state and the post run under the coordinators lock, which takeover, drain, retire and pin also take. A verdict also takes the reviews lock, second (the order is always coordinators, then reviews), and holds it across the entry check and the post, so `review remove` waits for the post or is refused and cannot delete the entry in between. Refuses any other prefix, target, state or invalid body. A body over 65536 bytes is refused. No file is written. |
| `coordinator pin <thread-id> <slice> <host>/<owner>/<repo>#<shift-issue>` | Operator only, from the operator's shell with no thread id: the coordinator's guard refuses it, and the command refuses any caller that has a thread id. Sets the record target of a live entry, once: the host, the repo and the shift issue that `record` may post to. An entry enrolled without a slice takes the slice given here, unless another active or draining entry owns it; an entry with a slice must match it. The same pin again is a no-op, and a different host, repo or issue is refused. An unpinned entry refuses every record, so nothing is posted to a target nobody chose. A legacy pin, written before hosts were recorded, has a repo and an issue but no host: it refuses every record, on every host, until the operator confirms its host once with this same command. The confirmation keeps the repo and the issue, and a second confirmation with another host is refused. |
| `show coordinator\|review\|worker` | Prints one registry as JSON. |

The registries are JSON objects whose keys are thread ids, for path registrations absolute canonical directories, and for branch registrations `branch:<name>`: `{"<thread-id>": {"draining": false}}` for coordinators, `{"<thread-id>": {"snapshot_root": "/abs/path"}}` for reviewers, `{"branch:feature/x": {"branch": "feature/x"}}` for a worker launched on a branch, `{"branch:review/1-abc": {"snapshot_root": "/tmp/playbook-review.X", "package_id": "playbook-review.X", "branch": "review/1-abc", "common_dir": "/abs/repo/.git"}}` for a reviewer launched on a branch, `{"/abs/worktree": {"worktree": "/abs/worktree", "branch": "feature/x"}}` for a worker registered by path, and `{"/abs/review-worktree": {"snapshot_root": "/abs/review-worktree/.playbook-review", "worktree": "/abs/review-worktree", "common_dir": "/abs/repo/.git"}}` for a review worktree. A thread id never starts with `/`, so the two cannot collide. A coordinator entry also carries a `state`: `candidate` while a successor waits for takeover, and `retired` for a predecessor after takeover. A retired entry is kept on purpose, so its guard still applies.

**Registries are host- and account-local.** Each machine and OS account keeps its own files under `~/.local/state/agent-playbook/`, or at the paths the `PLAYBOOK_*_REGISTRY` variables name. In v1, shift rotation stays on one coordinator host, which is the authority for the shift. Do not share a registry between hosts or accounts.

**Workers** get their guard from one of four sources, in this order: `PLAYBOOK_WORKER_WORKTREE=<worktree>` in the environment (recommended with `PLAYBOOK_WORKER_BRANCH=<feature-branch>`), the thread's own entry in the worker registry, a path registration made with `worker add --path` before the launch into that worktree, or a branch registration made with `worker add --branch` before a T3 Code launch on that branch. A bare launch into an unregistered directory, with none of these, is unguarded. Register the worktree or branch before the worker starts, and launch the worker with its brief as the first message. A worker may not run any `git worktree` subcommand except `list`, write git config (reads with `--get` or `--list` are fine), run `pushd` or `popd`, or change the guard registries. `git -c <key>=<value>` is refused, and a `GIT_CONFIG*` variable by any form (`env`, a prefix or `export`) is refused. A worker sets its commit identity with `GIT_AUTHOR_NAME`, `GIT_AUTHOR_EMAIL`, `GIT_COMMITTER_NAME` and `GIT_COMMITTER_EMAIL` in the environment, which the guard allows. `cd` must stay inside the worktree, and `cd -` is refused.

**Coordinator worktrees (plain CLI).** On the plain CLI a coordinator creates a worker's worktree with exactly `git -c core.hooksPath=/dev/null worktree add -b <branch> <path> origin/<default>`, and a review worktree with exactly `git -c core.hooksPath=/dev/null worktree add --detach <path> <oid>`. The `-c core.hooksPath=/dev/null` is required: a worker can write the shared repository config, and without the override the coordinator's git run would execute a hook the worker chose. The guard refuses the same shape without it, and the registry runs its own ref-writing git commands with the same override. The guard allows only these two shapes, only while the coordinator is active, and only as the sole command on its line. `<path>` must be absolute, contain no `..`, use plain characters (so no shell expansion can change it after the check), and resolve inside `PLAYBOOK_WORKTREES_ROOT` after symlinks. `<branch>` must not be protected (`PLAYBOOK_PROTECTED_BRANCHES`) or the default branch, and the base must be `origin/` plus `PLAYBOOK_DEFAULT_BRANCH`. A `--detach` oid must be a full commit id. Everything else stays denied, including `git worktree remove`. A finished worker is unregistered with `worker remove --path`, and `safe-cleanup` removes its worktree.

**Codex reviewers.** The reviewer guard allows only Claude Code's `Read`, `Grep` and `Glob`, and Codex reads files through its shell. Do not register a Codex reviewer by path (`review snapshot --path`, `--worktree` or `--worktree-dir`); build its snapshot under a label instead and run it in Codex's read-only sandbox with the snapshot as its working directory. That setup is not covered by the test suite.

The guards stop a well-meaning agent from drifting. They are not a defense against a determined adversary; interpreters such as `python -c` are not inspected.

## Host mapping

The skills describe capabilities, not products. This table maps each capability to the tool a host provides. T3 Code tools come first, then the plain CLI.

| Capability | T3 Code | Plain CLI |
|---|---|---|
| Worker launch with its brief (branch-keyed on T3 Code) | `worker add --branch <branch>`, then `t3_thread_launch` with `workspaceStrategy: {type: "worktree", branch: <branch>, baseRef: "origin/<default>", startFromOrigin: true}` and the brief as `message`. T3 creates the worktree and checks out that branch | `git worktree add -b <branch> <path> origin/<default>`, then `worker add --path <path> <branch>`, then start the agent in `<path>` with the brief as its first prompt (path-keyed; `PLAYBOOK_WORKER_WORKTREE` also works) |
| Create a worktree before its launch | Not needed on T3 Code: T3 creates the worktree at launch, on the branch the launch names. T3 can also adopt a worktree that git created (`workspaceStrategy: {type: "existing_worktree", worktreePath}`; `t3_worktree_list` returns its path), but the kit's guarded flows do not use that form: guards are tested only with the branch-keyed `worktree` form. `delegate_task` cannot target an existing worktree or branch | The coordinator runs `git worktree add -b <branch> <path> origin/<default>` (allowed under `PLAYBOOK_WORKTREES_ROOT`) |
| Reviewer launch (branch-keyed on T3 Code) | `review snapshot --branch review/<pr>-<short-head> <repo> <base> <head>`, then `t3_thread_launch` with `workspaceStrategy: {type: "worktree", branch: "review/<pr>-<short-head>", baseRef: "origin/<default>", startFromOrigin: true}` and the brief as `message`. The checkout is only a launch directory | `review snapshot --worktree` makes a git worktree that holds the snapshot. Start the agent in its root with the brief as its first prompt |
| Fresh-context renewal: same thread, empty context | `t3_thread_send` with `freshContext: true` | `/clear` |
| Own thread counters for rotation (runs, items) | `t3_thread_read` on the coordinator's own thread with `view: "activity"` and `limit: 1`; the header gives `runCount` and `itemCount` | No header counter. Without it only shift age fires, so the size triggers are off until the host exposes one |
| Live child tasks (the retire precondition) | The thread header's `pendingBackgroundTasks`, read from the coordinator's own thread (`t3_thread_read`, `view: "activity"`, `limit: 1`). It counts live tasks, not dispatches | No fallback: a host whose thread header does not report `pendingBackgroundTasks` cannot confirm that no child is live, so the retire is deferred |
| Post a PR comment (the final verdict record, before any enqueue) | `pull_request_respond` with `repository` `<owner>/<repo>`, `number` the PR number and `body`, and no `reviewThreadId` (without it the call comments on the PR). The post returns the comment's `id` or its canonical comment URL, and the readback matches that identity, never the body. Read the comments back with `gh pr view <n> -R <host>/<owner>/<repo> --json comments`. The coordinator guard denies this tool to a coordinator on every state, so an operator may use it and a coordinator may not | Not a verdict path on any host: post every verdict with `echo '<verdict>' \| playbook-registry.sh record verdict-comment <host>/<owner>/<repo>#<number>` (`orchestrate` section 4, step 4). The registry refuses a PR that no review entry of this coordinator names; the operator then posts the verdict. The post is read back before any enqueue |
| Cancel a running child | `task_cancel` for a delegated task; `t3_thread_interrupt` with `stop: true` for a top-level thread | Stop the process, or interrupt it with Ctrl+C |
| PR watch: wake on checks and reviews of an exact head | `watch_pull_request` | Poll `gh pr view` by head SHA; do not run a wait loop inside an agent |
| Heartbeat schedule: wake the coordinator on a fixed interval, bound to its thread | `schedule_task` | A cron entry or systemd timer that resumes the session |
| Lane approval: ask the owner to approve a provider lane before a launch, for one task or one thread | `request_model_lane` (when `orchestrator_capabilities` reports `needsApproval`) | Not provided: a probe launch on the host is the only check (`orchestrate` skill, `references/shift-record.md`, "Lanes") |
| List scheduled tasks bound to a thread (the listing before a takeover create, the readback after it, and the listing read at teardown) | `list_scheduled_tasks` | List the cron entries or timers that resume the session |
| Delete a scheduled task (the old task after its recreate is read back at takeover; at a slice-retirement teardown, every listed task bound to the thread except the heartbeat and the `kept_tasks` of the registry entry, then the heartbeat last; a takeover-retirement teardown deletes only the heartbeat) | `delete_scheduled_task` | Remove the cron entry or timer |
| Settle a finished thread (side chat at shift end, child threads once read) | `t3_thread_organize` with `action: settle` (auto-settles after 7 days, or when the PR merges or closes) | Exit the session |
| Task status of a delegated child | `task_status` | Check the process, or its session log |
| Wait on a thread until it finishes | None for a coordinator: the guard denies `t3_thread_wait`, since a wait loop holds the shift open. End the turn; a child's result arrives as a wakeup or notification (`SKILL.md` section 4) | Not needed: end the turn and let the wakeup run (`SKILL.md` section 4) |
| Run and item counts of a thread (rotation triggers) | `t3_thread_read`, header fields `runCount` and `itemCount` | Not provided; rotate on the other triggers (`compactions`, `dispatches_in_shift`, `shift_age`) |
| Browser verification: drive the built UI and check it | `preview_open`, `preview_navigate`, `preview_snapshot` and the other `preview_*` tools | A headless browser run by your test tooling |

Two T3 Code limits that the skills depend on:

- **Watches come from the coordinator.** Subagents cannot watch PRs (T3 hides that capability from them), so the coordinator sets every PR watch. A watched thread never auto-settles.
- **No read-only runtime mode.** T3 `runtimeMode` values are approval-required, auto-accept-edits, auto and full-access, and new threads default to full access. Every launch sets `runtimeMode` explicitly. A review launch uses approval-required, and an approval pause during a review counts as BLOCKED, not as a pass. Read-only enforcement is the reviewer guard and the canary in `blind-review`.

The skills name the capability. Use this table to find the tool on the host you run on.

## Bootstrap a repo

One line copies the Tier 0 agent file into a new repo:

```bash
cp /path/to/agent-playbook/skills/bootstrap-repo/references/AGENTS.template.md AGENTS.md
```

Or ask an agent to run the `bootstrap-repo` skill, which reads only the templates for the tier it is applying.

## Test and check

```bash
bash hooks/tests/test-hooks.sh
bash hooks/tests/lint-skills.sh
```

CI runs the same suite and `shellcheck` on the hooks. It runs `hooks/tests/lint-skills.sh` for the skills, so local and CI checks use one script. That script checks that `skills/` holds only regular Markdown files, that each `SKILL.md` has closed frontmatter with exactly one `name:` equal to its directory and a non-empty `description:`, that names are unique, and that every `references/` file a skill names stays inside its skill and exists. See [`.github/workflows/ci.yml`](.github/workflows/ci.yml).

## License

Licensed under the [Apache License 2.0](LICENSE). This covers everything in the repo: skills, templates, hooks, docs and the overview page.

You may use, copy and adapt these files in private and commercial projects, including copying a template into your own repo's `AGENTS.md`. Keep the license notice when you redistribute the files themselves.
