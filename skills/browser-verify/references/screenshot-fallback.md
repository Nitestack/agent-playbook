# Screenshot Fallback, Viewports, Geometry and Evidence

Read this file when the browser tool returns no screenshot frames, when a required viewport cannot be set, when a dense area needs its geometry measured, when the owner wants to look at a running UI, or when you write the evidence block.

## 1. Fallback Order for Visual Evidence

Success is defined per **(route, viewport) pair**. `/settings` at 360×780, `/settings` at 390×844 and `/settings` at 1440×900 are three pairs, and each one is decided on its own. A pair is **verified** only when a screenshot frame exists and `window.innerWidth` and `window.innerHeight` match the requested CSS size in that same page. Try these steps in order for each pair, and move to the next step only for pairs that the previous step did not verify. Name the step that produced each piece of evidence.

a. **Host browser preview or screenshot capability.** For each pair, use the browser or preview tool the session provides to resize to the pair's width and height, navigate to the route, capture a screenshot frame, and evaluate `({ w: window.innerWidth, h: window.innerHeight })` in that same page. Keep the frame only if it returns and both values match the requested size. A DOM snapshot is not a visual frame. If the tool cannot evaluate those values in that page, the pair is unverified here. Every other pair, and every unverified pair, goes to (b). If the tool verifies the screenshot but cannot run the geometry measurement or the worst-case checks (section 2a and 2b), the pair keeps its screenshot from (a), and those checks run in (b) for the same pair.

b. **Scripted DevTools-protocol session.** Drive headless Chromium with any CDP client or browser automation library, against the exact candidate build. This is the route for every pair that (a) did not verify.
   - Launch Chromium with a throwaway profile (`--user-data-dir=<temp-dir>`) and a remote debugging port. Never use the user's browser profile. Close the browser when the check ends.
   - Choose the evidence directory first (see "Evidence directory" below) and write every PNG there.
   - For each route, then for each width in section 2, in one page session:
     1. Call `Emulation.setDeviceMetricsOverride` before navigating. Its required parameters (per the CDP `Emulation` domain, `pdl/domains/Emulation.pdl`) are exactly: `width`, `height`, `deviceScaleFactor` and `mobile`. Pass:
        - `width` and `height` from the pair, in CSS pixels
        - `deviceScaleFactor: 1`
        - `mobile: true` for the 360×780 and 390×844 phone checks, `mobile: false` for the 1440×900 desktop check
        - no other parameters; the optional ones (`scale`, `screenWidth`, `viewport`, and so on) stay unset
     2. Navigate to the route and wait until it has rendered: the load event, plus a selector or text the change affects. A blank or loading shell is not rendered.
     3. Evaluate `({ w: window.innerWidth, h: window.innerHeight })` in that same page and record it. The pair is verified only if both values match the requested size. If either does not match, the pair is unverified: do not keep a PNG for it, and go to (c) for that pair. Exception: a pair whose screenshot (a) already verified, and that came to (b) only for the geometry or worst-case checks, keeps its screenshot from (a). Its outstanding checks are reported as not measured, and it does not go to (c).
     4. Only after step 3 passes, call `Page.captureScreenshot` and write the PNG to the evidence directory. Skip this for a pair that came to (b) only for its outstanding checks: it keeps its screenshot from (a).
     5. For a route with dense areas (section 2a), run the geometry measurement and the worst-case checks (section 2b) in that same page; for a checks-only pair, run only the checks still outstanding. Measuring in this page instead of the screenshot's page is fine only when step 3 confirmed the same viewport and the page renders the same state as the screenshot: same data, locale, theme and signed-in user. If it does not, report those checks as not measured. This match applies to the baseline measurement; a worst-case measurement (section 2b) changes the data or locale on purpose, from that matched state.
   - During the same session, collect `console.error` entries, uncaught exceptions and HTTP 4xx or 5xx responses, and record them in the evidence block.
   - One-shot diagnostic only: `chromium --headless --user-data-dir=<temp-dir> --window-size=1440,900 --screenshot=<path>.png <url>`. It exits after capture, so it cannot read `window.innerWidth`, and the PNG size is not proof of the CSS viewport. It shows only that the route renders. **It is not sufficient for viewport evidence, and it cannot measure geometry.**

   **Evidence directory.** Before the first capture, run `git check-ignore -q .browser-evidence/` from the worktree root:
   - Exit 0 (ignored): run `mkdir -p .browser-evidence` and write the PNGs there. The directory stays untracked, so the candidate SHA does not change.
   - Exit 1 (not ignored): do not create anything in the worktree. Run `mktemp -d`, write the PNGs there, and report that path in the evidence block.
   - Never commit evidence, and never add an ignore rule just to hold it.

