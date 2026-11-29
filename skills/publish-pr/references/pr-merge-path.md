# PR Merge Reference

Read this when `publish-pr` section 4 checks the rules, when a publish calls `gh pr merge` (sections 2 and 3 below), or when bootstrap chooses the merge method (section 1). Placeholders: `<owner>/<repo>`, `<default>`, `<pr>`, `<method>`, `<expected_base_oid>`, `<expected_head_oid>`, `<worktree>`, `<pre_merge_tip>` (recorded in `publish-pr` 6.1, equal to `<expected_base_oid>`), `<landed>` (the `mergeCommit.oid` after the merge). `<host>` and `<owner>/<repo>` come from one URL. When a PR exists, that is the PR's URL, `https://<host>/<owner>/<repo>/pull/<pr>` (`publish-pr` section 1). When bootstrap runs before any PR exists, it is the target repository URL, `https://<host>/<owner>/<repo>`. In both cases every `gh` call here runs under that binding: `GH_HOST=<host>` for each `gh pr` call and `--hostname <host>` for each `gh api` call.

## 1. Rules and qualifying merge methods

**Rule read.** `gh api repos/<owner>/<repo>/rules/branches/<default> --hostname <host>` must succeed and return an array of `{type, parameters}` objects. Any other result is a failed read and stops the publish. A `merge_queue` type also stops it.

**Qualifying merge methods (bootstrap only).** The method that bootstrap writes into `docs/orchestration.md` must qualify. Bootstrap has no PR URL, so the reads below take `<host>` and `<owner>/<repo>` from the target repository URL `https://<host>/<owner>/<repo>` (header above). A method qualifies only when all three hold:
1. The repository enables it (`allow_merge_commit`, `allow_squash_merge`, `allow_rebase_merge`):
   ```bash
   gh api repos/<owner>/<repo> --jq '{merge: .allow_merge_commit, squash: .allow_squash_merge, rebase: .allow_rebase_merge}' --hostname <host>
   ```
2. Every active `pull_request` rule's `parameters.allowed_merge_methods` includes it. With no `pull_request` rule, this check imposes nothing:
   ```bash
   gh api repos/<owner>/<repo>/rules/branches/<default> --jq '[.[] | select(.type=="pull_request") | .parameters.allowed_merge_methods]' --hostname <host>
   ```
3. It is not `merge` when a `required_linear_history` rule applies.

A publish does not repeat this check. The forge refuses a disallowed method, which is a stop.

## 2. The merge call and the base guard

Check the flags against `gh pr merge --help` for the installed `gh` before you rely on them. Verified on gh 2.105: `--rebase`, `--squash`, `--merge` and `--match-head-commit SHA`. `gh pr merge` calls the forge merge API, and `--match-head-commit` makes the forge refuse the merge when the head is not that SHA.

```bash
gh pr merge <pr> -R <owner>/<repo> --<method> --match-head-commit <expected_head_oid>
```

Without `--auto`, `gh` merges directly. On a branch with a merge queue, `gh` adds the PR to the queue instead, which is why a `merge_queue` rule stops the publish before the call. Never pass `--admin`.

**Base guard, immediately before the call.** The head guard covers only the head. Re-read both values:
```bash
gh api repos/<owner>/<repo>/git/ref/heads/<default> --jq .object.sha --hostname <host>   # must equal <expected_base_oid>
gh pr view <pr> -R <owner>/<repo> --json baseRefName,baseRefOid,headRefOid,state   # baseRefName = <default>, baseRefOid = <expected_base_oid>, headRefOid = <expected_head_oid>, state = OPEN
```
Any other value stops the publish. If only the base moved, route `NEEDS_REBASE`.

**What it guarantees.** GitHub rewrites SHAs on rebase and squash, so the landed commits are new objects with new SHAs. The head guard is exact. The target branch tip and name are not guarded atomically: the forge checks the head, not the base, so a push to the base after the re-read and before the merge is not refused. The post-merge audit (section 3) detects that case. It is an incident report to the owner, never a silent pass.

