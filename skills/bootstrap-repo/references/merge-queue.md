# Merge queue settings

Read this when the default branch has a merge queue (`publish-pr` routes PRs through it). Names follow GitHub's docs: [Managing a merge queue](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/configuring-pull-request-merges/managing-a-merge-queue). The workflow trigger is documented in [Events that trigger workflows](https://docs.github.com/en/actions/writing-workflows/choosing-when-your-workflow-runs/events-that-trigger-workflows#merge_group).

## Settings

Turn on **Require merge queue** in the default branch's ruleset. Recommended settings:

- **Merge method: Squash** (recommended). `publish-pr` squashes direct merges; on the queue path GitHub applies this setting.
- **Build concurrency: greater than 1** (recommended; the docs allow 1 to 100, and 1 tests one entry at a time). Each queued group gets its own `merge_group` build. The docs describe this as throttling the number of concurrent CI builds. Entry N is tested against the default branch plus the entries ahead of it. If an entry ahead fails, it leaves the queue, and the entries behind it are rebuilt without it, so they are re-tested automatically.
- **Group size:** in a ruleset the fields are **Minimum group size**, **Maximum group size** and **Wait time to meet minimum group size (minutes)** (branch protection calls them **Minimum/Maximum pull requests to merge** and **Wait time**). Recommended: minimum 1 and maximum 1, so each entry lands on its own and a failure never takes a batch with it. Batching is a separate choice and this kit does not need it. (This is a recommendation, not something the docs require.)
- **Require all queue entries to pass required checks** (branch protection: **Only merge non-failing pull requests**): on. The docs say that when it is on, all pull requests must satisfy required checks to be merged. When it is off, an entry that failed checks can join a group if the group's last entry passes.
- **Status check timeout:** how long the queue waits for CI before it treats the checks as failed. Set it above the longest required workflow's runtime, or slow but green entries get dropped.

## Required checks must report on the merge-group commit

Without this, the required checks never report on the queue's temporary branch, and every entry is removed when the status check timeout expires. Every GitHub Actions workflow that provides a required check needs the trigger (configure other CI to run on pushes to branches whose names start with `gh-readonly-queue/<base>/`, a prefix rather than an exact ref, and to report on the pushed commit):

```yaml
on:
  pull_request:
  merge_group:
    types: [checks_requested]
```

The docs say `checks_requested` is the only supported activity type. Name it anyway, so the workflow stays specific if GitHub adds more. Required check names must still match the job names.

## One queue per branch

The queue is a setting on the branch, so one branch cannot be split into several independent queues. Every entry must be tested against the state after the entries ahead of it. Build concurrency sets how many entries are tested at once. Bundling small related changes into one PR does not add parallelism; it cuts the number of entries to test.
