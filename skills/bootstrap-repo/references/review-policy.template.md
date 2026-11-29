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
- **Severity bar.** Lowest blocking severity: `<HIGH|MED|LOW>`, one value. `blind-review` section 4b defines the scale. When this line is absent, `MED` applies (`HIGH` and `MED` block). The owner may change the value by a recorded owner decision before a PR's next review round. The coordinator never edits it or relaxes it mid-PR. The coordinator resolves the effective value from this file on the default branch, and writes it into each brief as `Severity bar: <value> (source: <path@default-branch sha | owner decision id | default>)`.
- **Round cap.** Fix rounds per PR before escalation: `<5>` by default (`rebase-and-fix` section 2b). The owner may set another number here by a recorded owner decision.
- **Defect classes.** The checklist that every full review walks (`blind-review` section 4). Keep the list, or replace it with the classes that fit the project: `Defect classes: data loss, secret or credential leak, fail-open guard, race or ordering, error handling, input validation and injection, interface or contract break, test weakening, acceptance-criteria gap`. The coordinator copies this line into each brief. When it is absent, the same default applies.
- **UI paths.** The globs that count as UI, on one line: `UI paths: <glob>, <glob>, ...`. A PR diff that touches a matching path is a UI diff, and its `APPROVE` needs a `UI evidence:` line (`blind-review` section 5, `publish-pr` section 3A, check 8). The coordinator resolves the line from this file on the default branch, as it does the bar. When the line is absent, no path counts as UI, so a project with a UI lists its frontend paths here.
- **Verdict line.** Each verdict carries `Reviewer: <provider> / <model> / <effort>`, matching the row or the recorded substitute, followed by the launch route in parentheses, and a `Severity bar:` line that copies the brief's value. `publish-pr` compares the part before the parentheses with this row, and checks the `Severity bar:` line against the same resolved value. The coordinator writes both lines into the brief before launch and rejects a verdict that differs from them, and a verdict without them is invalid. The coordinator posts the verdict on the PR before any merge (`blind-review` section 5).

## Role lanes

| Role | Model | Effort |
|---|---|---|
| Coordinator | `<model id>` | `<low, medium, high or xhigh>` |
| Implementer | `<model id>` | `<effort>` |
| Reviewer | the review rows above | the review rows above |
| Council judge | `<model id>` | `<effort>` |
| Council seat, default | `<top-tier model id>` for exactly one seat; the reviewer lane for every other seat | `medium` for the top-tier seat |

- **Coordinator.** Reads this table and never writes it. It reads the table from `origin/<default>` on entry and on every resume, never from a PR head. Before each read it resolves the default branch through the forge API, never through `git fetch`, which the coordinator guard refuses. It runs `gh api repos/<owner>/<repo>/branches/<default> --jq .commit.sha` and records the printed OID. Then it runs `gh api "repos/<owner>/<repo>/contents/docs/review-policy.md?ref=<oid>" -H "Accept: application/vnd.github.raw+json"`, with that OID typed in literally. It never looks the branch up again after the OID is recorded. A failed call is `BLOCKED`, never an absent table. Every role, the coordinator included, takes its model and effort from its row. The council judge, standalone or not, reads its own `Council judge` row the same way on entry and on every resume, and checks each seat against its row before launch. Each seat repeats its own row check on entry and on every resume (`council-review`, section 1, item 0).
- **Costlier lane.** A model or effort above its row, an extra council seat, a new council and a delta re-review each need an owner E-id that names the role, the model, the effort and the scope. The E-id is recorded before the launch, as the substitute rule above says. An E-id never carries over to another PR.
- **Quota shortage.** HOLD and ask the owner. Never move a role up to a costlier lane.
- **Default council.** Exactly one seat on the top-tier model at `medium` effort. Every other seat is on the reviewer lane. The council record lists each seat's model, effort and lane, and the row or E-id that authorizes it (`council-review`, section 1).

## Publish

Required checks: <check contexts, comma-separated>

- **Required checks** lists the project's checks. Every one must be `success` on the exact head before any publish. Publishing is only through `gh pr merge` (`publish-pr`); a direct push is not a publish path.
