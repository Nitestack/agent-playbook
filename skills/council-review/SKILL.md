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
   - the line `Severity bar: <HIGH|MED|LOW> (source: <policy path@default-branch sha | owner decision id | default>)`. The judge resolves it as `blind-review` section 1 does. A recorded owner decision overrides the review policy (`docs/review-policy.md`, read from the default branch). The policy's `Severity bar` line applies only when no decision sets the bar, and the default `MED` applies only when neither sets one. Seats apply the brief's value and copy the line into their verdict. A verdict whose line differs is rejected,
   - from cycle 2 on, the cumulative cycle number (section 3.5) and the prior blocking findings (section 3.6).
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
- Reject speculative or out-of-scope suggestions with a short factual reason. A HIGH is never rejected as speculative or out of scope: it is rejected only when the live artifact refutes its failure scenario, and the record cites that evidence. A scope objection to a HIGH goes to the owner as a scope decision (section 3.5, item 5).
- A finding below the bar is recorded as non-blocking. A finding without a location cannot block: locate it or drop it.

## 3. Bounded Convergence
1. Apply all validated fixes in one revised artifact. Record what changed and what was rejected, with reasons.
2. Stop when every seat in the owner-approved panel returns `CONSENSUS` in the current cycle, which usually takes two or three rounds. A reduced quorum counts only when the owner has accepted it under section 3a. Until then, the council does not reach consensus. A HIGH that an E-id accepts or defers (section 3.5, item 5, route b) is closed for consensus and stays listed as a known open risk in the summary. An E-id that only orders a fix or a scope cut does not close it: the HIGH blocks consensus until a fresh cycle verifies the result (route a).
3. If a real trade-off remains (scope, UX, credentials, cost or policy), stop debating. Escalate a numbered decision list to the owner, with a `(Recommended)` default for each item. **HOLD** until the owner answers. For a HIGH, the default is one of the HIGH dispositions in section 3.5, item 5.
4. **Revisions start a new cycle.** R1–R3 are pinned to one artifact revision. When the artifact is revised, verify the revised artifact with a **fresh cycle** on a fresh board of cold seats. The brief may name the changed sections as the focus, but a changed-sections board is still a cycle and is counted under item 5. Do not carry relayed text across cycles.
5. **Cycle cap, counted per proposal.** The judge owns the count and records it in the council record. It is cumulative for one proposal across all its revisions and delta reviews: the first board is cycle 1, and every later board on a revised artifact takes the next number. A changed-sections review never restarts at cycle 1, and a seat cannot set or reset the count. A cycle starts when a board launches on a new artifact revision. A blocked seat re-run on the same revision is not a new cycle. Before launching cycle N, check N against the cap: **3 by default**, or the value the repo's policy sets for councils (`docs/review-policy.md`, read from the default branch). A recorded owner decision (E-id) overrides the policy value, and the default 3 applies only when neither sets one. If N is past the cap, launch nothing and escalate to the owner with:
   - the cumulative cycle count, the blocking findings per cycle by severity, and the trend: converging, flat or diverging,
   - a numbered decision list with one item per open finding at or above the bar. Each item states its location and severity, and has a `(Recommended)` disposition. For a MED or LOW finding the disposition is `fix`, `follow-up issue` or `accept` (with a recorded reason). For a HIGH finding it is `fix`, `remove the affected scope` or `HOLD/close` the proposal. The judge never recommends `accept` or `follow-up issue` for a HIGH. A scope removal is a scope cut, so its E-id is recorded before the revision, and the revision is verified by a new cycle (item 4).
   The default when unanswered is **HOLD**, also when no scope trade-off is involved: the proposal is not adopted and no new cycle starts. Never default to continue. Any answer that launches a cycle past the cap cites its E-id, recorded before that cycle launches. A scope cut, split or bar change needs its E-id too.
   A HIGH closes only in one of two ways: (a) a fresh cycle (item 4) verifies its fix or its scope removal; (b) an explicit recorded owner decision id (E-id) accepts the named risk or defers it to a named follow-up issue. An E-id that orders a fix or a scope cut does not close the HIGH: it stays open until a fresh cycle verifies the result under (a). The record keeps an accepted or deferred HIGH as a known open risk, listed in the PR or proposal. Silence, and a general "sounds good" to the list, do not close a HIGH. Until (a) or (b) applies, a HIGH stays open.
6. **From cycle 2, fix the whole class.** The fix pass that produces cycle N (N ≥ 2) targets the defect class of each prior blocking finding, not only its instance. Sweep the whole artifact for sibling sites of the same defect (same pattern, section or claim family), fix them in the same revision, and name the sweep in the summary. The new board's brief lists the prior blocking findings. Each seat confirms each one resolved, with evidence from the revised artifact, or refutes it, and then looks for new defects. The list is a checklist to verify, not a conclusion to adopt.

## 3a. A Seat That Cannot Run
A seat can fail to run: quota exhausted, an outage, an expired login. Record it, then stop:
1. Write `BLOCKED <seat>: <reason>, <ISO 8601 time with offset>` in the judge's record and in the summary.
2. **Never substitute a model silently.** Do not hand the seat's brief to another model, provider or seat.
3. Escalate it as a numbered owner decision, with a `(Recommended)` option: 1. replace the seat, 2. accept a reduced quorum. Name the seat and the reason. **HOLD** until the owner answers: the council does not reach consensus on a reduced panel.

## 4. Deliverable
A short council summary: the cumulative cycle count and the cap (as recorded in the council record), the `Severity bar:` line and its source, each reviewer's final verdict, the key defects found and resolved (with the class sweep), the rejected findings with reasons, the known open risks (each HIGH accepted or deferred by an E-id, with that id and any named follow-up issue, plus every HIGH still open), any blocked seats with their reasons and the owner's choice, and the open owner decisions (E-ids, or HOLD).
