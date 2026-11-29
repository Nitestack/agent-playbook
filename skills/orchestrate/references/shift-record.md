# Shift Record

Read this when you post, read, validate or repair a shift record (`SKILL.md` section 1, step 6, and section 5). The coordinator, the heartbeat, the side chat and every successor use the same lookup and the same validation, so they all read one record.

## Trusted authors

Only the logins named in the handbook's `Shift record authors:` line count (`docs/orchestration.md`). That line holds the operator's account and the coordinator's own GitHub account, the one `gh` posts as. Every reader filters on `.author.login` before it reads a body. A comment from any other login is ignored, even one that starts with `Shift record`. A forged comment therefore cannot name a new coordinator, redirect an owner answer or stop the heartbeat.

## Lookup

```bash
gh issue view <shift-issue> -R <host>/<owner>/<repo> --json comments --jq '[.comments[] | select(.author.login | IN("<operator>", "<coordinator-account>")) | select(.body | startswith("Shift record |"))] | last | .body'
```

Replace the two logins with the handbook's list. `--jq` is `gh`'s own filter, so no pipe is needed. The lookup reads only `<shift-issue>`, so a record on any other issue is never read.

The lookup must see the full comment list. Do not use a host issue-read tool for it: `read_issue` returns only recent comments, so an older trusted record could be missed. If you use the REST route instead, page through every comment (`gh api repos/<owner>/<repo>/issues/<shift-issue>/comments --paginate`) and filter on `.user.login`, which REST uses in place of `.author.login`.

### Outcomes

The lookup has three outcomes, and every reader keeps them apart. Check the command's exit status, not only its output, because a command substitution hides a failure:

1. **A record body.** Validate it below.
2. **No record.** The command exits 0 and prints `null` (jq's `last` of an empty list) or nothing. Only the first record of a shift may follow this outcome, at Generation 1 startup (`SKILL.md`, section 1, step 6). Everywhere else it is unreadable.
3. **A failed lookup.** The command exits non-zero, times out or prints an error. A failed lookup is never read as no record. The caller returns `STOP`, or reports `shift record unreadable`.

## Writing

Post a shift record, its handoff and child lines included, through the registry. This is the one form that pins the record to the shift issue and checks its prefix, so do not post it with `gh issue comment`, except the one-time migration copy (see "Migration of records written before the end marker"):

```bash
echo '<the whole record, as one comment>' | playbook-registry.sh record shift-comment <host>/<owner>/<repo>#<shift-issue>
```

- The first line of the body starts with `Shift record |`. The registry refuses any other prefix.
- Single-quote the body. If it contains a single quote, use double quotes and escape `$`, a backtick, `"` and `\`.
- **Pinned first.** A record can be posted only after the operator pins the entry, from the operator's shell: `playbook-registry.sh coordinator pin <thread-id> <slice> <host>/<owner>/<repo>#<shift-issue>`. A coordinator never runs `coordinator pin`, and the guard refuses it. The slice is the entry's own slice; an entry that the startup enrolled without one takes the slice the operator gives here, and the registry refuses a slice that another active or draining entry owns. The pin is set once: the same pin again is a no-op, and another host, repo or issue is refused. An unpinned entry refuses every record, and the coordinator reports the refusal rather than working around it. Later records must name the pinned host, repo and issue, and `takeover` carries the pins to the successor, so a successor cannot move the record to another issue.
- **Checked before the post.** The registry runs the check in "Validation" below on the body before it posts, with the coordinator's own thread as `Active coordinator` and the entry's slice as the milestone. A truncated or invalid record is refused, so it never becomes the newest one. The body is at most 65536 bytes. The state, the pins, the check and the post all run under the coordinators lock, the lock that takeover, drain, retire and pin also take, so none of them can land between the check and the post. The registry writes nothing to its file.
- A coordinator may post while it is active or draining. A candidate may not, and a retired one posts its final record before `retire`.
- The `Handoff:` and `Cancel:` lines, the `child |` lines and the `pr |` lines are lines of the same record, so they are posted this way too. Neither has a file: a handoff has no file of its own, and the review ledger is the `pr |` and `child |` lines of this record, so it has no file either.
- The last line of the body is `End of shift record`. The registry requires it, and a body cut short before it is refused.
- A verdict is a separate comment, and every host posts it the same way: `echo '<verdict>' | playbook-registry.sh record verdict-comment <host>/<owner>/<repo>#<n>` (`SKILL.md`, section 4, step 4). Its first line starts with `Verdict:` and its Tuple names PR `<n>`. The Reviewer line you pipe in is the returned line, launch route included; the registry posts only the public label, with the route removed (`blind-review` section 5), so the PR never shows the route. The registry posts it only for a PR that this coordinator registered as a review entry: `review snapshot --pr` or `review add --pr` records the PR and the coordinator in the entry, and a verdict for a PR that no entry of this coordinator names is refused. No PR label is read. The entry check and the post take the reviews lock as well, after the coordinators lock, and hold it to the post, so a concurrent `review remove` waits for the post or is refused and cannot delete the entry in between. Post the verdict before the reviewer's teardown: once the entry is removed, the verdict is refused. After the post, the readback of section 4, step 4 follows it: nothing is merged or handed off before that readback passes.

## Validation

The body is valid only when all of these hold. The registry applies them to every `record shift-comment` before it posts, and every reader applies them to every read, so a body the registry accepts is one a reader accepts.

1. Line 1 is `Shift record | slice <milestone> | written <timestamp>`. `<milestone>` is this shift's slice. `<timestamp>` is ISO 8601 with an explicit offset, such as `2026-11-29T14:20:00+01:00`.
2. Four field lines follow, in this order, each exactly once:
   - `Shift: <shift-id>`
   - `Active coordinator: <thread-id>`
   - `Side chat: <thread-id, or none>`
   - `Predecessor: <thread-id, or none>`
3. Three renewal lines follow, in this order, each exactly once. A record without them is invalid, so it is unreadable (see "Renewal fields"). Then at most one pending line:
   - `Generation: <n>`
   - `Generation started: <ISO 8601 with offset>`
   - `Baseline: runs <r|unknown>, items <i|unknown>`
   - `Role lanes: missing (legacy)` (optional, at most once, before any pending line). It is written only while the default branch's policy has no `Role lanes` table (`SKILL.md`, section 2, "Missing table (legacy)").
   - `Rotation pending: generation <n+1> since <ISO 8601 with offset>; triggers <list>; state <one line>` (optional)
4. Up to one handoff line may follow, at most once: `Handoff: <handoff-marker> | <soft or fenced> | <open, aborting or complete> | <ISO 8601 with offset>` (`handoff.md`). `open` is written first, and its time starts the fenced deadline. `aborting` starts an abort and `complete` ends the drain. Each copy keeps the line as it was, so the `open` time still starts the deadline. The abort's record and the takeover record remove the line. After it, at most one `Takeover complete: <thread-id> <ISO 8601 with offset>` line may follow. It is valid only when its thread id is the record's `Active coordinator`, so it can finish only the takeover of the thread it names: a line that names another thread makes the record invalid. A successor's last takeover write adds it ("Successor checks after takeover", check 6). Every later record copies it while that thread stays Active coordinator. The takeover record, and any record that changes `Active coordinator`, removes it (check 1, "Repair").
5. Then, in this order, zero or more of each of these policy and ledger lines (`Holds`, `Lanes`, `Decisions`, `Cancel` and `Asked` below, then child, PR and task lines). Absent lines mean none:
   - `Holds: <scope> | <reason> | <set by> | <date> | <release condition>`
   - `Lanes: <host> / <lane> | <verified or failed or unverified> | <ISO 8601 with offset> | <evidence>`
   - `Decisions: <shift-id>/<E-id> | <date> | <link> | <one-line summary>`
   - `Cancel: <handoff-marker> | <cancel_count before the batch>`: the fenced cancel batch (`handoff.md`, Drain, step 4).
   - `Asked: <question key> | <ISO 8601 with offset>`: the owner was asked this question (see "Owner questions").
   - `child | <task-id or none> | <launch key> | <ticket> | <host> | PR #<n or none> | <result-owner> | <state>`
   - `pr | #<n> | <result-owner> | <watching thread>`
   - `task | <old-id> -> pending | <title> | recreating`: the intent line, written before a takeover create (check 2 of "Successor checks after takeover").
   - `task | <old-id> -> <new-id> | <title> | verified <fingerprint>`: the verified replacement, written before the old task is deleted (check 2, step b).
   - `task | <old-id> -> <new-id> | <title> | recreated or held`: the final takeover line. `<new-id>` is `none` when no task was created.
   - `task | <task-id> | <title> | <bound thread> | planned`: a retire plan line, written only in the final record (`rotation.md`, "Slice complete: retire", step 3a). It is the audit of the plan. Nothing is deleted for it until the retire is accepted, and the teardown (step 4c) reads the host listing and the registry's `kept_tasks`, not this line, so it resumes without the record.
6. One optional final line may follow, at most once. Only the final record of a shift writes it (`rotation.md`, "Slice complete: retire", step 3b):
   - `Shift ended: <ISO 8601 with offset>`

   A record with this line means the shift is ending: readers run "Slice complete: retire" from step 1, and tear down only once the registry shows `retired`. A refused retire is followed by a record without this line. It is invalid if it also has a `Rotation pending` line.
7. Every thread id is a non-empty token with no spaces, and the shift id is either 12 lowercase hex characters or a legacy timestamp (see "The shift id" below).
8. No other line. A blank line, or any line that is not one of the forms above, makes the record invalid, and so does a line cut short. A record that was truncated mid-line therefore fails the check and is never the newest one.
9. The last line is `End of shift record`, exactly, and nothing follows it. Writers append it to every record, after the optional `Shift ended` line. It is what makes a truncation visible: a record cut short at a line boundary has no end marker, so it fails the check too, and it is never the newest one.

**Migration of records written before the end marker.** A record posted before this rule has no end marker, so it is invalid under this check and unreadable (see "Unreadable records"). The registry does not accept an unmarked body, so no new record can be posted without the marker, and a reader never accepts an unmarked record, whatever its other lines say. There is no fallback to an older record.

- A live shift whose newest record is otherwise valid, with all its renewal fields (`Generation`, `Generation started` and `Baseline`), is migrated once, and only by copying it. The active coordinator posts the copy through `playbook-registry.sh record shift-comment <host>/<owner>/<repo>#<shift-issue>`. The operator may post it instead, with `gh issue comment`, only when the coordinator cannot run that command; the registry's pins and checks then do not run, so the copy is checked by the reader alone. Either way the copy keeps every line unchanged, including every field, ledger, `child |`, `pr |`, `Holds:` and `Asked:` line, and ends with `End of shift record` as its last line. It then validates like any record and becomes the newest trusted record.
- The shift is not reset by this, and no generation or baseline changes. A copy that changes any other line is not a migration: it is a new record and must pass the check on its own. A pre-marker record without its renewal fields uses the legacy repair below instead.

The **shift id** is a short token, not a time. Generation 1 derives it once from its own thread id, the thread that posts the shift's first record: the first 12 lowercase hex characters of the SHA-256 of that thread id, `printf '%s' '<thread-id>' | sha256sum | cut -c1-12`. The start time is not in the id. It is `Generation started`, which Generation 1 sets to its record's `written` time. Thread ids are unique, so two shifts that start at the same moment get different tokens, and they share one only through a 48-bit prefix collision. A reader validates the shift id by its form: 12 lowercase hex characters, or a legacy id, which is the `written` timestamp of a shift started before this change and stays valid unchanged. Every later record of that shift copies the token unchanged, and a new shift gets a new token. Owner decisions are keyed `<shift-id>/<E-id>` (`decisions-chat.md`). A namespaced E-id already carries its shift (`owner-decisions.md`, section 4), and a legacy bare `E<n>` from an older shift never matches this one.

## Renewal fields

The renewal fields hold the generation state that `rotation.md` reads on every pass. Every record carries all three. Generation 1 writes them at shift start: `Generation: 1`, `Generation started` equal to the first record's `written` time (an ISO 8601 timestamp, never the shift id, which is a token), and `Baseline` from the thread header's counts now (`unknown` for a count the host cannot read). Every Generation 1 writer does the same, including a successor's takeover record. Only the legacy repair below sets `Generation started` to the shift id, because a legacy id is itself a timestamp.

- **Generation started is fixed within a generation.** It changes only on a commit record (an in-place renewal) or a takeover record (a fenced renewal). Re-registering the coordinator, restarting it, reading the record, a repair, or a side chat update never changes it, and neither does the shift id. A restart that moves the start is a bug, and a reader that finds one reports it.
- **Every new record copies the renewal fields of the newest trusted record unchanged.** A side chat update, a repair or a pending record therefore never resets the generation.
- A **pending record** adds `Rotation pending`, with `since` set to the time it is posted. `since` is the start of the retry and fallback clocks (`rotation.md`). Every later copy keeps that `since` unchanged, whatever its own `written` time.
- A **commit record** sets `Generation`, `Generation started` and `Baseline`, and removes `Rotation pending`.
- A **final record** copies the renewal fields, removes `Rotation pending` and adds `Shift ended`. It is posted before the retire, and a refused retire is followed by a correcting record without `Shift ended`.
- A **takeover record** (the successor's first, see below) sets `Generation: 1`, `Generation started` to its own time and `Baseline` from its own header, with no pending line. It removes the `Handoff` line and any `Takeover complete` line, and sets every `Lanes:` line to `unverified`. A new thread starts its own generation count. This is the only renewal that moves the start without a commit, and it happens only through a drain and takeover.
- An **abort record** (`handoff.md`, Abort, step 3) removes the `Handoff` line and any `Rotation pending` line. Without that second removal the 60-minute fallback would reopen the handoff the owner stopped at once. The next pass evaluates the triggers again, and if one still fires it posts a new pending record with a new `since`.

The fields keep the order above, so a successor reads the same state from the record as the predecessor did. The `Role lanes` line is not a renewal field: every new record writes it while the policy on the default branch still has no `Role lanes` table, and drops it once an owner-approved table is merged there.

## Policy and ledger lines

Holds, lanes, owner decisions and children live in the record, not in the heartbeat prompt. The heartbeat reads them on every run (`heartbeat.md`).

- **Every new record copies every policy and ledger line of the newest trusted record unchanged**, that is the renewal lines, the `Handoff` and `Takeover complete` lines, every `Holds`, `Lanes`, `Decisions`, `Cancel` and `Asked` line and every `child |`, `pr |` and `task |` line. The one exception is a `planned` task line, which only the final record carries (`rotation.md`, "Slice complete: retire", step 3a). It changes only the line it adds or updates. The exceptions are the records that "Renewal fields" names: the takeover record and any record that changes `Active coordinator` drop `Takeover complete`, and the abort record drops `Handoff` and `Rotation pending`. A side-chat update, a repair or a pending record therefore never drops a hold, a lane or a child. A record that only adds an `Asked:` line also copies `Handoff` and `Shift ended`, so a notice never ends or reopens a shift.
- A **hold** is an owner instruction that stops new dispatch inside its scope: a slice, a host, a lane, or one ticket. The heartbeat applies it on every run. It never stops PR advance or a handoff. A hold is released by a record that drops its line, and the release names the owner decision that did it.
- A **decision** line is written when the coordinator records an owner decision on the issue (`decisions-chat.md`, Answer flow, step 2), with the same date and link. The decision is still the comment on the issue.

### Open PR ledger

Every open PR the shift watches has a `pr | #<n> | <result-owner> | <watching thread>` line, whether or not a live child opened it. The first record of a shift writes one for each open PR, a record that sees a PR open adds one, and the record that sees it merge or close drops it. The result-owner and the watching thread are both the active coordinator until takeover. A handoff changes both in one record, the takeover record (see "Successor checks after takeover"), and never earlier (`handoff.md`).

### Child ledger

Every child launch is recorded in the ledger. This is the only source of child ids. A coordinator never recovers a task id from its own transcript.

- **Launch.** Before the host's launch call, post a record that copies the newest one and appends `child | none | <launch key> | <ticket> | <host> | PR #none | <result-owner> | launching`. The launch key is a new unique token, and the launch call passes it as its `clientRequestId`. It is the only link between the line and the task the host creates. When the launch returns the task id, post a record that copies the newest one and changes that line to `child | <task-id> | <launch key> | <ticket> | <host> | PR #<n or none> | <result-owner> | running`. The result-owner is the thread that reads the child's terminal result and acts on it. A probe (see "Lanes") is a child too, with ticket `probe`.
- **Completion.** When a child's terminal state is read, post a record whose line for it changes `state` to `done`, and sets the PR number when the child opened one. Settling the thread (`SKILL.md` section 4, step 6) changes `state` to `closed`.
- **States.** `launching` (the launch call is pending or was interrupted, with no task id yet), `running`, `done` (terminal state read, not yet settled), `unmatched` (a task that no line names, live until its task ends, see below), `cancelled` (the fenced rotation, `handoff.md`, a cancel, `SKILL.md` section 5, or a launch that never created a task), `closed`, and `reported` (an `unmatched` task that has ended: listed for the owner, never adopted). A line in `closed`, `cancelled` or `reported` is finished. Every other line is live.
- **Matching.** A listed task is matched to a line only by its launch key, one to one. A task with no line is `unmatched`: it is never adopted into the ledger silently. Add a `child | <task-id> | none | unknown | <host> | PR #none | <result-owner> | unmatched` line, ask the owner about it with its `U-<task-id>` question (see "Owner questions"), and leave it to the owner. Do not recover an id or a key from your own transcript. Note the gap in the next record.

### Lanes

A **lane** is one route for launching children onto a host: a host plus the provider or model route the launch uses. The shift record is an issue comment, so it never names a lane by its alias. Name the lane `<host> / <lane-key>` in every record, where `<lane-key>` is an opaque key such as `lane-1`. The coordinator-local note maps each key to its alias, and the launch uses that alias from the note. The alias is private and appears in no comment.

- **Verify before a plan.** Before a lane enters a plan, run one no-op probe on each host and lane: a child that changes nothing, reports one word, and is launched through the same path and host the plan will use. The host's lane-approval capability may be needed first (README host mapping). A probe that needs approval and is refused is `failed`. An unverified lane admits only this probe, and every other launch on it waits (`SKILL.md` section 4, step 3).
- **Record.** Read the probe's terminal state with the host's task status, then post a `Lanes:` line with `verified` or `failed`, the time from `date -Iseconds`, and the probe's task id and result as evidence.
- **Not proof elsewhere.** An "already allowed" answer from a lane-approval capability is not evidence for another host or thread. Only a probe on that host counts.
- **Successor.** A takeover record copies every `Lanes:` line with status `unverified`. No plan uses a lane until the successor's own probe on it is recorded as `verified`.

## Owner questions

A handoff raises owner questions of three kinds. Each has a key, `<shift-id>/` followed by one of these:
- `H-<old-id>`: a held task (check 2 and check 5 of "Successor checks after takeover", below).
- `U-<task-id>`: a task that no line matches (`handoff.md`, Drain, step 5b).
- `L-<launch key>`: a launch key on two listed tasks (`handoff.md`, Drain, step 5a).

- **Path.** The owner is asked through the path the guard allows in the thread's current state. An active coordinator queues the question to the side chat. A draining coordinator cannot send to the side chat (the draining guard refuses it), so it posts a `Notice |` comment on `<shift-issue>` and names the question in its wakeup report. The Notice goes as `gh issue comment -R <host>/<owner>/<repo> <shift-issue> --body "Notice | ..."`, the one shell comment the guard allows a draining coordinator. A `Notice |` comment does not start with `Shift record |`, so no reader takes it for a record.
- **Asked.** Asking and recording are two steps: ask the owner, then post a record that copies the newest one and adds `Asked: <question key> | <ISO 8601 with offset>`.
- **Retry.** A question with no `Asked:` line is unnotified. On every wake of an active thread, or of a thread whose newest record has a `Handoff` line (never a candidate), the thread asks each unnotified question again with the same key, before the branch in `SKILL.md` section 4, step 2. A repeat is harmless, because the key names the question. The candidate role never asks: it is read-only.
- **Resolution.** The question's line stays in the record while the owner decides, so the line is the hold and `Asked:` is only the notice. A question is resolved only by a record that changes or drops its line and names the owner's decision in a `Decisions:` line.

## Unreadable records

The newest trusted record decides, even when it is invalid. Never fall back to an older valid record: it may name a coordinator that has since been retired. An invalid newest record is unreadable, so:

- the side chat holds every answer and relays nothing (`decisions-chat.md`, Relay target),
- the heartbeat reports `shift record unreadable` and stops,
- the active coordinator posts a fresh, valid record as soon as it can.

## Repair

Records are never edited. A stale record names a predecessor or a retired thread as the active coordinator. To repair it, post a new record that names the right thread. Readers take the newest trusted record, so the new one supersedes the stale one. A repair that names another Active coordinator also removes any `Takeover complete` line, since that line names the thread it was written for.

## Legacy repair

A live shift whose newest record predates the renewal fields has no `Generation`, `Generation started` or `Baseline` line, so it is unreadable and the heartbeat reports `STALE HEARTBEAT`. Its active coordinator repairs it once, and only after the startup's legacy-schedule step has deleted the legacy heartbeat (`SKILL.md`, section 1, step 5; `references/heartbeat.md`, "Migration", step 1). A record that has all three renewal fields and lacks only the end marker is not repaired here: it is migrated by a copy, as "Migration of records written before the end marker" says.

- Post one record. Copy `Shift`, `Active coordinator`, `Side chat` and `Predecessor` unchanged from the newest trusted record, and copy any renewal line that record already has unchanged.
- Add only the missing renewal lines and the end marker. For generation 1 (no `Generation` line, or `Generation: 1`), `Generation: 1` and `Generation started` equal the shift id, so the age clock keeps running from the real start. A repair only meets a legacy record, whose shift id is its start timestamp, so that value is the real start. `Baseline` is `runs 0, items 0`, the legacy meaning of absent fields. The record ends with `End of shift record`. Its cost is that the thread trigger counts the thread's runs and items from zero, so a long-running thread may fire a renewal on the next pass. The shift is not reset.
- A record that names a `Generation` above 1 with no `Generation started` is not guessed. The coordinator reports it and posts nothing.
- Read the repair back with the lookup. It must validate. Then the v3 heartbeat is scheduled (`references/heartbeat.md`, "Migration", step 3).

## Successor checks after takeover

Right after `playbook-registry.sh takeover`, the successor runs these checks, in order. Each is safe to repeat. An interrupted run is finished by the takeover-unfinished branch of the gate (`SKILL.md` section 4, step 2), which reruns these checks until this thread's `Takeover complete: <thread id>` line is written (check 6).

1. **Takeover record.** Unless the newest trusted record already names this thread as Active coordinator, post a record with `Shift:` copied unchanged, `Active coordinator:` set to its own thread id, `Side chat:` copied (or `none`), `Predecessor:` set to the retired thread id, the renewal fields initialised as "Renewal fields" says, the `Handoff` and `Takeover complete` lines removed and every `Lanes:` line set to `unverified`. This record never carries a `Takeover complete` line: the predecessor's marker, if any, names the predecessor, and this takeover is not finished until check 6. Ownership transfers here, in one record: every `pr |` line that names the predecessor names the successor as owner and watcher. A newest record that already names this thread means the takeover record exists, so skip this check.
2. **Recreate, verify, then delete the scheduled tasks.** Take each scheduled task bound to the predecessor's thread, except its heartbeat (its prompt starts `Heartbeat for orchestrator thread <predecessor-id>`, and check 4 replaces it). Old and new tasks are matched by title, and no other identity is kept. The key of each task is its old id and its title. Before any create, list the tasks with that title. The keys a run visits are the union of two sets: every scheduled task bound to the predecessor's thread that is still listed, and every key in the newest record with a `task |` line that is `pending` or `verified` and has no `recreated` or `held` line. The second set matters because a run that deleted an old task and stopped before its `recreated` line no longer lists that task, so only its ledger line still names it. Each run reads the listing and the key's line, so an interrupted run resumes at the first step that is not done. The listing and the line decide the step:
   - No line for the key, and the listing shows exactly the old task: **fresh**. Write the intent line, then run a to c.
   - `pending` (the intent line), and the listing shows exactly the old task: the create never ran. Run a to c.
   - `pending`, and the listing shows the old task and one successor-bound task with that title: the create ran and the delete did not. Run b, then c.
   - `verified`, and the listing shows the old task and the new task: the verify is done. Check the new task against the fingerprint on its line, then run c.
   - `verified`, and the listing shows only the new task: the delete ran. Write the `recreated` line with that task's id, once its readback matches the fingerprint on its line.
   - `verified`, and the recorded `<new-id>` is not listed, with or without the old task: conflict. A listed old task stays in place.
   - `pending`, and the old task is not listed: conflict. The old task went without a verified replacement.
   - A `recreated` or `held` line: finished, skip the key.
   - Anything else, including a successor-bound task with that title and no intent line (a fresh run did not create it): conflict. A `pending` line with the new task and no old one is a conflict too. A `verified` line whose fingerprint does not match the new task is a conflict as well.

   A check of the new task, on every step that reads it, covers its `<new-id>` from the line, its binding to the successor, its title, and the fingerprint on the line. A `pending` line has no id or fingerprint yet, so the id is the one successor-bound task with that title in the listing, and the check is against the old task as the listing shows it.

   Each intent line is `task | <old-id> -> pending | <title> | recreating`, and it is the durable proof that this run started the create. A successor-bound task with that title is the successor's own recreate only under an intent line.

   a. **Recreate.** A fresh key first writes its intent line, in a record of its own. Create a task bound to the successor's own thread, with the same title, prompt and schedule. A create that fails is a conflict.
   b. **Verify, then persist.** List the scheduled tasks again and read the new one back: it must show the same title, prompt and schedule, bound to the successor. A mismatch is a conflict. On a `pending` key the replacement is not yet on the line, so it is the one successor-bound task with that title, and the old task must still be listed: the replacement's title, binding, prompt and schedule are checked against that old task as listed. The expected old and new pair, the old task bound to the predecessor and the new task bound to the successor, is not a duplicate. Only a third task with that title, beyond that pair, is a duplicate, and it holds the key. Then update the key's intent line to `task | <old-id> -> <new-id> | <title> | verified <fingerprint>`, in a record of its own, before anything is deleted. The fingerprint is `sha256:` followed by the SHA-256 of the old task's prompt, a newline and its schedule, as the listing shows them. A resume that finds the old task gone checks the new task against this line, which is why the line is written first.
   c. **Delete.** Only after b passes, delete the old task. Its `verified` line is already posted, so a rerun after this delete can still check the new task.
   Write one `task | <old-id> -> <new-id> | <title> | recreated` line per task, after step c, in the takeover record or a record right after it.

   **Conflict: hold.** A duplicate title (more than one task with that title in a listing), a readback mismatch or failure, or a create or delete failure holds that task. The old and new pair under an intent line is the expected shape of an interrupted run, not a duplicate, so only a task with that title beyond that pair holds the key. The successor leaves the old task in place, does not retry it, and writes `task | <old-id> -> <new-id> | <title> | held`, where `<new-id>` is the id of the successor-bound task with that title if the listing shows one (a failed delete leaves both ids), and `none` otherwise. The retire passes both ids to the registry as `--keep-task`, and the teardown never deletes them (`rotation.md`, "Slice complete: retire", steps 3c and 4c). The owner is asked about the hold, and asked again on later wakes until its `Asked:` line exists (check 5, "Owner questions"). A held line does not block the takeover. A rerun of this check skips any task whose line is `recreated` or `held`, so a held task is never recreated again. A failed listing leaves this check unfinished, and the gate reruns it.
3. **Read it back, then reconcile.** Run the lookup. It must validate and name the successor; if it names another thread, stop and report the record as contested. A failed lookup, or a record that does not validate, stops the successor's checks and is reported. Then hold a watch on each `pr |` line that names the successor, drop the others, and read each watched PR.
4. **Check the heartbeat.** A heartbeat bound to the successor's own thread id must exist. If the scheduled-task listing cannot be read, the check is unknown: stop and report it, and schedule nothing blind. If none is bound, schedule one now (`heartbeat.md`). The predecessor's heartbeat stops on its next run, because its record no longer names that thread, and the predecessor deletes it at retirement.
5. **Notify the side chat.** Queue `Relay target is now <successor-thread-id>; resolve it from the newest Shift record.` When check 2 wrote `task |` lines, add each one to the notice, and ask the owner once about each `held` line, with its `H-<old-id>` question (see "Owner questions"). Record its `Asked:` line once the notice is queued. The side chat re-sends any unacknowledged answers when it runs (`decisions-chat.md`, Acknowledgement).
6. **Takeover complete.** Last, after check 5, post a record that copies the newest one and adds `Takeover complete: <this thread id> <ISO 8601 with offset>`. It is the final write of the takeover. Until a record names this thread as Active coordinator and carries that line, the newest record does not show this takeover finished, so the gate (`SKILL.md` section 4, step 2) reruns these checks. A rerun changes nothing that a finished check already did, because every check is keyed.