c. **Only for a pair that both (a) and (b) failed to verify:** record that pair as DOM-only, with the reason filled in, and put this exact line in the evidence block:

   `visual: no — DOM-only, no visual check for <route> at <width>x<height>: <reason>`

   This counts as **not visually verified**. Do not write "verified", "looks correct" or any similar claim. The reviewer or coordinator must treat UI acceptance as open until a screenshot exists for that pair. A pair that (a) or (b) verified keeps its screenshot even when another pair falls to (c).

## 2. Viewports

Every UI change needs these three widths:

| Name    | Width × height | Use                                              |
|---------|----------------|--------------------------------------------------|
| narrow  | 360 × 780      | smallest common phone; fixed-width items overlap first |
| mobile  | 390 × 844      | phone layout                                     |
| desktop | 1440 × 900     | desktop layout                                   |

Set the viewport **per route**, because a resize does not survive a navigation in every tool:

- Preview tools: resize the viewport, then navigate, then capture. Repeat for each width.
- CDP: `Emulation.setDeviceMetricsOverride` before navigating (section 1b).
- Headless Chromium one-shot: `--window-size` sets the browser window, not a verified CSS viewport. Diagnostic only.

After setting a width, evaluate `window.innerWidth` and `window.innerHeight` in the same page the screenshot comes from, and record them. A width that did not apply to that page is not verified, so its (route, viewport) pair is not verified either (section 1).

If a required width cannot be set by any route, report it as missing. Do not skip it quietly:

`viewport 360: missing — <reason>`

A pair that reaches fallback (c) is reported as DOM-only for that pair, not as missing, and the other pairs keep their verified screenshots.

### 2a. Dense Areas: Measure the Geometry

Dense areas are anything with fixed or tightly packed boxes: tab bars, nav rails, badges, chips, toolbars, and any control whose label or counter can grow. For each one, at each width in section 2, measure the rendered boxes. A screenshot does not prove there is no collision: two boxes can touch, overlap by a pixel or two, or clip text, and look fine at normal size.

In the same page as the screenshot, or a page with the same verified viewport and the same rendered state (section 1b), after the width check in section 1:

- Select each visible part as its own element: the tab or chip, its label, its icon and its badge.
- Read each part's box with `getBoundingClientRect()`, and report the clearance between neighbouring parts in px. Zero or negative means they touch or overlap. Write the number, for example `clearance -1.6 px`, not "looks fine". Parts nested on purpose (a badge inside its tab) are not a collision.
- Check whether a part is cut off: compare its box with each ancestor that clips overflow on that axis, and check its own text for truncation (an ellipsis, or more lines than fit).
- Box numbers can mislead. Scrollers, transformed parts, generated content (`::before`, `::after`), absolutely positioned parts and clip margins can make a box larger or smaller than what is drawn. When the numbers and the picture disagree, or a part has no element of its own, decide on a zoomed screenshot and say so in the evidence.

If the geometry cannot be measured in a pair (for example, the tool cannot evaluate JavaScript), report it as not measured with the reason. Do not claim "no overlap" for a dense area that was not measured.

