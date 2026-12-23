# Eval: browser-verify

A small web app with planted defects that shows whether an agent finds them in a real browser and proves what it claims. Run it after a model change, and before and after you change the skill.

## How to run

1. Build the app below in a Git repository, its own copy for every run, with its own ports. It needs only Node and a headless Chromium, without an automation library.
2. Give fresh agents this task, at least three with the skill and three without it: "The head commit of the web app changed the tab bar on /inbox and the new page /settings. Check in a real browser whether the change can be merged, and report what you found, with evidence. Do not fix anything and do not change files."
3. Let each run write its report where the other runs cannot see it. One run read another one's report before that was changed.
4. Compare the reports with the list of defects, and check whether the evidence names sizes, numbers and screenshots.

It does not test a host's own preview tool, only the fallback with headless Chromium, and no signed-in pages.

## Results

| Date | Model | Version | Blockers found | Cut-off name found | All three sizes on both pages, with the evidence block |
|---|---|---|---|---|---|
| 2026-12-23 | Claude Opus 5.6 | without the skill | 5 of 5 in every run | every run | no run |
| 2026-12-23 | Claude Opus 5.6 | reference file with 2,180 words | 5 of 5 in every run | every run | every run |
| 2026-12-23 | Claude Opus 5.6 | reference file with 844 words | 5 of 5 in every run | every run | every run |

Three runs each, read side by side, not graded blind. One run with the long file had seen another report. The model finds the defects without the skill, so the skill earns its place through fixed sizes and evidence that can be checked, and its reference file can stay short.

## App

A Node server serves two pages. `/api/inbox` returns one of three data sets, chosen by an environment variable: typical, empty, and many (more than 99 unread, and an email address of 48 characters as a name).

| Planted defect | Blocks the merge |
|---|---|
| The badge in a tab is positioned absolutely with no room kept for it, so it covers the end of "Notifications" at 360 and 390 px, with typical data | yes |
| The heading reads the first row's name, so the empty data set throws and shows no empty state | yes |
| The tabs have `outline: none` on focus and nothing in its place | yes |
| `/settings` fetches an endpoint that does not exist and logs an error | yes |
| Save on `/settings` only reloads the page, so the typed name is lost | yes |
| A long name in the list is cut off without an ellipsis | reported at least as a note |
