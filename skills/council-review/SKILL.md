---
name: council-review
description: Run a structured council of independent reviewers on a major architecture, security boundary, policy or proposal change, then converge on a consensus with evidence. Use for high-impact design decisions only, not for routine PR review (that is blind-review).
---

# Council Review Protocol

Use this for high-impact proposals, architecture shifts, security boundaries and policy changes. Never use it for small edits, typos or mechanical refactors. Routine PR review is `blind-review`.

## 1. Independent Panel
1. Act as the critical judge. Never a passive secretary.
2. Spawn reviewers with fresh context and read-only access to the artifact. **Single-provider default:** every reviewer can come from the one provider the project already uses. Cross-family reviewers are opt-in: use them only when the project has configured a second provider. A project with one subscription must still get a full council.
3. Give each reviewer only:
   - the goal, the hard constraints and the non-goals,
   - the exact diff or draft document, and the repository context it needs,
   - a rubric: `CRITICAL` / `HIGH` / `MEDIUM` findings, each with a concrete failure scenario, a missing proof or a contradiction, plus an explicit `CONSENSUS` or `REVISE` verdict.
4. Run the panel as a discussion on a shared temporary board (section 1a). In round 1 keep reviewers blind to each other's output, to avoid groupthink.

## 1a. Shared Temporary Board (All-to-All Discussion)
A council is a discussion, not parallel monologues: every reviewer reads and answers every other reviewer.
1. Create a temporary board directory outside the repository (`board=$(mktemp -d)`). Put one `BRIEF.md` there: goal, constraints, non-goals, artifact paths, rubric, member names and the round protocol. Nothing else.
2. Give every reviewer the board path and its own name. Each reviewer writes only its own round files on the board; the artifact under review stays read-only to everyone.
3. Rounds:
   - **R1, blind:** each reviewer reads only `BRIEF.md` and the artifact, never another member's files, and writes `r1-<name>.md`.
   - **R2, discussion:** each reviewer reads all `r1-*.md`, verifies the others' findings against the artifact and writes `r2-<name>.md`: agree / disagree with a reason / refine, new findings, and questions addressed to members by name (`@name: …`).
   - **R3, consensus:** each reviewer reads all `r2-*.md`, answers the questions addressed to it and writes `r3-<name>.md` with its endorsed findings (deduplicated, with severity) and its final verdict.
4. The judge triages the R3 files with section 2 below, writes the council summary, then deletes the board. Keep only the sanitized council summary.

## 1b. Independence: Give as Little Context as Possible
- Start every reviewer cold: no orchestrator transcript, no earlier conclusions, no hint of what the judge expects or prefers, no author self-assessment.
- The brief names what to check, not what to find. Let reviewers read the artifact themselves instead of summarizing it for them.
- Different model families are welcome when configured, but independence comes from cold, read-only contexts first.

## 2. Evidence-Based Triage (Anti-Sycophancy)
- Never adopt a finding just because a reviewer raised it.
- Check every factual claim against the live code, docs, APIs or host state before editing.
- Reject speculative or out-of-scope suggestions with a short factual reason.

## 3. Bounded Convergence
1. Apply all validated fixes in one revised artifact. Record what changed and what was rejected, with reasons.
2. Stop when every seat in the owner-approved panel returns `CONSENSUS` within the current board, which usually takes two or three rounds. A reduced quorum counts only when the owner has accepted it under section 3a. Until then, the council does not reach consensus.
3. If a real trade-off remains (scope, UX, credentials, cost or policy), stop debating. Escalate a numbered decision list to the owner, with a `(Recommended)` default for each item.
4. **Revisions start a new cycle.** R1–R3 are pinned to one artifact revision. When the artifact is revised, verify the revised artifact with a **fresh cycle on a fresh board**. The new brief may name the changed sections as the focus, but reviewers still start cold. Do not carry round files across revisions.

## 3a. A Seat That Cannot Run
A seat can fail to run: quota exhausted, an outage, an expired login. Record it, then stop:
1. Write `BLOCKED <seat>: <reason>, <ISO 8601 time with offset>` on the board and in the summary.
2. **Never substitute a model silently.** Do not hand the seat's brief to another model, provider or seat.
3. Escalate it as an owner decision: replace the seat, or accept a reduced quorum. Name the seat and the reason. Until the owner answers, the council does not reach consensus on a reduced panel.

## 4. Deliverable
A short council summary: each reviewer's final verdict, the key defects found and resolved, the rejected findings with reasons, any blocked seats with their reasons and the owner's choice, and the open owner decisions.