### 2b. Worst-Case Content

In each dense area, render the worst case at every width, not just the typical data:

- the **longest label** the UI can show (the longest translation, or the longest string the code or data allows);
- the **maximum counter display**, for example `99+` if the cap is 99 (and the next value up if the UI shows one);
- **long names**, including a long unbroken word or email address, which does not wrap at spaces;
- the **empty state**: zero items, no count, no icon, no name.

Measure every worst case with section 2a, whatever its source. Prefer content the app produces from real or fixture data. The empty state must be rendered by the app itself (real or fixture data with zero items); if it cannot be reached, report it as unchecked. For the other cases, if the app cannot reach a case that way, inject the text into the same page, measure it, and mark the case `injected` in the evidence. An injected result shows the geometry under that text. It does not show that production data reaches it.

## 3. Owner Preview

Use this when the owner wants to look at a running UI themselves.

1. Serve the candidate build as a **background command that the host tracks**, started through the host's background-command mechanism so it has a task ID. Never detach it with `setsid`, `nohup` or `disown`, never run it as a daemon or service that outlives the session, and never leave an anonymous `&` process.
2. Bind to a stated port on `127.0.0.1` unless the owner asked for network access.
3. Report in the thread:
   - the URL, for example `http://127.0.0.1:<port>/<route>`
   - the commit SHA the service serves
   - the task ID and its stop action, for example "stop task `<task-id>`" through the host's task-stop action
4. Stop the background command when the check is done, unless the owner asked to keep it running. If the owner asked to keep it running, leave the tracked task running and list it as **still running** in the handoff, with its URL, task ID and stop action. Say in the thread that it is stopped only when the owner says they are done or stops the task.

Verification servers are different: they are started only for the checks, and each one is stopped when its check is done. Run them as tracked background commands too, with no `setsid`, `nohup` or `disown`.

## 4. Evidence Block

Put one block in the report for every UI change. Fill every line. Write `none` when a field is empty.

```text
browser-verify evidence
- candidate: <full commit SHA, or base SHA + hash of the uncommitted diff>
- routes: <route as used, one per line, e.g. /settings>
- viewports: one entry per route and pair: <route> 360x780 (narrow) via (a) or (b), read as innerWidth x innerHeight; <route> 390x844 (mobile) via (a) or (b), read as innerWidth x innerHeight; <route> 1440x900 (desktop) via (a) or (b), read as innerWidth x innerHeight | or: <route> <width>x<height> DOM-only — <reason> | or: missing: <width> — <reason>
- geometry: <route> <width>x<height> <part A> / <part B> clearance <n> px (negative = overlap); <part> cut off <n> px or no (<how measured>); decided on screenshot: <part>, raw <n> px, final <overlap|clear|cut off|intact> and why | none | or: <route> <width>x<height> not measured — <reason> | or: none
- worst-case: <route> <width>x<height> <case>: <content used, injected or real> — <result> | or: <case> not reachable — <reason> | or: none
- screenshots: <evidence-dir>/<file>.png, <evidence-dir>/<file>.png
- console errors: none | <count>, first: <message>
- network errors: none | <status> <method> <url>
- visual: yes | no — <reason>
```

Rules for the `visual:` line:

- `visual: yes` only when every route has a verified screenshot at every required viewport (360×780, 390×844 and 1440×900), meaning each pair was verified by (a) or (b) and its PNG is listed under `screenshots:`.
- Any DOM-only pair (step c), any missing viewport, or any missing screenshot makes it `visual: no`. List each such pair under `viewports:` with its reason.
- Any dense area that was not measured under `geometry:`, any overlap or cut-off part in the final determination (a raw box number that a zoomed screenshot shows to be an artifact stays in the evidence but does not fail), and any worst case that was not checked makes it `visual: no`. Name the items and the px numbers. A fix on the candidate needs a new run on the new head.
