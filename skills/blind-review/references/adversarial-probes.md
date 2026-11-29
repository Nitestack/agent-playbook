# Adversarial Probes

Read this when the diff touches one of the areas below. `SKILL.md` section 5 says what the verdict must list.

Run each probe against the snapshot at the exact head, from a read-only launch (`SKILL.md` section 2a). A probe that writes puts its files in a scratch directory from `mktemp -d`, outside the snapshot. When the code runs, set `HOME` and the `XDG_*` variables to scratch directories first (see `readonly-enforcement.md`, "Scratch user config").

Record each probe under `Verified scope` with its command and exit code. A probe you did not run is `unmeasured`.

## 1. Filesystem writes

For every path the code writes, start from each target state:

| Target state | Set up |
|---|---|
| missing | nothing at the path |
| file | a regular file at the path |
| directory | a directory at the path, empty and non-empty |
| symlink to file | a symlink to a regular file |
| symlink to directory | a symlink to a plain directory |
| dangling symlink | a symlink to a path that does not exist |

For each state, the write either lands where the code says, or the code refuses with a non-zero exit and changes nothing. A write that follows a symlink out of its intended directory is a finding. It is security-relevant when the target lies outside the install or the snapshot root.

## 2. Idempotence claims

When a doc or a code comment says "idempotent", "safe to re-run" or "no change on a second run":

1. Run the command twice with the same arguments. Compare the state after the second run with the state after the first (diff the trees, or the files the command owns).
2. Run it again with one argument changed, such as another target or another flag. Check that the change does not overwrite or remove state from the first run.

A claim that the second run breaks is a finding, whatever the code intends.

## 3. Behaviour sentences in docs

For each sentence in the README or the docs that describes behaviour ("installs X", "refuses Y", "leaves Z alone"):

1. Map it to one command that proves or disproves it.
2. Run the command and record its exit code.

A sentence with no command is `unmeasured`. A sentence the command contradicts is a finding.

## 4. Config and isolation rules

For each rule that selects a config value, a path, a mode or an isolation level:

1. Run the documented value. It must work.
2. Run the variants: the empty value, a value with a trailing slash, a relative path, and an arbitrary value outside the documented set.

A value outside the documented set must be refused with a non-zero exit. A silent fallback to a default is a finding.
