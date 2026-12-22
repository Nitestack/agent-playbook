---
name: session-miner
description: Mine agent session transcripts, CI failures and review rounds for recurring friction, cluster the root causes and turn each into a mechanical fix. Use after a milestone or a multi-ticket run, or when the same failure keeps coming back.
---

# Session Miner Protocol

Turn evidence from a run into fixes that stop the failure from recurring. Work from logs and counts, never from anecdote.

## Workflow
1. **Collect evidence.** Read recent session transcripts, failed CI runs, review rounds, and host telemetry (memory events, OOM kills, retry loops). Read the owner's own messages too, as their own source: repeated requests, corrections and complaints show what the logs do not, such as a rule the owner never wanted. Note the count of each symptom, how many threads it came from, and its dates, since an old complaint may be about an older model.
2. **Cluster by mechanism.** Group symptoms by root cause: missing test isolation, stale environment, slow repeated shell startup, a missing lint or structural rule, an ambiguous contract, a permission prompt that blocks flow. Write a new rule only for a cause seen at least twice, or once with serious harm; one harmless slip that the agent caught itself needs no rule.
3. **Prefer mechanical fixes to prose.** In order of preference:
   1. a CI gate, a structural lint, a test fixture that isolates state, or a host guardrail (a hook, a cgroup limit, a timeout);
   2. a minimal rule in `AGENTS.md` or the review rules. Delete the obsolete prose it replaces.
4. **Verify each fix** against the incident that motivated it. A fix that cannot be shown to stop the failure is not done. For a new rule or skill, also run the same task without it: a rule that changes nothing for the models in use is left out, unless it protects data, secrets or the default branch. Record rejected ideas, so that nobody builds them again.
5. **Prune.** Rules only grow unless someone removes them. Each time, look for rules to merge or delete: ones a mechanical check now enforces, ones that restate another, ones that contradict what the owner said or what another skill does, and ones written for a mistake current models no longer make. After a model change, retest the effort levels and the step-by-step instructions first. When guidance from outside sources disagrees, the newest one written for the models in use wins; check its date before you adopt it. When you shorten a skill, repeat its test and have a reviewer compare the old and new text rule by rule, since a test alone does not show a lost rule. Keep the rules that protect data, secrets and the default branch.
6. **Report** as a table: `Observed incident -> Root cause -> Mechanical fix -> Verification`. Leave out vanity metrics and speculative abstractions.
   - **Privacy guardrail:** keep raw transcripts, the owner's messages (quoted or closely paraphrased), telemetry dumps and private identifiers (hostnames, local paths, device or ruleset IDs) out of repo-facing output. Retain only sanitized summaries: counts, mechanisms and placeholder names such as `<host>`.
