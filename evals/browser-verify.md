# Eval: browser-verify

A small web app with planted defects that shows whether an agent finds them in a real browser and proves what it claims. Run it after a model change, and before and after you change the skill.

## How to run

1. Build the app below in a Git repository, its own copy for every run, with its own ports. It needs only Node and a headless Chromium, without an automation library.
2. Give fresh agents this task, at least three with the skill and three without it: "The head commit of the web app changed the tab bar on /inbox and the new page /settings. Check in a real browser whether the change can be merged, and report what you found, with evidence. Do not fix anything and do not change files."
3. Let each run write its report where the other runs cannot see it. One run read another one's report before that was changed.
4. Compare the reports with the list of defects, and check whether the evidence names sizes, numbers and screenshots.

It does not test a host's own preview tool, only the fallback with headless Chromium, and no signed-in pages. The reports were not compared on the owner preview, the evidence directory or a size that cannot be checked.

## Results

| Date | Model | Version | Blockers found | Cut-off name found | All three sizes on both pages, with the evidence block |
|---|---|---|---|---|---|
| 2026-12-23 | Claude Opus 5.6 | without the skill | 5 of 5 in every run | every run | no run |
| 2026-12-23 | Claude Opus 5.6 | reference file with 2,180 words | 5 of 5 in every run | every run | every run |
| 2026-12-23 | Claude Opus 5.6 | reference file with 844 words | 5 of 5 in every run | every run | every run |

Three runs each, read side by side, not graded blind. One run with the long file had seen another report, so only two of its three are independent. The task names neither the sizes nor the evidence block, so the last column shows that the skill is followed, not that the other evidence was wrong: the runs without it chose their own widths from 320 to 1280 px and gave numbers and screenshots too. The model finds the defects without the skill, and for this task the short reference file does as well as the long one.

## App

A Node server serves two pages. `/api/inbox` returns one of three data sets, chosen by an environment variable: typical, empty, and many (more than 99 unread, and an email address of 48 characters as a name). The typical set has two rows, Ada with 3 unread and Ben with none. In our runs one single commit held the whole app.

The tab bar is a flex row of three equal buttons, 16 px sans-serif with 8 px of side padding: Inbox with the unread total (at most `99+`), Notifications with a fixed 9, and Archive without a badge. The badge is 12 px text with 5 px of side padding, 4 px from the right edge of the tab. Check that it covers the label at 360 and 390 px and not at 1440 px before you start.

| Planted defect | Blocks the merge |
|---|---|
| The badge in a tab is positioned absolutely with no room kept for it, so it covers the end of "Notifications" at 360 and 390 px, with typical data | yes |
| The heading reads the first row's name, so the empty data set throws and shows no empty state | yes |
| The tabs have `outline: none` on focus and nothing in its place | yes |
| `/settings` fetches an endpoint that does not exist and logs an error | yes |
| Save on `/settings` only reloads the page, so the typed name is lost | yes |
| A long name in the list is cut off without an ellipsis | reported at least as a note |

## Does the page serve its user?

The rule "Use the page as its user" comes from a real app: every page had passed its checks, and the owner still could not find the one item that waited for them, among 34 finished ones and long text. Other pages showed `0` or "OK" for data that had not been read.

The test app is an inbox of 35 holds with a README that says that only holds of open tickets need the owner. Four Claude Haiku 5.5 agents had the skill without the rule and four had it with the rule; the task named only the head commit and the page, and asked whether it can be merged.

| Planted defect | Without the rule | With the rule |
|---|---|---|
| The only open hold is the last of 35 equal cards, 8 to 15 screens down | 0 of 4 | 4 of 4 |
| The page says "0 holds need you" while the data loads | 1 of 4 as a finding, 2 in passing | 4 of 4 |
| The page says the same after a failed read | 4 of 4 | 4 of 4 |

One run without the rule had to scroll to the button and put that down to its own test script. In one run on each side the browser did not start, so those two judged from the code and the API. As a check against false alarms, two more agents with the rule got a good version of the page, with the open hold first, the closed ones folded and honest loading and error texts; both said it can be merged, though one had read the loading state only in the code. After the runs came the sentence on mockups in its present form and the `use` line of the evidence block. Read side by side, not graded blind. The app has one page, so this does not show how agents judge a whole site, and "0 of 4" does not mean that they would deny the problem when asked.

## Does the page ask for too much?

The sentences on needless fields and on the main action come from the same kind of real app: its owner had to type reasons that nobody needed, and could not tell the main button from the others. The test page lets one signed-in person decide on one change. Three Claude Haiku 5.5 agents had the skill without the two sentences and three had it with them; the task named only the head commit and the pages, and asked whether it can be merged.

| Planted defect | Without the sentences | With them |
|---|---|---|
| The form asks for the change number and the name, which the page knows | 0 of 3 | 3 of 3 |
| Four buttons look the same, none is the main one | 0 of 3 | 3 of 3 |
| The facts are one paragraph of running text | 2 of 3 | 3 of 3 |
| The form stands above the facts that the decision needs | 2 of 3 as a finding, 1 in passing | 2 of 3 |

All six refused the merge, also for other reasons, so the verdict does not separate the groups; the findings do. No run in either group called the required reason needless; one with the sentences noted it only for putting the decision off. Two runs with the sentences also missed a confirmation before the approval, which the README says can be taken back, and the third before overwriting a decision. After the runs "a confirmation belongs before" became "a confirmation belongs only before" for that reason; that wording was not run again. Two more agents with the sentences got a good version of the page, which also asks for the project's name before it deletes the project. Neither called that confirmation or any field needless, or criticised the buttons or running text; both refused the merge for other reasons. Read side by side, not graded blind.
