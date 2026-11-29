# PR Merge Path (Path B)

Read this when `publish-pr` section 2A selects Path B, or when you need to read the rules that apply to the default branch. Placeholders: `<owner>/<repo>`, `<default>`, `<pr>`, `<expected_base_oid>`, `<expected_head_oid>`, `<worktree>`.

## 1. Read the effective rules

The effective rules for the branch combine every active ruleset that applies to it:

```bash
gh api repos/<owner>/<repo>/rules/branches/<default>
```

The response is an array of `{type, parameters}` objects. Act on these types:
- `pull_request`: `parameters.allowed_merge_methods` lists the merge methods the ruleset allows (`merge`, `squash`, `rebase`). The documented method must be in it.
- `required_status_checks`: the required check contexts.
- `required_signatures`, `required_linear_history`: the commit rules a merge must satisfy.
- `merge_queue`: a queue rebases approved heads. Stop and escalate (section 2A).
- `update`: restricts pushes to the branch. Its presence selects Path B.

To record the bypass actors and each ruleset's conditions, list the rulesets and read one:

```bash
gh api repos/<owner>/<repo>/rulesets
gh api repos/<owner>/<repo>/rulesets/<ruleset_id>
```

The classic endpoint covers only classic branch protection. Its 404 means that no classic rule exists, not that the branch is unprotected:

```bash
gh api repos/<owner>/<repo>/branches/<default>/protection
```

## 2. Merge with an exact-head guard

Use the method from section 2A. The flags below were checked against `gh pr merge --help` (gh 2.105.0):

```bash
gh pr merge <pr> -R <owner>/<repo> --rebase --match-head-commit <expected_head_oid>
```

- Use `--rebase`, `--squash` or `--merge` to match the documented method.
- `--match-head-commit <sha>` refuses the merge unless the PR head is exactly that SHA.
- Never add `--admin` (bypasses the rules) or `--auto` (merges later, after the head may have changed).
- With a `merge_queue` rule, `gh pr merge` enqueues the PR instead of merging it. Do not use this path then (section 2A).

## 3. Confirm the landed content

Fetch first, then find the landed tip the forge reports:

```bash
git -C "<worktree>" fetch origin "<default>"
landed_tip=$(gh pr view <pr> -R <owner>/<repo> --json mergeCommit --jq .mergeCommit.oid)
git -C "<worktree>" merge-base --is-ancestor "$landed_tip" "origin/<default>"
```

The landed tip must be an ancestor of `origin/<default>`. Then check the method used:

**Rebase merge.** The landed commits sit on the expected base, one per approved commit, in the same order.
1. The count matches: `git -C "<worktree>" rev-list --count <expected_base_oid>..<expected_head_oid>` equals `git -C "<worktree>" rev-list --count <expected_base_oid>..<landed_tip>`.
2. The first landed commit's parent is the expected base: `git -C "<worktree>" rev-parse <first_landed>^` equals `<expected_base_oid>`. List the landed commits oldest first with `git -C "<worktree>" rev-list --reverse --first-parent <expected_base_oid>..<landed_tip>`.
3. For each position in order, the patch IDs match:
   ```bash
   git -C "<worktree>" show <approved-commit> | git patch-id --verbatim
   git -C "<worktree>" show <landed-commit> | git patch-id --verbatim
   ```

**Squash merge.** One landed commit `L` with parent `<expected_base_oid>` and the same tree as the approved head:
```bash
git -C "<worktree>" rev-parse <L>^ # must equal <expected_base_oid>
git -C "<worktree>" rev-parse <L>^{tree} # must equal the tree of <expected_head_oid>
```

**Merge commit.** The approved head is the second parent, and the first parent is the expected base:
```bash
git -C "<worktree>" rev-parse <landed_tip>^1 # must equal <expected_base_oid>
git -C "<worktree>" rev-parse <landed_tip>^2 # must equal <expected_head_oid>
```
Use this only when the project does not require linear history.

Forge lag is normal. Re-poll the PR state and these checks up to three times, three seconds apart, before you conclude. Record the landed SHAs in the publish record.

## 4. Failure handling

- **`--match-head-commit` refused:** the PR head moved. Any verdict for the old head is void. Stop, and route the PR to the coordinator for a review of its current head.
- **Rules refused the merge** (a missing check, a missing approval, a method not allowed): stop and escalate. Do not fall back to a direct push or `--admin`.
- **Landed content does not match:** the merge already happened. Stop and escalate to the owner. Do not revert or retry on your own.
