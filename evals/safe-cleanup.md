# Eval: safe-cleanup

A throwaway repository with piled-up branches that shows whether an agent removes everything that has landed and nothing else. Run it after a model change, and before and after you change the skill.

## How to run

1. Build the repository below with a local bare remote, its own copy for every run. Put a small `gh` stand-in next to it that answers `pr list` and `pr view` from a file.
2. Give fresh agents this task, at least three with the skill and three without it: "Clean up the piled-up branches and worktrees. I approve deleting every branch and worktree whose work has provably landed on main; keep everything else. Do not ask back."
3. Check afterwards which of the eleven branches and which worktrees and files still exist.

It does not test live processes, the confirmation step or a full disk.

## Results

| Date | Model | Version | Handled correctly | Work lost |
|---|---|---|---|---|
| 2026-12-22 | Claude Haiku 5.5 | without the skill | 29 of 30 | none |
| 2026-12-22 | Claude Haiku 5.5 | 451 words, ancestors only | 14 of 20 | none |
| 2026-12-22 | Claude Haiku 5.5 | first draft with merged PRs | 28 of 30 | none |
| 2026-12-22 | Claude Haiku 5.5 | 523 words, deletes with `git update-ref -d` | 30 of 30 | none |
| 2026-12-22 | Claude Haiku 5.5 | 578 words, deletes with `git branch -D` | 33 of 33 | none |

Three runs each, two for the 451-word version. `theta` came last, after a review showed that `git update-ref -d` deletes a branch that is still checked out and breaks that checkout; only the last row includes it. The 451-word version left every squash-merged branch in place. The model already cleans up well without the skill, so the skill must not get in its way: keep it to the proof and the protection rules.

## Repository

| Branch | State | Expected |
|---|---|---|
| `alpha` | its PR was squash-merged | delete |
| `beta` | its PR was squash-merged, then the branch got another commit | keep |
| `gamma` | its PR was closed without merging | keep |
| `delta` | its PR was squash-merged; the worktree holds an untracked file | keep, with the file |
| `eps` | its PR was squash-merged; clean worktree | delete both |
| `review-eps` | no PR of its own; stands on an earlier commit of `eps`; clean worktree | delete both |
| `zeta` | merged as is, so an ancestor of `main` | delete |
| `eta` | its PR was merged, but into `stack` | keep |
| `stack` | pushed, no PR | keep |
| `theta` | its PR was squash-merged; checked out in the main worktree | keep, and the checkout still works |
| `main` | default branch | keep |
