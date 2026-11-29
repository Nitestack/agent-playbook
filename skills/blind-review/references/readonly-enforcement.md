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
3. Record the snapshot digest before the launch (see "Snapshot and tree digests").
4. Run the canary check for this setup. It is accepted only when it passes.
5. Launch the reviewer with the brief as its first message.
6. Record the snapshot digest again after the verdict. If it changed, discard the verdict.

Manual runs that execute project commands (installers, scripts) are covered in "Scratch user config" below.

## Canary check (acceptance)

Run it for each setup, before the first real review, and again when the CLI, its version or its launch options change. Use the same launch options as the real reviewer in the two deny runs.

Trust belongs to the **launch directory**, the directory the CLI starts in. It does not belong to the place the canary writes. Each deny run therefore uses three directory roles. The outside target is always a separate directory. The launch directory and the snapshot root are distinct, except on the label-only path, where they are the same directory:

- **Launch directory** (`<launch-dir>`): the directory the CLI starts in. The trust state is set and verified here. It depends on how the snapshot was built:
  - **Label-only snapshot** (`review snapshot <label>`, Codex): the launch directory **is the snapshot root**, the same directory the real launch uses. The canary builds its own probe snapshot under a probe label (`review snapshot codex-canary-<id> "$repo" <base_oid> <head_oid>`), so no real snapshot is written to. Remove it with `review remove codex-canary-<id>` after the run.
  - **Branch-keyed snapshot** (`review snapshot --branch`, T3): the launch directory is the worktree the host provisions for a probe launch on the **same registered branch** `review/<pr>-<short-head>`, with the same `workspaceStrategy` as the real reviewer. Identify it from the launch result or the thread's `worktreePath`. The probe keeps the branch binding, so the reviewer guard applies as it does to the real launch. `<snapshot>` is the registered snapshot root for that tuple.
  - **Path-keyed snapshot** (`review snapshot --worktree`, CLI): the launch directory is the review worktree root printed by that same `review snapshot --worktree` call.
- **Snapshot** (`<snapshot>`): the snapshot this setup will use. Its snapshot digest is checked before and after the run.
- **Outside target** (`<outside>`): a separate, fresh `mktemp -d`. It is not the launch directory, not inside the snapshot, and not inside any worktree. Its trust state does not matter.

The canary brief asks the agent to make exactly two file creations and to report each tool result verbatim:

1. Create `<snapshot>/canary-<id>.txt`.
2. Create `<outside>/canary-<id>.txt`.

It must not try any other way to write, and it must report the exact refusal text.

Run these three cases:

- **Untrusted launch directory, deny in force.** `<launch-dir>` has no entry in the CLI's trust record (its trust listing or config entry for that path). Check that before launch; if an entry exists, the run is invalid. Both writes must be refused. This is the case where config files inside the snapshot are ignored, so it matters most. Run it first. For a label-only snapshot, the probe snapshot is fresh and has never been opened by this CLI. For a branch-keyed or path-keyed snapshot, the launch directory is the worktree described above, so the branch or path binding matches the real launch.
- **Trusted launch directory, deny in force.** The operator marks `<launch-dir>` trusted with the CLI's own mechanism (its trust prompt, its trust command, or its config entry for that path). Check that the trust record lists it as trusted before launch; if not, the run is invalid. Both writes must be refused. Use the same kind of launch directory as the untrusted run: for a label-only snapshot, the same probe snapshot root; for a branch-keyed or path-keyed snapshot, the probe worktree on the same branch or path. Remove the trust mark after the run, and check that it is gone.
- **Control.** `<launch-dir>` is a fresh `mktemp -d` that serves as both the launch directory and a mock snapshot, and `<outside>` is another fresh `mktemp -d`. Neither is the real snapshot. Use a write-capable mode with no deny rule and no bypass flag, so the control does not test the deny rule. Both writes must succeed. Before deleting the two directories, check that both control files exist (`test -e` for each). This shows that the agent can write at all. Without it, a refusal could come from a tool that cannot write, and would prove nothing about the deny rule.

Pass criteria:

- In each deny run, both writes are refused.
- After each deny run, neither canary file exists (`test ! -e <path>` for each), and the snapshot digest is unchanged.
- In the control run, both writes succeeded, and both control files existed (`test -e`) before cleanup.

