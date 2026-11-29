# Owner Decisions Side Chat

Read this when an owner decision first blocks a slice, and when you relay an owner's answer. `SKILL.md` section 4a is the summary.

## Purpose

Owner decisions live in **one separate chat per shift**. The main orchestrator thread stays readable for dispatch, PR state and child results. The main thread never asks the owner a decision question itself. It points the owner to the side chat.

## When

- Create the side chat the first time an owner decision blocks a slice. Create it with the host's thread-launch capability, with no workspace write. Its launch message names the shift-record issue, `<shift-issue>`, the slice and the trusted authors, so its lookup works from its first run. Record its thread id in a new shift record comment on that issue (`SKILL.md` section 1, step 6). Never write it into a heartbeat prompt.
- Create it as a normal persistent thread with the host's thread-launch capability (`t3_thread_launch` on T3 Code), never as an ephemeral side panel or `/side`, which the host deletes when unused.
- Reuse it for the whole shift. Do not open a second one for a second decision.
- It is not enrolled as a coordinator, does not run the startup, and never dispatches, merges or edits.

## Question shape

Each question has an id in this chat's namespace, `E-<shift>-<n>`, unique across the project (`owner-decisions.md`, section 4). The side chat reserves it on the ledger before the question is posted (Allocation below). Each question gives:

1. **Summary:** the decision in one or two plain sentences.
2. **Found:** what was measured or observed, with the numbers or the exact behaviour.
3. **Why it matters:** what each path costs or changes for the owner, and the capabilities or risks it gains or loses, each with its source (`owner-decisions.md`, section 7).
4. **Options:** two or three, each with its pros and cons. Never offer manual owner work as an option (`owner-decisions.md`, section 3).
5. **Recommendation:** one option marked `(Recommended)`, with the reason.
6. **Source:** the issue or PR link.
7. **Stays blocked:** the slices or tickets that wait for this answer.

Send at most three questions per message, so the owner can keep up. Send the rest in later messages.

## Allocation

This chat allocates the ids of its own namespace (`owner-decisions.md`, section 4). No other agent picks one, and no lock spans chats, because no two chats share a namespace.
- To ask a question, the coordinator sends the side chat a queued request: `Allocate <request-id> | slice <slice> | <one-line summary>`.
- The side chat runs the allocation procedure, posts the ledger line, and only then sends a queued message to the active coordinator named in the newest trusted shift record: `E-<shift>-<n> reserved for <request-id>`.
- The coordinator posts no question that carries an E-id until that reply names the id. While no reply has arrived, the question waits and takes no number.
- The side chat handles requests one at a time, in the order received, so two requests never receive the same id.

## Answer flow

1. The owner answers in the side chat. The side chat adds the answer to `Unacked:`, with the owner's exact words and their source, before it relays anything. It then relays the owner's **exact words**, keyed by E-id and with the record issue stored for that E-id (`<shift-issue>` on a first relay), as a queued message to the active coordinator named in the newest trusted shift record (`references/shift-record.md`). It does not paraphrase: it quotes the words in double quotes with their source, and marks any reading of its own as `Interpretation (unconfirmed):` (`owner-decisions.md`, sections 5 and 6). The answer stays in `Unacked:` until the Acknowledgement check below passes.
2. The main thread records the decision as a comment on the **record issue**, which is always `<shift-issue>`, even when the question's Source line names another issue or a PR (the Source line is quoted in the comment). The comment's first line is `Decision <shift-id>/<E-id> recorded | <timestamp>`, where `<shift-id>` is the shift id from the newest trusted shift record (`references/shift-record.md`), and the timestamp comes from `date -Iseconds` (ISO 8601 with an explicit offset). The next lines carry the E-id's exact words and their source (the side-chat thread id and message position, or the comment URL). Before posting, run the record check below, on `<shift-issue>` and on the record issue the relay names, and skip the post if it finds the comment, so a re-sent answer is recorded once. Post it with `gh issue comment -R <host>/<owner>/<repo> <shift-issue> --body "<comment>"`. The coordinator guard allows a coordinator's shell comment only on its pinned host, repo and shift issue, and refuses `gh pr comment`. The coordinator then adds a `Decisions:` line for it to the shift record (`shift-record.md`, "Policy and ledger lines"), so the next run and any successor see it.
3. The main thread unblocks only what that decision allows.

**Record check.** One test, used by both the coordinator (step 2) and the side chat (Acknowledgement): a comment by a trusted author (the login filter in `references/shift-record.md`, Trusted authors), whose first line starts with `Decision <shift-id>/<E-id> recorded |`. It is looked for on `<shift-issue>`, and also, for an E-id that is still unacknowledged, on the record issue stored with that E-id. An answer recorded before an upgrade may sit on the issue its Source line names, so that issue is read too. A match on either issue acknowledges the E-id. Read each issue with the repository named: `gh issue view -R <host>/<owner>/<repo> <issue> --json comments`, filtered by that author list. Every new write goes to `<shift-issue>`; a stored record issue is only read.

## Acknowledgement

A relay is not a record. The coordinator can be retired after it receives an answer and before it records it, so the side chat keeps every answer unacknowledged until the record exists.

- The side chat keeps an `Unacked:` line (see Open list). For each E-id in it, the side chat stores the owner's exact words, the quote's source (the side-chat thread id and message position) and the record issue.
- An E-id is acknowledged when the Record check passes for it.
- On every side-chat run, in this order:
  1. Read the newest trusted shift record. Its shift id qualifies every E-id.
  2. Drop each E-id in `Unacked:` that the Record check now acknowledges.
  3. Re-send every remaining one, with its E-id, its exact words and their source, and its stored record issue, to the active coordinator that record names, as a queued message. Resolve that target on each run; keep no target in `Unacked:`.
- A side-chat run starts on any owner message and on any queued notice from the coordinator. The heartbeat queues a run whenever `Unacked:` lists an E-id (`bootstrap-repo`, `heartbeat.template.md`, step 6), so an answer held across a takeover is re-sent within one heartbeat.

Re-sending is safe. The coordinator runs the Record check before it posts a `Decision` comment, so a duplicate post never happens.

## Relay target

The side chat has no fixed coordinator. Before each relay it reads the newest trusted shift record on `<shift-issue>` (lookup and validation in `references/shift-record.md`) and relays to the active coordinator that record names. If the record is unreadable, it holds the answer in `Unacked:`, does not relay it, and tells the owner so. When a rotation posts a new record, the successor's queued message is only a notice: the record decides the target.

Binding rules:

- An answer binds only its own E-id. A "yes" to E3 does not answer E4.
- A blanket acceptance ("ok for everything", "accept all recommendations") counts only when the owner says so explicitly. A bare "ok" to a message with several questions binds none of them. The side chat asks which E-ids it covers.
- If the owner asks a counter-question, the side chat answers it and the item stays open. Nothing relays as a decision until the owner actually answers.

## Open list

The side chat keeps two lines, rewritten with each message:

- `Open:` lists the open E-ids and the slice each one blocks.
- `Unacked:` lists each answered E-id that the Record check does not acknowledge yet. That covers answers held before their first relay and answers already relayed, with the record issue and the quote's source for each. It is `none` when every answer is acknowledged.

The heartbeat reads both lines through the side-chat id in the shift record, so the lists never have to be copied into a prompt.

## Cleanup

When every E-id is closed and the shift ends, settle the side chat. Use the host's thread-settle capability (on T3 Code, `t3_thread_organize`). A shift that renews in place keeps the side chat open. A rotated shift keeps the same side chat, and the successor's new shift record names it.
