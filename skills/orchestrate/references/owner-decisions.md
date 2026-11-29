# Owner Decisions: Which Questions, Verbatim Relay, Interpretations, Numbering

Read this before you ask the owner a decision, relay an owner's answer, or assign an E-id. `SKILL.md` section 4a is the summary, and `decisions-chat.md` covers the side chat's mechanics. These rules bind the coordinator, the side chat, and every helper or subagent that relays a decision.

## 1. Ask only real decisions

- Ask only when the answer changes what happens next and no source answers it.
- Before you ask, check the proposal, the linked issue, the docs and the reviewer policy. If one of them answers the question, decide it yourself and cite the source (a file path at a commit, an issue, or a comment URL). Record the decision and its source as a comment on the record issue, which is `<shift-issue>` (`decisions-chat.md`, Answer flow).
- Routine dispatch (order, host, child type, anything a policy row already sets) is never a question.

## 2. Silence is not consent

- An unanswered change stays on HOLD. A change is any edit to a PR, the policy, the severity bar, the scope, or a lane.
- Never write a line that takes a default for a change while the owner is silent. Any wording that takes the recommendation on silence is forbidden on changes.
- A default applies only where the policy defines it, and only for a reversible item outside scope. Defaults the policy already sets: the round-cap HOLD (`rebase-and-fix` section 2b), the `MED` bar when the policy's `Severity bar:` line is absent (`blind-review` section 4b), and a closed gate for an unavailable reviewer (`review-policy.template.md`).
- `(Recommended)` marks the option the coordinator would choose. It is advice, never a default applied on silence.

## 3. Options the owner can choose

- Offer only paths that the coordinator or a worker can carry out. Never offer manual owner work (editing, pushing, running commands, reviewing code) as an option.
- If the only remaining path is manual, the item stays HOLD and the question states the blocker.

## 4. E-ids are namespaced by shift

- Each shift's owner decisions side chat allocates ids only in its own namespace: `E-<shift>-<n>`. `<shift>` is the shift id from the shift record, and `<n>` counts from 1 within that chat. Example: `E-3f9a0c71b2e4-3` is the third id of the shift whose token is `3f9a0c71b2e4` (`shift-record.md`, "The shift id"). Parse `<n>` as the digits after the last hyphen.
- Two chats never share a namespace, so two chats can never produce the same id and no cross-chat lock is needed. Within one chat, requests are served one at a time.
- Bare `E<n>` ids assigned before this change are legacy ids. They stay valid and keep their meaning, and no new bare id is assigned.
- The project's decision ledger, the issue named by the `Decision ledger:` line of the handbook (`bootstrap-repo`, `orchestration.template.md`), lists the ids of every namespace, legacy ids included. Each side chat writes only the lines of its own namespace.
- The side chat's record is the ledger: its `E-ledger |` comments on that issue. It keeps no other counter, so a restarted side chat resumes from the ledger.
- Procedure, run by the side chat for each request:
  1. Read the full comment list of the ledger issue (`gh issue view <decision-ledger> --json comments`). Keep the comments whose author is in the handbook's `Shift record authors:` list and whose first line starts with `E-ledger |`.
  2. Take `<n>` as one more than the highest `<n>` among the kept ids in this chat's namespace (`E-<shift-id>-`), or `1` when there is none. Legacy ids and other namespaces do not count. That id is reserved for the request.
  3. Post one comment: `E-ledger | E-<shift>-<n> | shift <shift-id> | <ISO 8601 with offset>`. Never edit a ledger comment.
  4. Only after that comment is posted, return the reserved id to the requester. If the post fails, nothing is reserved and nothing is returned, and the next request starts again at step 1. An id that was once assigned is never reused.
- The requester posts no question that carries an E-id until the reserved id is returned to it (`references/decisions-chat.md`, Allocation). An agent with no GitHub write access makes its request through the coordinator, which forwards it. Only the side chat posts ledger lines for its namespace.
- The record key for a decision stays `<shift-id>/<E-id>` (`decisions-chat.md`, Answer flow), so records written before this change still match.

## 5. Relay the owner's words verbatim

- Relay each decision as the owner's exact words in double quotes, then its source: the side-chat thread id and message position, or the comment URL. Example: `E3 (owner, verbatim; source: <thread-id> message 4): "use the cache"`.
- Relay nothing the owner did not say. Do not turn a quote into a broader rule. A decision applies as quoted, and only to its own E-id.

## 6. Interpretations are not rules

- Any reading, addition, default or clause the owner did not say is marked `Interpretation (unconfirmed):` and sits beside the quote it reads.
- An unconfirmed interpretation is not applied as a rule. It applies only after the owner confirms it in their own quoted words, with its own E-id.
- This applies to every agent that relays a decision: the coordinator, the side chat, helpers and subagents.

## 7. What a decision put to the owner lists

- For each option, list the capabilities it gains and the risks it carries or removes. Each item cites its source: an issue, a PR comment URL, a file path at a commit, or test output.
- Report each risk at the size the source shows. A risk found later goes to the owner as a correction, with its source, before the decision is applied.

## 8. Owner acceptance is the owner's words

- A reviewer verdict, a council verdict and a UI verdict are not owner acceptance. Never present one as acceptance.
- Owner acceptance is the owner's own quoted words, bound to an E-id (or an explicit blanket statement under `decisions-chat.md`, Binding rules), with its source.
