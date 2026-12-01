# Merge queue settings

Read this when the default branch has a merge queue (`publish-pr` routes PRs through it). Names follow GitHub's docs: [Managing a merge queue](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/configuring-pull-request-merges/managing-a-merge-queue). The workflow trigger is documented in [Events that trigger workflows](https://docs.github.com/en/actions/writing-workflows/choosing-when-your-workflow-runs/events-that-trigger-workflows#merge_group).

## Settings

Turn on **Require merge queue** in the default branch's ruleset, then set:

- **Merge method: Squash.** `publish-pr` allows squash only.
- **Build concurrency: greater than 1** (the docs allow 1 to 100). Each queued group gets its own `merge_group` build. The docs describe this as throttling the number of concurrent CI builds. Entry N is tested against the default branch plus the entries ahead of it. If an entry ahead fails, it leaves the queue, and the entries behind it are rebuilt without it, so they are re-tested automatically.
- **Merge limits:** the fields are **Minimum pull requests to merge**, **Maximum pull requests to merge** and **Wait time**. Recommended: minimum 1 and maximum 1, so each entry lands on its own and a failure never takes a batch with it. Batching is a separate choice and this kit does not need it. (This is a recommendation, not something the docs require.)
- **Only merge non-failing pull requests:** on. The docs say that when it is on, all pull requests must satisfy required checks to be merged. When it is off, an entry that failed checks can join a group if the group's last entry passes.
- **Status check timeout:** how long the queue waits for CI before it treats the checks as failed. Set it above the longest required workflow's runtime, or slow but green entries get dropped.

## Required workflows must run on `merge_group`

Without this, the required checks never report on the queue's temporary branch, and the queue waits forever. Every workflow that provides a required check needs the trigger:

```yaml
on:
  pull_request:
  merge_group:
    types: [checks_requested]
```

The docs say `checks_requested` is the only supported activity type. Name it anyway, so the workflow stays specific if GitHub adds more. Required check names must still match the job names.

## One queue per branch

The queue is a setting on the branch, so one branch cannot be split into several independent queues. Every entry must be tested against the state after the entries ahead of it. Get parallelism from build concurrency, and from bundling small related changes into one PR so the queue holds fewer entries.
