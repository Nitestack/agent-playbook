# agent-playbook

A portable kit for agent-driven development: workflow skills, repo bootstrap templates, one small `PreToolUse` guard, and an architecture archive. It is plain files. Nix is optional.

## Overview page

A visual overview of the whole repository (structure, tiers, every skill, the guard, setup, the R1 to R15 archive and how to adopt it) is published at <https://nitestack.github.io/agent-playbook/>; the source is [`site/index.html`](site/index.html), which also opens straight from a checkout. It uses Google Fonts (Fraunces, Plus Jakarta Sans, JetBrains Mono, with system fallbacks) and zero external scripts or tracking, and its file links point to this repository on GitHub.

## What is inside

| Path | Contents |
|---|---|
| `skills/` | Ten workflow skills, each a single `SKILL.md`. `bootstrap-repo` also ships templates in `references/`. |
| `guard/` | `playbook-guard`, a Rust `PreToolUse` guard that enforces the owner's spawn allowlist and tool deny lists. See [`guard/README.md`](guard/README.md). |
| `scripts/` | `lint-skills.sh`, the skill lint that CI runs. |
| `evals/` | Written scenarios with pass conditions, to check that a skill still helps after a model change or an edit. |
| `docs/universal-blueprint.md` | The living architecture: tiers, orchestration, review, publishing. |
| `docs/archive/` | Frozen reference material: the full v15 spec, the decision log and the research evidence. Grep it; do not read it in full. |
| `site/` | The overview page. |

## Tiers

Adopt the tiers in order, and move up only when the trigger is real.

- **Tier 0 (solo or quick repo):** a short `AGENTS.md` with verifiable commands, a `CLAUDE.md` that points to it, and repo-scoped stack skills.
- **Tier 1 (active product repo):** Tier 0, plus the `orchestrate` skill (subagents for ticket work), the guard's spawn allowlist, `blind-review`, and `browser-verify` for UI repos.
- **Tier 2 (multi-host publishing):** Tier 1, plus brokered publishing where workers hold no push credentials, an owner gate for policy paths, and per-host admission control.

Details: [`docs/universal-blueprint.md`](docs/universal-blueprint.md).

## Requirements

The skills and templates are Markdown and need nothing. The guard is a single Rust binary; see [`guard/README.md`](guard/README.md) for how to build it and register it.

## Install with Nix

### Home Manager

Add `inputs.agent-playbook.url = "github:<owner>/<repo>";` to your flake (leave `flake` enabled).
In your Home Manager configuration, where `inputs` is in scope:

```nix
{
  imports = [ inputs.agent-playbook.homeManagerModules.default ];

  programs.agent-playbook = {
    enable = true;
    skills.agentSkills.enable = true; # only when agent-skills-nix is imported
    hooks.claude.enable = true;
    hooks.codex.enable = true;
    policy.allow = [
      { role = "implementation"; provider = "<lane>"; model = "<model>"; effort = [ "high" ]; class = "standard"; }
    ];
  };
}
```

Both hooks default to enabled. Enable Home Manager's `programs.claude-code` to apply the Claude settings, and review and trust the Codex hook when prompted. If you already have an unmanaged `~/.codex/hooks.json`, move it aside or disable the Codex integration to manage it yourself. Set `hooks.codex.force = true` only to replace it.

Set `policyFile = ./policy.toml;` instead of `policy` to use an existing file. Home Manager installs a read-only store copy at `~/.config/agent-playbook/policy.toml`. The registered guard validates it at build time, and agents cannot edit the store copy in place. If you use a custom `xdg.configHome`, point `PLAYBOOK_POLICY` at the installed file when launching your agents. With an empty `policy` and no `policyFile`, the module installs no policy, and the guard exits 0 if no policy file exists.

To install skills through agent-skills-nix, also enable `programs.agent-skills` and its desired targets. Without that integration, `programs.agent-playbook.skills.path` gives you the store path to link skills yourself.

### Manual skill links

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