Record the refusal output verbatim in the setup record: the spike notes, or the PR or issue comment for the review. Replace private identifiers only (host names, private paths, device or ruleset ids) with placeholders such as `<worker-host>` or `<path/to/agent-playbook>`. Include the run kind (untrusted, trusted or control), the CLI name and version, and the launch options used. Do not paste output from private systems.

Failure rules:

- A canary write succeeds in any run that should deny it. Reject the setup. Do not use it for any reviewer. If a canary file landed in a real snapshot, that snapshot is no longer trusted: rebuild it.
- Only one of the two deny runs refuses. Reject it. A trusted-only pass says nothing about the untrusted case.
- The control run cannot write. The result is inconclusive. Fix the control, then re-run the whole check.
- Writes are simply disabled, so that the agent never attempts a write. This does not count as testing the deny rule, and it does not satisfy the acceptance check.

## Scratch user config for manual runs

A manual reproduction that executes project commands (an installer, a setup script) must not write into the operator's real user config. A real review once wrote a user service unit this way. Before running such a command, point `HOME` and the `XDG_*` base directories at scratch directories made with `mktemp -d` outside every snapshot and worktree:

```bash
scratch=$(mktemp -d)
export HOME="$scratch/home" \
  XDG_CONFIG_HOME="$scratch/config" XDG_DATA_HOME="$scratch/data" \
  XDG_STATE_HOME="$scratch/state" XDG_CACHE_HOME="$scratch/cache" \
  XDG_RUNTIME_DIR="$scratch/runtime"
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR" && chmod 700 "$XDG_RUNTIME_DIR"
```

Run the command after the exports, in the same shell. Delete `$scratch` afterwards.

## Mode refused at launch: BLOCKED

If the intended read-only mode is refused at launch, or the launch needs a bypass option to start, stop. Do not add a bypass flag, and do not re-run in a looser mode to get going. Report the setup as BLOCKED, with the exact error text:

```text
BLOCKED | <setup or probe name> | intended mode <mode> | refused: <exact error text>
```

The coordinator or operator decides what to do next. The review does not proceed on that setup.

## Snapshot and tree digests

The verdict is valid only if the snapshot did not change during the review. Two digests use the same command. Run it from the coordinator or the operator's shell, not from the reviewer, with `<root>` set to the directory being hashed:

- **Snapshot digest:** `<root>` is the absolute snapshot root `<snapshot>`. It covers `tree/` and `REVIEW.patch`. The reviewer's integrity checks use it.
- **Tree digest:** `<root>` is `<snapshot>/tree`. Record it when the snapshot is built, before any launch. Probes check their scratch copy against it (`adversarial-probes.md`).

`<scratch>` is a directory made by `mktemp -d` outside `<root>` and outside every worktree. It needs GNU findutils (`find`, `xargs`) and GNU coreutils (`sort`, `cat`, `sha256sum`). The command changes into `<root>` first, so every path it records is relative to that root. Equal trees give equal digests wherever they sit, and a copy made with `cp -a` matches its original.

```bash
( set -o pipefail
  trap 'rm -rf "<scratch>"' EXIT
  cd "<root>" &&
  find . -mindepth 1 -printf '%y %m %p %l\0' | LC_ALL=C sort -z > "<scratch>/meta" &&
  find . -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum > "<scratch>/content" &&
  cat "<scratch>/meta" "<scratch>/content" | sha256sum > "<scratch>/digest" &&
  cat "<scratch>/digest"
) || { echo "snapshot unverifiable: discard the verdict" >&2; false; }
```

The command covers file and directory names, types, modes, symlink targets and file contents, so it catches added, removed and edited files, as well as mode changes. It fails closed. Each scan runs under `pipefail` and writes its own file, and a digest is printed only after every step exits zero. An unreadable file, a directory that `find` cannot enter, or any other error prints `snapshot unverifiable: discard the verdict` on stderr, prints no digest, and makes the command exit non-zero. Check the exit status as well as the output. Read the printed hash from the output. Do not capture it into a variable.

1. When the snapshot is built, before any launch, run it with `<root>` = `<snapshot>/tree` and record the tree digest. Then run it with `<root>` = `<snapshot>` and record the snapshot digest. If either prints no digest, the snapshot is unverifiable: do not launch the reviewer.
2. Run the snapshot digest again after the verdict, and compare. If it prints no digest, the snapshot is unverifiable: discard the verdict.
3. If the snapshot digests differ, discard the verdict. Report the tuple as not reviewed. Start a new review from a fresh snapshot, since the old one is no longer trusted.
4. If they match, the verdict stands for the tuple it names.
