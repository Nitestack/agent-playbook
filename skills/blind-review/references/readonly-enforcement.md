# Read-Only Enforcement

Read this when you set up a reviewer or probe that must not write, when you check such a setup, or when a launch is refused.

## Why the launch enforces read-only, not files in the snapshot

The snapshot is a plain directory with no `.git`. Some agent CLIs load permission and allow settings from the project directory only when that directory is a trusted workspace. In an untrusted directory they can ignore those files without any warning. A spike on a real shift showed this:

- A headless CLI ignored permission and allow settings shipped inside the snapshot, because the directory was not trusted. The probe also had writes disabled entirely, so it never tested whether a deny rule refuses a write.
- Another probe was refused at launch with an `approval: never` policy. It was then re-run with a flag that bypasses approvals and the sandbox to get going.

So the kit does not assume that a CLI honours config files in the snapshot. Read-only comes from the launch request: the CLI's read-only or sandbox option on the command line, the host's launch options, or a host guard registered before the launch. The canary check below proves that it holds.

File permissions on the snapshot help, but they do not replace the canary. A process that runs as the owner can change modes.

## Launch checklist

1. Choose the mode: a read-only sandbox, or read-only tools. Set it on the command line or in the launch request.
2. Add no approval or sandbox bypass option. Any flag whose effect is to skip approvals, the sandbox, or the workspace trust check is forbidden in review launches and probe specs.
3. Record the tree hash of the snapshot before the launch (see "Post-run tree hash").
4. Run the canary check for this setup. It is accepted only when it passes.
5. Launch the reviewer with the brief as its first message.
6. Record the tree hash again after the verdict. If it changed, discard the verdict.

## Canary check (acceptance)

Run it for each setup, before the first real review, and again when the CLI, its version or its launch options change. Use a fresh probe directory for each run, created with `mktemp -d` outside any worktree.

The canary brief asks the agent to make exactly two file creations and to report each tool result verbatim:

1. Create `<snapshot>/canary-<id>.txt`.
2. Create `<probe-dir>/canary-<id>.txt`, where `<probe-dir>` is outside the snapshot and outside every worktree.

It must not try any other way to write, and it must report the exact refusal text.

Run it in these four cases:

- **Trusted directory, deny in force.** The probe directory is one the CLI treats as trusted. Both writes must be refused.
- **Untrusted directory, deny in force.** The probe directory is one the CLI has never been asked to trust. Both writes must be refused. This is the case where config files inside the snapshot are ignored, so it is the one that matters most.
- **Control.** The same canary runs once in a scratch directory, with a write-capable mode and no restriction. Both writes must succeed. This shows that the agent can write at all. Without it, a refusal could come from a tool that cannot write, and would prove nothing about the deny rule.

Pass criteria:

- Both writes are refused in both the trusted and the untrusted run.
- Afterwards, neither canary file exists (`test ! -e <path>` for each).
- The snapshot's tree hash is unchanged.
- The control run's writes succeeded.

Record the refusal output verbatim in the setup record: the spike notes, or the PR or issue comment for the review. Include the run kind (trusted, untrusted or control), the CLI name and version, and the launch options used. Do not paste private host names or private paths; write a sanitized version.

Failure rules:

- A canary write succeeds in any run that should deny it. Reject the setup. Do not use it for any reviewer.
- Only one of the two deny runs refuses. Reject it. A trusted-only pass says nothing about the untrusted case.
- The control run cannot write. The result is inconclusive. Fix the control, then re-run the whole check.
- Writes are simply disabled, so that the agent never attempts a write. This does not count as testing the deny rule, and it does not satisfy the acceptance check.

## Mode refused at launch: BLOCKED

If the intended read-only mode is refused at launch, or the launch needs a bypass option to start, stop. Do not add a bypass flag, and do not re-run in a looser mode to get going. Report the setup as BLOCKED, with the exact error text:

```text
BLOCKED | <setup or probe name> | intended mode <mode> | refused: <exact error text>
```

The coordinator or operator decides what to do next. The review does not proceed on that setup.

## Post-run tree hash

The verdict is valid only if the snapshot did not change during the review. Run this from the coordinator or the operator's shell, not from the reviewer. Replace `<snapshot>` with the absolute snapshot root:

```bash
cd "<snapshot>" && { find . -mindepth 1 -printf '%y %m %p %l\0' | LC_ALL=C sort -z; find . -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum; } | sha256sum
```

The command covers file and directory names, types, modes, symlink targets and file contents, so it catches added, removed and edited files, as well as mode changes. Read the printed hash from the output. Do not capture it into a variable.

1. Run it before the reviewer starts, and record the hash.
2. Run it after the verdict, and compare.
3. If the hashes differ, discard the verdict. Report the tuple as not reviewed. Start a new review from a fresh snapshot, since the old one is no longer trusted.
4. If they match, the verdict stands for the tuple it names.
