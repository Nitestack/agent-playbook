# Owner Decisions Side Chat

Read this when an owner decision first blocks a slice, and when you relay an owner's answer. `SKILL.md` section 4a is the summary.

## Purpose

Owner decisions live in **one separate chat per shift**. The main orchestrator thread stays readable for dispatch, PR state and child results. The main thread never asks the owner a decision question itself. It points the owner to the side chat.

## When

- Create the side chat the first time an owner decision blocks a slice. Create it with the host's thread-launch capability, with no workspace write. Its launch message names the shift-record issue, `<shift-issue>`. Record its thread id in a new shift record comment on that issue (`SKILL.md` section 1, step 5). Never write it into a heartbeat prompt.
- Reuse it for the whole shift. Do not open a second one for a second decision.
- It is not enrolled as a coordinator, does not run the startup, and never dispatches, merges or edits.

## Question shape

Each question has an id, `E1`, `E2`, and so on, unique within the shift. Each question gives:

1. **Summary:** the decision in one or two plain sentences.
2. **Found:** what was measured or observed, with the numbers or the exact behaviour.
3. **Why it matters:** what each path costs or changes for the owner.
4. **Options:** two or three, each with its pros and cons.
5. **Recommendation:** one option marked `(Recommended)`, with the reason.
6. **Source:** the issue or PR link.
7. **Stays blocked:** the slices or tickets that wait for this answer.

Send at most three questions per message, so the owner can keep up. Send the rest in later messages.

## Answer flow

1. The owner answers in the side chat. The side chat relays the owner's **exact words**, keyed by E-id, as a queued message to the active coordinator named in the newest shift record. It does not paraphrase.
2. The main thread records the decision as a comment on the linked issue with `gh issue comment`: the E-id, the owner's exact words, and a timestamp from `date -Iseconds` (ISO 8601 with an explicit offset). The coordinator guard allows `gh issue comment` and does not allow `gh pr comment`, so the issue is the record even when the decision concerns a PR.
3. The main thread unblocks only what that decision allows.

## Relay target

The side chat has no fixed coordinator. Before each relay it reads the newest shift record on `<shift-issue>` with `gh issue view`, a read-only call, and relays to the active coordinator that record names. If the record cannot be read, it holds the answer, does not relay it, and tells the owner so. When a rotation posts a new record, the successor's queued message is only a notice: the record decides the target.

Binding rules:

- An answer binds only its own E-id. A "yes" to E3 does not answer E4.
- A blanket acceptance ("ok for everything", "accept all recommendations") counts only when the owner says so explicitly. A bare "ok" to a message with several questions binds none of them. The side chat asks which E-ids it covers.
- If the owner asks a counter-question, the side chat answers it and the item stays open. Nothing relays as a decision until the owner actually answers.

## Open list

The side chat keeps one `Open:` line, rewritten with each message. It lists the open E-ids and the slice each one blocks. The heartbeat reads that line through the side-chat id in the shift record, so the list never has to be copied into a prompt.

## Cleanup

When every E-id is closed and the shift ends, settle the side chat. Use the host's thread-settle capability (on T3 Code, `t3_thread_organize`). A shift that renews in place keeps the side chat open. A rotated shift keeps the same side chat, and the successor's new shift record names it.
