---
name: council-review
description: Run a council of independent reviewers on a major architecture, security boundary, policy or proposal change. The seats work blind first, then discuss, then converge on a consensus backed by evidence. Use for high-impact design decisions only, not for routine PR review (that is blind-review).
---

# Council Review

Use a council only for high-impact proposals: architecture shifts, security boundaries and policy changes. Never use it for small edits, typos or mechanical refactors. Routine PR review is `blind-review`.

## Seats and roles

- **Seats are approved by the owner.** Use only the models and efforts the owner approved, and the guard enforces that. Do not add a seat, or change a seat's model or effort, without the owner's approval. Seats from different model families catch different mistakes, so mix families where the owner allows it.
- **Moderator.** Runs the council. It starts each round, relays the seats' text to each other, keeps the record and writes the summary. It does not decide the outcome alone.
- **Critic.** One seat whose job is to attack the emerging consensus: find the weakest claim, the missing case and the cheapest way the proposal fails.

## Rounds

1. **Blind round.** Every seat gets the goal, the constraints, the non-goals, and the artifact at a named revision. Nothing else. No other seat's output, no moderator opinion, no hint of the expected answer. Each seat returns its findings alone.
2. **Discussion.** The moderator passes each seat the other seats' findings, attributed by name. Each seat agrees, disagrees with a reason, refines, or asks a named seat a question.
3. **Consensus.** Each seat answers the questions addressed to it and returns its final findings and verdict.

Keep the relayed text in the moderator's own working notes and delete it when the summary is written.

## Evidence and triage

- Never adopt a finding because a seat raised it. Check each factual claim against the code, the docs or the live system first.
- A blocking finding needs evidence: a probe, a failing test, or a named call path with concrete inputs and the wrong result. Without it, it is an open question. Agreement is not evidence: one executable check outweighs any number of seats that agree.
- Reject speculative or out-of-scope points with a short factual reason. Do not reject a blocking finding as out of scope; take a scope objection to the owner.
- Revisions start a new round on the revised artifact. Every seat re-checks the changed parts, and the moderator confirms that each earlier blocking finding is resolved.

## Stopping

Stop when every seat returns consensus on the current revision. Stop also when a round adds no new points. Then escalate what is still open. Do not record a silent consensus: a seat that is silent or did not run is not agreement.

## Summary

The moderator's summary lists:

- the seats, with their models and efforts;
- each seat's final verdict;
- the defects found and how each was resolved;
- the findings rejected, with reasons;
- the open questions and the decisions the owner must make, as short questions in the decisions chat.

A council verdict is not owner acceptance. Present the owner's decisions only in the owner's own recorded words. For a UI change, include the `browser-verify` evidence on the exact build.
