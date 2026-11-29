# PR Merge Path (Path B)

Read this when `publish-pr` section 2A selects Path B, or when you need the rules that apply to the default branch. Placeholders: `<owner>/<repo>`, `<default>`, `<pr>`, `<method>`, `<expected_base_oid>`, `<expected_head_oid>`, `<worktree>`, `<pre_merge_tip>` (recorded in `publish-pr` 6B.1, equal to `<expected_base_oid>`), `<landed>` (the `sha` in the merge response).

## 1. Read the rules and compute the qualifying methods

**Classic protection.** A `200` means classic protection applies, which selects Path B. A `404` counts as absent only when the same credential gets a `200` from `branches/<default>` and `repos/<owner>/<repo>` reports `admin` or `maintain` permission, because a `404` can also mean no access. Any other result is a failed read (`publish-pr` 2A):

```bash
gh api repos/<owner>/<repo>/branches/<default>/protection
gh api repos/<owner>/<repo>/branches/<default> --jq .name
gh api repos/<owner>/<repo> --jq .permissions
```

**Effective rules.** The response is an array of `{type, parameters}` objects. The read must succeed and be well-formed, or it is a failed read:

```bash
gh api repos/<owner>/<repo>/rules/branches/<default>
```

Classify each type:
- Path A allowlist: `deletion`, `non_fast_forward`, `required_linear_history`, `creation`.
- Path A only when every commit shows `verified: true` on the forge: `required_signatures`. Check with `gh api repos/<owner>/<repo>/commits/<sha> --jq .commit.verification.verified` for each commit in `<expected_base_oid>..<expected_head_oid>`.
- Path B: `pull_request`, `required_status_checks`, `update`, and any type not listed above.
- Stop: `merge_queue`.

Record the bypass actors and each ruleset's conditions as well, for the publish record:

```bash
gh api repos/<owner>/<repo>/rulesets
gh api repos/<owner>/<repo>/rulesets/<ruleset_id>
```

**Qualifying merge methods.** A method qualifies only when all three hold:
1. The repository enables it (`allow_merge_commit`, `allow_squash_merge`, `allow_rebase_merge`):
   ```bash
   gh api repos/<owner>/<repo> --jq '{merge: .allow_merge_commit, squash: .allow_squash_merge, rebase: .allow_rebase_merge}'
   ```
2. Every active `pull_request` rule's `parameters.allowed_merge_methods` includes it. With no `pull_request` rule, this check imposes nothing:
   ```bash
   gh api repos/<owner>/<repo>/rules/branches/<default> --jq '[.[] | select(.type=="pull_request") | .parameters.allowed_merge_methods]'
   ```
3. It is not `merge` when a `required_linear_history` rule applies.

The documented method (`docs/orchestration.md`) must be in this set. If the set is empty, or the documented method is not in it, stop and escalate.

## 2. Merge with the REST endpoint and a head guard

Use `PUT /repos/{owner}/{repo}/pulls/{pull_number}/merge`. Parameters, checked against the GitHub REST reference ("Merge a pull request"):
- `sha` (string): the pull request head must match this value, or the merge is not performed and the endpoint returns `409`.
- `merge_method` (string): `merge`, `squash` or `rebase`.
- `commit_title`, `commit_message` (optional).

```bash
gh api -X PUT repos/<owner>/<repo>/pulls/<pr>/merge -f sha=<expected_head_oid> -f merge_method=<method>
```

Response codes: `200` returns `{sha, merged, message}`, where `sha` is the merge commit. `405` means the merge cannot be performed. `409` means the head did not match `sha`. The reference says the endpoint does not support merge queues, so stop before the call if a `merge_queue` rule applies, and treat a queue-related error as a stop.

**Base guard, immediately before the call.** The `sha` field guards only the head. Re-read both:
```bash
gh api repos/<owner>/<repo>/git/ref/heads/<default> --jq .object.sha   # must equal <expected_base_oid>
gh pr view <pr> -R <owner>/<repo> --json baseRefName,baseRefOid,headRefOid,state   # baseRefName = <default>, baseRefOid = <expected_base_oid>, headRefOid = <expected_head_oid>, state = OPEN
```
Any other value stops the publish. If only the base moved, route `NEEDS_REBASE`.

