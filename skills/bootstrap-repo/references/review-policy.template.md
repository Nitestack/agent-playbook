# Reviewer Policy

<!-- Bootstrap note: copy to docs/review-policy.md and replace every placeholder. Delete the rows the project does not use.
     This is a policy path: a change needs the owner's signed approval on the exact head. -->

The coordinator reads this file and never edits it. The `blind-review` skill takes the reviewer's provider, model and effort from the row that matches the diff. A coordinator never picks a reviewer of its own.

| Review role | Applies when | Provider | Model | Effort |
|---|---|---|---|---|
| Standard PR review | Any diff outside the gate-defining paths | `<provider>` | `<model id>` | `<low, medium, high or xhigh>` |
| Gate-defining review | The diff touches a gate-defining path (listed in `docs/orchestration.md`) | `<provider>` | `<model id>` | `<effort>` |

- **Unavailable reviewer.** If the listed reviewer cannot run (quota, outage, or a refused launch), the gate stays closed: no enqueue, no publish. Report `BLOCKED` to the owner with the exact error.
- **Substitute.** Only the owner can approve one. The owner gives the approval as an E-id answer in the owner decisions side chat, and the approval is recorded on the PR before the launch. The record names the substitute's provider, model and effort. A coordinator never substitutes on its own, even when the substitute looks equivalent.
- **Verdict line.** Each verdict carries `Reviewer: <provider> / <model> / <effort>`, matching the row or the recorded substitute. The coordinator writes that line into the brief before launch and rejects a verdict that differs from it, and a verdict without it is invalid.
