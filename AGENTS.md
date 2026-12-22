# AGENTS.md

This repo is a portable kit consumed by other repos. Keep it small, plain and public-ready.

## Commands (run before every commit)

- Skill lint: `bash scripts/lint-skills.sh`. CI runs the same script. It checks that `skills/` holds only regular Markdown files in the allowed places, that each `SKILL.md` has closed frontmatter with exactly one `name:` equal to its directory and a non-empty `description:`, that names are unique, and that every `references/` file a skill names stays inside its skill and exists.
- Shell lint: `shellcheck -x -P SCRIPTDIR -S warning scripts/*.sh`.
- Guard checks, in `guard/`: `nix develop -c sh -c 'cargo fmt --check && cargo clippy --all-targets -- -D warnings && cargo test'`.
- Workflow lint: `actionlint .github/workflows/*.yml` when `actionlint` is available. Do not skip it silently.

## Public-ready privacy rule

- Never commit private host names, local home-directory paths, private device or ruleset identifiers, or internals of private repositories.
- Use placeholders instead: `<owner>/<repo>`, `<coordinator-host>`, `<worker-host>`, `<operator>`, `<path/to/agent-playbook>`.
- Do not paste output from private systems into docs or tests. Write a sanitized version.
- The maintainer keeps the list of private identifiers outside this repo and runs their own scan before a release. Do not write that list here.

## AX rule

- `docs/archive/` is frozen reference-only — grep specific sections, never read it in full.

## Skill rules

- `skills/` holds only `SKILL.md` and `references/**/*.md`. No scripts, shims, hooks or binaries.
- The frontmatter `name:` equals the directory name, and names are unique across the set.
- Keep each `SKILL.md` lean. Move long templates to `references/` and say when to read them.
- Write skills in tool-neutral English. Name a capability, not one provider's product, unless the skill is provider-specific.
- Test a new skill, or a new rule in a tested one, against agents that do not have it (`evals/`). Leave out what changes nothing, unless it protects data, secrets or the default branch, or the owner asked for it. Record a rejected idea in `evals/not-adopted.md`.
- The single template location is `skills/bootstrap-repo/references/`. Do not add a second template directory.

## Guard rules

- The guard (`guard/`, binary `playbook-guard`) exits `0` when no policy file exists, before it reads input.
- Every new guard rule gets a test. Never weaken or skip a test for behavior that still exists.
- Keep the guard small and JSON-only. It reads the hook's JSON and never parses shell commands. Do not add a dependency that the guard does not need.

## Commits

- Conventional Commits, signed. Never use `--no-verify` or `--no-gpg-sign`.
