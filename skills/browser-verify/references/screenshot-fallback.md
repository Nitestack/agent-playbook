# Screenshot Fallback, Viewports and Evidence

Read this file when the browser tool returns no screenshot frames, when a required viewport cannot be set, when the owner wants to look at a running UI, or when you write the evidence block.

## 1. Fallback Order for Visual Evidence

Success is defined per **(route, viewport) pair**. `/settings` at 390×844 and `/settings` at 1440×900 are two pairs, and each one is decided on its own. A pair is **verified** only when a screenshot frame exists and `window.innerWidth` and `window.innerHeight` match the requested CSS size in that same page. Try these steps in order for each pair, and move to the next step only for pairs that the previous step did not verify. Name the step that produced each piece of evidence.

a. **Host browser preview or screenshot capability.** For each pair, use the browser or preview tool the session provides to resize to the pair's width and height, navigate to the route, capture a screenshot frame, and evaluate `({ w: window.innerWidth, h: window.innerHeight })` in that same page. Keep the frame only if it returns and both values match the requested size. A DOM snapshot is not a visual frame. If the tool cannot evaluate those values in that page, the pair is unverified here. Every other pair, and every unverified pair, goes to (b).

b. **Scripted DevTools-protocol session.** Drive headless Chromium with any CDP client or browser automation library, against the exact candidate build. This is the route for every pair that (a) did not verify.
   - Launch Chromium with a throwaway profile (`--user-data-dir=<temp-dir>`) and a remote debugging port. Never use the user's browser profile.
   - Choose the evidence directory first (see "Evidence directory" below) and write every PNG there.
   - For each route, then for each width in section 2, in one page session:
     1. Call `Emulation.setDeviceMetricsOverride` before navigating. Its required parameters (per the CDP `Emulation` domain, `pdl/domains/Emulation.pdl`) are exactly: `width`, `height`, `deviceScaleFactor` and `mobile`. Pass:
        - `width` and `height` from the pair, in CSS pixels
        - `deviceScaleFactor: 1`
        - `mobile: true` for the 390×844 phone check, `mobile: false` for the 1440×900 desktop check
        - no other parameters; the optional ones (`scale`, `screenWidth`, `viewport`, and so on) stay unset
     2. Navigate to the route and wait until it has rendered: the load event, plus a selector or text the change affects. A blank or loading shell is not rendered.
     3. Evaluate `({ w: window.innerWidth, h: window.innerHeight })` in that same page and record it. The pair is verified only if both values match the requested size. If either does not match, the pair is unverified: do not keep a PNG for it, and go to (c) for that pair.
     4. Only after step 3 passes, call `Page.captureScreenshot` and write the PNG to the evidence directory.
   - During the same session, collect `console.error` entries, uncaught exceptions and HTTP 4xx or 5xx responses, and record them in the evidence block.
   - One-shot diagnostic only: `chromium --headless --user-data-dir=<temp-dir> --window-size=1440,900 --screenshot=<path>.png <url>`. It exits after capture, so it cannot read `window.innerWidth`, and the PNG size is not proof of the CSS viewport. It shows only that the route renders. **It is not sufficient for viewport evidence.**

   **Evidence directory.** Before the first capture, run `git check-ignore -q .browser-evidence/` from the worktree root:
   - Exit 0 (ignored): run `mkdir -p .browser-evidence` and write the PNGs there. The directory stays untracked, so the candidate SHA does not change.
   - Exit 1 (not ignored): do not create anything in the worktree. Run `mktemp -d`, write the PNGs there, and report that path in the evidence block.
   - Never commit evidence, and never add an ignore rule just to hold it.

c. **Only for a pair that both (a) and (b) failed to verify:** record that pair as DOM-only, with the reason filled in, and put this exact line in the evidence block:

   `visual: no — DOM-only, no visual check for <route> at <width>x<height>: <reason>`

   This counts as **not visually verified**. Do not write "verified", "looks correct" or any similar claim. The reviewer or coordinator must treat UI acceptance as open until a screenshot exists for that pair. A pair that (a) or (b) verified keeps its screenshot even when another pair falls to (c).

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

After setting a width, evaluate `window.innerWidth` and `window.innerHeight` in the same page the screenshot comes from, and record them. A width that did not apply to that page is not verified, so its (route, viewport) pair is not verified either (section 1).

If a required width cannot be set by any route, report it as missing. Do not skip it quietly:

`viewport 390: missing — <reason>`

A pair that reaches fallback (c) is reported as DOM-only for that pair, not as missing, and the other pairs keep their verified screenshots.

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
- viewports: one entry per route and pair: <route> 390x844 (mobile) via (a) or (b), read as innerWidth x innerHeight; <route> 1440x900 (desktop) via (a) or (b), read as innerWidth x innerHeight | or: <route> <width>x<height> DOM-only — <reason> | or: missing: <width> — <reason>
- screenshots: <evidence-dir>/<file>.png, <evidence-dir>/<file>.png
- console errors: none | <count>, first: <message>
- network errors: none | <status> <method> <url>
- visual: yes | no — <reason>
```

Rules for the `visual:` line:

- `visual: yes` only when every route has a verified screenshot at every required viewport, meaning each pair was verified by (a) or (b) and its PNG is listed under `screenshots:`.
- Any DOM-only pair (step c), any missing viewport, or any missing screenshot makes it `visual: no`. List each such pair under `viewports:` with its reason.
