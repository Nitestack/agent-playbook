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
   - the exact diff or draft document at a named revision (commit or snapshot digest), and the repository context it needs,
   - a rubric on the `blind-review` scale (`blind-review` section 4b): `HIGH` / `MED` / `LOW` / `NIT`. This replaces the old `CRITICAL` / `HIGH` / `MEDIUM` scale (`CRITICAL` is `HIGH`, `MEDIUM` is `MED`). Each blocking finding has a location (`file:line` or section), a concrete failure scenario, a missing proof or a contradiction. Verdict: `CONSENSUS` (no open finding at or above the bar) or `REVISE`,
   - the line `Severity bar: <HIGH|MED|LOW> (source: <policy path@default-branch sha | owner decision id | default>)`. The judge resolves it as `blind-review` section 1 does: the default-branch policy, then a recorded owner decision, then `MED`. Seats apply the brief's value and copy the line into their verdict. A verdict whose line differs is rejected,
   - from cycle 2 on, the cycle number and the prior blocking findings (section 3.6).
4. Run the panel as a relayed discussion (section 1a). In round 1 keep reviewers blind to each other's output, to avoid groupthink.

## 1a. Relayed Discussion (Host-Independent)
Seats exchange positions only through the judge. Seats never share a directory or read each other's files, so they can run on different hosts or providers. In R2 the judge pastes every other seat's R1 text, attributed by name, into each seat's brief. In R3 it pastes all R2 text, including the `@name: …` questions addressed to that seat. Each seat reads only the text it was sent and the artifact at the cycle's revision, from its own copy.
- **R1, blind:** the brief and the artifact only. The seat returns its findings as text.
- **R2, discussion:** the seat returns agree / disagree with a reason / refine, new findings, and questions to members by name.
- **R3, consensus:** the seat answers the questions addressed to it and returns its endorsed findings (deduplicated, with severity) and its final verdict.
- The judge keeps the relayed text in one temporary file on its own host, triages R3 with section 2, writes the council summary and deletes the file. Keep only the sanitized summary.

## 1b. Independence: Give as Little Context as Possible
- Start every reviewer cold: no orchestrator transcript, no earlier conclusions, no hint of what the judge expects or prefers, no author self-assessment.
- The brief names what to check, not what to find. Let reviewers read the artifact themselves instead of summarizing it for them.
- Different model families are welcome when configured, but independence comes from cold, read-only contexts first.

## 2. Evidence-Based Triage (Anti-Sycophancy)
- Never adopt a finding just because a reviewer raised it.
- Check every factual claim against the live code, docs, APIs or host state before editing.
- Reject speculative or out-of-scope suggestions with a short factual reason.
- A finding below the bar is recorded as non-blocking. A finding without a location cannot block: locate it or drop it.

## 3. Bounded Convergence
1. Apply all validated fixes in one revised artifact. Record what changed and what was rejected, with reasons.
2. Stop when every seat in the owner-approved panel returns `CONSENSUS` in the current cycle, which usually takes two or three rounds. A reduced quorum counts only when the owner has accepted it under section 3a. Until then, the council does not reach consensus.
3. If a real trade-off remains (scope, UX, credentials, cost or policy), stop debating. Escalate a numbered decision list to the owner, with a `(Recommended)` default for each item.
4. **Revisions start a new cycle.** R1–R3 are pinned to one artifact revision. When the artifact is revised, verify the revised artifact with a **fresh cycle** on a fresh board of cold seats. The brief may name the changed sections as the focus. Do not carry relayed text across cycles.
5. **Cycle cap.** A cycle starts when a board launches on a new artifact revision. A blocked seat re-run on the same revision is not a new cycle. Before launching cycle N, check N against the cap: **3 by default**, or the value the repo's policy sets for councils (`docs/review-policy.md`, read from the default branch), or another number the owner sets by a recorded owner decision (E-id). If N is past the cap, launch nothing and escalate to the owner with:
   - the cycle count and the blocking findings per cycle by severity,
   - the trend: converging, flat or diverging,
   - the open `HIGH` findings with their locations,
   - options with their consequences: accept the remaining `MED` and `LOW` findings with a recorded reason, descope, split, change the bar, or close.
   The default when unanswered is **HOLD**: the proposal is not adopted and no new cycle starts. Never default to continue. A scope cut, split or bar change needs its E-id recorded before the cycle that applies it.
6. **From cycle 2, fix the whole class.** The fix pass that produces cycle N (N ≥ 2) targets the defect class of each prior blocking finding, not only its instance. Sweep the whole artifact for sibling sites of the same defect (same pattern, section or claim family), fix them in the same revision, and name the sweep in the summary. The new board's brief lists the prior blocking findings. Each seat confirms each one resolved, with evidence from the revised artifact, or refutes it, and then looks for new defects. The list is a checklist to verify, not a conclusion to adopt.

## 3a. A Seat That Cannot Run
A seat can fail to run: quota exhausted, an outage, an expired login. Record it, then stop:
1. Write `BLOCKED <seat>: <reason>, <ISO 8601 time with offset>` in the judge's record and in the summary.
2. **Never substitute a model silently.** Do not hand the seat's brief to another model, provider or seat.
3. Escalate it as an owner decision: replace the seat, or accept a reduced quorum. Name the seat and the reason. Until the owner answers, the council does not reach consensus on a reduced panel.

## 4. Deliverable
A short council summary: the cycles run and the cap, the `Severity bar:` line used, each reviewer's final verdict, the key defects found and resolved (with the class sweep), the rejected findings with reasons, any blocked seats with their reasons and the owner's choice, and the open owner decisions.
