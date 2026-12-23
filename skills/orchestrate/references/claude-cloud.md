# Claude Cloud Sessions

Read this before you start work in Claude Code's cloud. Checked in December 2026 against Claude Code 2.1.354 and its docs ([sessions](https://code.claude.com/docs/en/claude-code-on-the-web), [environments](https://code.claude.com/docs/en/cloud-environments)). When something differs, the docs win. Points marked (seen) come from real sessions, not from the docs.

## What fits

A session is a fresh virtual machine with about 4 CPUs, 16 GB of memory and 30 GB of disk. It costs nothing extra, but uses the same plan limits as local Claude work.

- **Good:** implementation with targeted tests, research, audits, docs, and reviews that need only the repository.
- **Not here:** builds or gates that need more than the machine has, and work that needs your network, devices, local services or secrets. Everything runs as root there (seen), so tests that need an ordinary user fail; leave those to your gate.

## Set up once

The command line cannot create or edit an environment; the owner does that at claude.ai/code or in the Desktop app. Prepare every field for them: the name, the network level, variables, and a setup script to paste. The form can also ask for a repository (seen): choose only the one you work on, since a session with several loads no hooks from any of them.

- The setup script installs the toolchain. It must exit with 0, or sessions fail to start or lack tools, and finish within about five minutes, or its result is not cached.
- Network access is limited to package registries, GitHub and similar hosts by default. Add only the domains the build needs.
- Put no secrets into variables or the script, since every session can read them. An API key goes into the environment's network secrets.
- The owner picks the environment for the CLI with `/remote-env`. The `--environment` flag accepts only self-hosted ones.
- A foreground command gets 2 minutes by default and 10 at most. For longer tests, raise `BASH_DEFAULT_TIMEOUT_MS` and `BASH_MAX_TIMEOUT_MS` in the variables.
- Ask the owner to keep automatic pull requests off in the claude.ai settings (seen), and auto-fix off on these PRs: a fix pushed after the review voids the verdict.

A session reads the repository's own `AGENTS.md` or `CLAUDE.md` and `.claude/`. It does not get the user settings, skills, hooks or MCP servers of your machine, so the guard does not run there: apply the policy file yourself when you choose the model. Skills and connectors enabled in the claude.ai account do apply, and connectors bypass the network limit, so ask the owner to turn off those the work does not need.

## Start and follow

Push the base first: the session clones the current branch from GitHub, not your local commits. If the Claude GitHub App is not installed on the repository, the CLI may upload the local one instead, with all its branches and uncommitted changes to tracked files.

```bash
claude --model <model> --effort <effort> --permission-mode auto --cloud "$(cat brief.md)"
claude -p "<message>" --cloud <session-id> --output-format json
```

The first command starts a session and needs a terminal (seen); without one, wrap it: `script -qefc '<command>' <log>`. Note the session ID it prints in the state file. Without `auto` a session can stop and wait for the owner to approve a step (seen); full access does not exist in the cloud. In `auto` a classifier decides instead; it can block a step, and after repeated blocks the session asks the owner again. In `auto` a session may also use connectors without asking, one more reason to turn off those it does not need. The second sends a message and returns at once, without an answer. The first time in a repository, try one small ticket before you start the rest, and check that it ran on the model you chose.

Add to the brief:

- any rule or skill step the session cannot see;
- the exact branch name to push, and no other. The session pushes with the owner's rights, so a branch rule with an exception for admins may not stop it;
- to push after every commit, because unpushed work is lost when an idle machine is reclaimed;
- to never wait for an answer: decide technical details and note them in the report, and stop as blocked when the scope, the data model, credentials or product behaviour are unclear, or when a step it needs is denied;
- to open no PR: `gh pr` and `gh issue` do not work there;
- to end, also when it is blocked, with a report file or commit message that names the head, the tests run, and what was not tested.

You get no completion event, and a session that hangs says nothing, so watch the remote for both. The owner can watch every session at claude.ai/code.

## Bring it back

Commits carry the cloud machine's signature, not the owner's (seen). Where the repository wants the owner's, fetch the branch, read the diff, sign the commits again on a host that has the key, drop a `Claude-Session:` link from the messages if the history should not carry it, and open the PR from there. From then on it is a normal PR: full gate, `blind-review` on the exact head, `publish-pr`. Confirmed blockers can go back to the session that wrote the code. After re-signing, its clone no longer matches the PR, so tell it to fetch the PR's current head and push the fix from there to a new branch that you name. Bring that branch back the same way.