**What this guarantees.** The head is guarded exactly. The target branch tip and name are not guarded atomically: the forge checks the head, not the base or target name, so a push to the base after the re-read and before the merge is not refused. The post-merge audit (section 3) detects that case. It is an incident report to the owner, never a silent pass.

## 3. Post-merge audit

Run it after the merge, and re-poll for forge lag up to three times, three seconds apart, before you conclude. Let `M` be the `sha` from the merge response, `P` the pre-merge tip, `H` the `expected_head_oid`:

```bash
git -C "<worktree>" fetch origin "<default>"
gh pr view <pr> -R <owner>/<repo> --json mergeCommit,baseRefName --jq '[.mergeCommit.oid, .baseRefName] | @tsv'   # first field must equal M, second must equal <default>
git -C "<worktree>" merge-base --is-ancestor "$M" "origin/<default>"
```

First, `P` must equal `<expected_base_oid>`. If it does not, the merge landed on a moved base: an incident (below). The merge must also have landed on `<default>`, which the `baseRefName` check and the ancestry check above confirm.

**Squash.** One landed commit, `M`, with exactly one parent, `P`, and the tree of `H`:
```bash
git -C "<worktree>" rev-list --parents -n 1 "$M"          # exactly two fields: M and P
git -C "<worktree>" rev-parse "$M^" "$M^{tree}"           # first is P; second is the tree of H
git -C "<worktree>" rev-parse "$H^{tree}"                 # equal to the second value above
```
Tree equality here holds because the base is unchanged. A squash of `H` onto `P = <expected_base_oid>` must reproduce the tree of `H`.

**Rebase.** The landed commits are `P..M`, each a single-parent commit, chained onto `P`, with the same count and the same content as the approved series:
1. Every landed commit has one parent: `git -C "<worktree>" rev-list --parents <pre_merge_tip>..<landed>` prints lines with exactly two fields each.
2. The count matches: `git -C "<worktree>" rev-list --count <expected_base_oid>..<expected_head_oid>` equals `git -C "<worktree>" rev-list --count <pre_merge_tip>..<landed>`. Both must be greater than zero.
3. The oldest landed commit's parent is `P`: `git -C "<worktree>" rev-list --reverse --first-parent <pre_merge_tip>..<landed>` lists it first, and its `^` equals `P`.
4. The final tree matches: `git -C "<worktree>" rev-parse "<landed>^{tree}"` equals `git -C "<worktree>" rev-parse "<expected_head_oid>^{tree}"`. This is the decisive check.
5. For each position, oldest first, the patch IDs match. Both sides must print a non-empty ID:
   ```bash
   git -C "<worktree>" show <approved-commit> | git patch-id --verbatim
   git -C "<worktree>" show <landed-commit> | git patch-id --verbatim
   ```
   Patch IDs alone are not evidence: an empty output on both sides compares equal. Check step 4 in addition.

**Merge commit.** Use only when `merge` qualifies (no `required_linear_history`). Two parents, in order, and the expected tree:
```bash
git -C "<worktree>" rev-parse "<landed>^1" # must equal <expected_base_oid>
git -C "<worktree>" rev-parse "<landed>^2" # must equal <expected_head_oid>
git -C "<worktree>" rev-parse "<landed>^{tree}" # must equal the tree from: git merge-tree --write-tree <expected_base_oid> <expected_head_oid>
```
`git merge-tree --write-tree` needs git 2.38 or newer. With the base unchanged, the expected tree equals the tree of `H`.

**Recording.** Write the landed SHA, the method, the pre-merge tip and each check's result into the publish record.

**Incident.** Any failed check after the merge means the content may differ from the approval, or the merge landed on a moved base. Stop, and report to the owner with the PR, `P`, `H`, `M`, the failing check and its output. Do not revert, retry or push a fix on your own.

## 4. Failure handling

- **`409`:** the PR head moved. Any verdict for the old head is void. Stop, and route the PR to the coordinator for a review of its current head.
- **`405`, or a rule refused the merge** (a missing check, a missing approval, a method not allowed): stop and escalate. Do not fall back to a direct push or to an admin bypass.
- **Queue-related error, or a `merge_queue` rule:** stop and escalate. Do not retry through another endpoint.
- **Base guard failed before the call:** the target branch moved. Route `NEEDS_REBASE`. Nothing was merged.
- **Audit failed after the call:** incident (section 3).