## 3. Post-merge audit

Confirm the state first: `gh pr view <pr> -R <owner>/<repo> --json state,mergeCommit` must show `MERGED`. Re-poll for forge lag up to three times, three seconds apart. Let `M` be `mergeCommit.oid`, `P` the pre-merge tip, `H` the `expected_head_oid`:

```bash
git -C "<worktree>" fetch origin +refs/heads/<default>:refs/remotes/origin/<default>   # explicit refspec: a bare fetch can leave origin/<default> stale
git -C "<worktree>" rev-parse --verify origin/<default>   # first printed OID: type it in literally as <oid>
git -C "<worktree>" rev-parse --verify FETCH_HEAD   # second printed OID: must equal <oid>; stop the audit otherwise
gh pr view <pr> -R <owner>/<repo> --json mergeCommit,baseRefName --jq '[.mergeCommit.oid, .baseRefName] | @tsv'   # first field must equal M, second must equal <default>
git -C "<worktree>" merge-base --is-ancestor <M> <oid>   # M and <oid> typed in literally
```

The audit reads no policy. It checks ancestry against the literal `<oid>` from the first `rev-parse`, and it never re-resolves FETCH_HEAD or `origin/<default>` after that comparison.

`P` must equal `<expected_base_oid>`. If it does not, the merge landed on a moved base: an incident (below).

**Squash.** One landed commit, `M`, with exactly one parent, `P`, and the tree of `H`:
```bash
git -C "<worktree>" rev-list --parents -n 1 "$M"          # exactly two fields: M and P
git -C "<worktree>" rev-parse "$M^" "$M^{tree}"           # first is P; second is the tree of H
git -C "<worktree>" rev-parse "$H^{tree}"                 # equal to the second value above
```
Tree equality holds because the base is unchanged: a squash of `H` onto `P` must reproduce the tree of `H`.

**Rebase.** The landed commits are `P..M`, each a single-parent commit, chained onto `P`, with the same count and content as the approved series:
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

**Merge commit.** Two parents, in order, and the expected tree (`git merge-tree --write-tree` needs git 2.38 or newer):
```bash
git -C "<worktree>" rev-parse "<landed>^1"          # must equal <expected_base_oid>
git -C "<worktree>" rev-parse "<landed>^2"          # must equal <expected_head_oid>
git -C "<worktree>" rev-parse "<landed>^{tree}"     # must equal the tree from: git merge-tree --write-tree <expected_base_oid> <expected_head_oid>
```

**Recording.** Write the landed SHA, the method, the pre-merge tip and each check's result into the publish record. For a squash or rebase, a passing audit is also posted to the PR as the merge audit record that `safe-cleanup` reads (`publish-pr` section 6, step 5). A failed audit posts nothing. A failed post or readback of a passing audit leaves the publish record open: retry the comment and its readback, never the merge. A merge commit posts no record and needs no readback: its passing audit alone closes the publish record.

**Incident.** Any failed check after the merge means the content may differ from the approval, or the merge landed on a moved base. Stop and report to the owner with the PR, `P`, `H`, `M`, the failing check and its output. Do not revert, retry or push a fix on your own.

## 4. Failure handling

- **Head mismatch** (`--match-head-commit` refuses): the PR head moved. Any verdict for the old head is void. Stop, and route the PR to the coordinator for a review of its current head.
- **Other `gh` error, `405`** (a required check or approval is missing, the method is not allowed, or a rule refused the merge): stop and escalate. Do not retry through another route, and do not use an admin bypass.
- **Queue or auto-merge outcome, or a `merge_queue` rule:** stop and escalate.
- **Base guard failed before the call:** the target branch moved. Route `NEEDS_REBASE`. Nothing was merged.
- **Confirm shows not `MERGED` after the re-polls:** stop and report. A queued or open PR is not a landing.
- **Audit failed after the call:** incident (section 3).
