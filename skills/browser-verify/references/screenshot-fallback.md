# Screenshot Fallback, Viewports and Evidence

Read this file when the browser tool returns no screenshot frames, when a required viewport cannot be set, when the owner wants to look at a running UI, or when you write the evidence block.

## 1. Fallback Order for Visual Evidence

Try these in order. Move to the next step only when the previous one has actually failed, and name the step that produced each piece of evidence.

a. **Host browser preview or screenshot capability.** Use the browser or preview tool the session provides to capture a screenshot frame of each route at each width. If it returns a frame, use it. A DOM snapshot is not a visual frame.

b. **Scripted DevTools-protocol session.** Drive headless Chromium with any CDP client or browser automation library, against the exact candidate build. This is the verified route when (a) returns no frame.
   - Launch Chromium with a throwaway profile (`--user-data-dir=<temp-dir>`) and a remote debugging port. Never use the user's browser profile.
   - Choose the evidence directory first (see "Evidence directory" below) and write every PNG there.
   - For each route, then for each width in section 2, in one page session:
     1. Call `Emulation.setDeviceMetricsOverride` with the width, the height and `deviceScaleFactor: 1`.
     2. Navigate to the route and wait until it has rendered: the load event, plus a selector or text the change affects. A blank or loading shell is not rendered.
     3. Evaluate `({ w: window.innerWidth, h: window.innerHeight })` in that same page and record it. If it does not match the requested size, the width is missing.
     4. Call `Page.captureScreenshot` and write the PNG to the evidence directory.
   - During the same session, collect `console.error` entries, uncaught exceptions and HTTP 4xx or 5xx responses, and record them in the evidence block.
   - One-shot diagnostic only: `chromium --headless --user-data-dir=<temp-dir> --window-size=1440,900 --screenshot=<path>.png <url>`. It exits after capture, so it cannot read `window.innerWidth`, and the PNG size is not proof of the CSS viewport. It shows only that the route renders. **It is not sufficient for viewport evidence.**

   **Evidence directory.** Before the first capture, run `git check-ignore -q .browser-evidence/` from the worktree root:
   - Exit 0 (ignored): run `mkdir -p .browser-evidence` and write the PNGs there. The directory stays untracked, so the candidate SHA does not change.
   - Exit 1 (not ignored): do not create anything in the worktree. Run `mktemp -d`, write the PNGs there, and report that path in the evidence block.
   - Never commit evidence, and never add an ignore rule just to hold it.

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

- Preview tools: resize the viewport, then navigate, then capture. Repeat for each width.
- CDP: `Emulation.setDeviceMetricsOverride` before navigating (section 1b).
- Headless Chromium one-shot: `--window-size` sets the browser window, not a verified CSS viewport. Diagnostic only.

After setting a width, evaluate `window.innerWidth` and `window.innerHeight` in the same page the screenshot comes from, and record them. A width that did not apply is not verified.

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
4. Keep the owner preview running after the task ends, because the owner asked for it. List it as **still running** in the handoff, with its URL and stop command. Stop it, remove any unit you created, and say in the thread that it is stopped only when the owner says they are done or runs the stop command.

Verification servers are different: stop every server you started only for these checks when the task ends.

## 4. Evidence Block

Put one block in the report for every UI change. Fill every line. Write `none` when a field is empty.

```text
browser-verify evidence
- candidate: <full commit SHA, or base SHA + hash of the uncommitted diff>
- routes: <route as used, one per line, e.g. /settings>
- viewports: 390x844 (mobile), 1440x900 (desktop), read as innerWidth x innerHeight   | or: missing: <width> — <reason>
- screenshots: <evidence-dir>/<file>.png, <evidence-dir>/<file>.png
- console errors: none | <count>, first: <message>
- network errors: none | <status> <method> <url>
- visual: yes | no — <reason>
```

Rules for the `visual:` line:

- `visual: yes` only when every route has a screenshot at every required viewport.
- Any missing viewport, missing screenshot or fallback step (c) makes it `visual: no`.