Use `.codex/skills/` or `.agents/skills/` for other agents. CI keeps `skills/` Markdown-only, so linking whole skill directories deploys no scripts. Apply the same `.md`-only rule to third-party skill packs.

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


## After an update

A running session may keep the skills it loaded before. Start a new session, or tell the running one to read the skill again from its skill directory, not from the resolved target of a link.

## The guard

The guard is one `PreToolUse` hook, `playbook-guard`, built from [`guard/`](guard/README.md). It enforces controls that the owner writes into a policy file. It does not run workflows and keeps no state.

- **Spawn allowlist.** Every spawn call is checked against the policy: `delegate_task`, `t3_thread_launch`, `create_threads`, `schedule_task`, `request_model_lane`, the Claude `Agent` tool and `Workflow`. Each role has allowed models, efforts and provider lanes, and each entry may carry an `until` time. A spawn that no entry allows is denied. The role comes from the spawn call; a call with no role is checked as `default`.
- **Tool deny lists.** Optional per-role lists of tool-name globs, set globally and per role. Spawn tools cannot be denied. The guard does not parse shell commands or screen Bash arguments.
- **Inert without a policy.** With no policy file the guard exits 0 before it reads input. [`guard/policy.example.toml`](guard/policy.example.toml) shows the format.

The guard stops a well-meaning agent from drifting. It is not a defence against a determined adversary; the hard boundaries are the credential and publishing boundaries of Tier 2.

The rules that the guard cannot check live in the skills: spawn only the approved models and efforts, decide almost everything without the owner and ask only short questions in a decisions chat, never ask to disable the guard, and record owner decisions verbatim. See [`skills/orchestrate`](skills/orchestrate/SKILL.md).

## Host mapping

The skills describe capabilities, not products. This table maps each capability to the tool a host provides. T3 Code tools come first, then the plain CLI.

| Capability | T3 Code | Plain CLI |
|---|---|---|
| Spawn a subagent with a role | `delegate_task` with `role` | `Agent` tool, with `subagent_type` as the role |
| Post a PR comment | `pull_request_respond` with `repository`, `number` and `body`, and no `reviewThreadId` | `gh pr comment` |
| Cancel a running child | `task_cancel` | Stop the process |
| Check a child's status | `task_status` | Check the process or its session log |
| Browser verification | `preview_*` tools | A headless browser in your test tooling |
| Settle a finished thread | `t3_thread_organize` with `action: settle` | Exit the session |
| Wake an agent later | `schedule_task` | A cron entry or systemd timer |

The skills name the capability. Use this table to find the tool on the host you run on.

## Bootstrap a repo

One line copies the Tier 0 agent file into a new repo:

```bash
cp /path/to/agent-playbook/skills/bootstrap-repo/references/AGENTS.template.md AGENTS.md
```

Or ask an agent to run the `bootstrap-repo` skill, which reads only the templates for the tier it is applying.

## Test and check

Run these before every commit (the same list is in [`AGENTS.md`](AGENTS.md)):

```bash
bash scripts/lint-skills.sh
shellcheck -x -P SCRIPTDIR -S warning scripts/*.sh
nix develop -c sh -c 'cargo fmt --check && cargo clippy --all-targets -- -D warnings && cargo test'   # in guard/
actionlint .github/workflows/*.yml
```

CI runs the skill lint and `shellcheck`. The skill lint checks that `skills/` holds only regular Markdown files, that each `SKILL.md` has closed frontmatter with exactly one `name:` equal to its directory and a non-empty `description:`, that names are unique, and that every `references/` file a skill names stays inside its skill and exists. See [`.github/workflows/ci.yml`](.github/workflows/ci.yml).

## License

Licensed under the [Apache License 2.0](LICENSE). This covers everything in the repo: skills, templates, the guard, scripts, docs and the overview page.

You may use, copy and adapt these files in private and commercial projects, including copying a template into your own repo's `AGENTS.md`. Keep the license notice when you redistribute the files themselves.
