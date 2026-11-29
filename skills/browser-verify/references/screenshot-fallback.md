# Screenshot Fallback, Viewports and Evidence

Read this file when the browser tool returns no screenshot frames, when a required viewport cannot be set, when the owner wants to look at a running UI, or when you write the evidence block.

## 1. Fallback Order for Visual Evidence

Try these in order. Move to the next step only when the previous one has actually failed, and name the step that produced each piece of evidence.

a. **Host browser preview or screenshot capability.** Use the browser or preview tool the session provides to snapshot or screenshot each route. If it returns a frame, use it.

b. **Headless browser over the DevTools protocol.** Drive headless Chromium, or any CDP client, against the exact candidate build:
   - One-shot: `chromium --headless --user-data-dir=<temp-dir> --window-size=1440,900 --screenshot=<evidence-dir>/<name>.png <url>`
   - Scripted: connect a CDP client, call `Emulation.setDeviceMetricsOverride` with the width and height, navigate, then call `Page.captureScreenshot`.
   - Write PNGs to `.browser-evidence/` at the worktree root. Confirm git ignores it with `git check-ignore -q .browser-evidence/`. If it is not ignored, add the entry to the repo's ignore file as its own commit, or report that it is not ignored. Never commit the PNGs.
   - Use a throwaway profile directory, never the user's browser profile.

c. **Only when (a) and (b) both fail:** write this exact evidence line, with the reason filled in:

   `visual: no — DOM-only, no visual check: <reason>`

   This counts as **not visually verified**. Do not write "verified", "looks correct" or any similar claim. The reviewer or coordinator must treat UI acceptance as open until a screenshot exists.

## 2. Viewports

Every UI change needs these two widths:

| Name    | Width × height | Use                  |
|---------|----------------|----------------------|
| mobile  | 390 × 844      | phone layout         |
| desktop | 1440 × 900     | desktop layout       |

Set the viewport **per route**, because a resize does not survive a navigation in every tool:

- Preview tools: resize the viewport, then navigate, then snapshot. Repeat for each width.
- Headless Chromium: `--window-size=<W>,<H>` for one-shot captures.
- CDP: `Emulation.setDeviceMetricsOverride` before navigating.

After setting a width, read `window.innerWidth` with the evaluate tool and record it. A width that did not apply is not verified.

If a required width cannot be set by any route, report it as missing. Do not skip it quietly:

`viewport 390: missing — <reason>`

## 3. Owner Preview

Use this when the owner wants to look at a running UI themselves.

1. Serve the candidate build from a **named, stoppable background service**. Prefer a user-level service unit, for example `systemctl --user start <unit-name>` with a unit that runs the static server or the dev server. An equivalent named process with a pid file is acceptable. Do not leave an anonymous `&` process.
2. Bind to a stated port on `127.0.0.1` unless the owner asked for network access.
3. Report in the thread:
   - the URL, for example `http://127.0.0.1:<port>/<route>`
   - the commit SHA the service serves
   - the stop command, for example `systemctl --user stop <unit-name>`
4. Stop the service and remove any unit you created when the owner is done or when the task ends. Say in the thread that it is stopped.

## 4. Evidence Block

Put one block in the report for every UI change. Fill every line. Write `none` when a field is empty.

```text
browser-verify evidence
- candidate: <full commit SHA, or base SHA + hash of the uncommitted diff>
- routes: <route as used, one per line, e.g. /settings>
- viewports: 390x844 (mobile), 1440x900 (desktop)   | or: missing: <width> — <reason>
- screenshots: <evidence-dir>/<file>.png, <evidence-dir>/<file>.png
- console errors: none | <count>, first: <message>
- network errors: none | <status> <method> <url>
- visual: yes | no — <reason>
```

Rules for the `visual:` line:

- `visual: yes` only when every route has a screenshot at every required viewport.
- Any missing viewport, missing screenshot or fallback step (c) makes it `visual: no`.
