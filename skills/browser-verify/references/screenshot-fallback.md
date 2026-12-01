# Screenshot Fallback, Viewports, Geometry and Evidence

Read this file when the browser tool returns no screenshot frames, when a required viewport cannot be set, when a dense area needs its geometry measured, when the owner wants to look at a running UI, or when you write the evidence block.

## 1. Fallback Order for Visual Evidence

Success is defined per **(route, viewport) pair**. `/settings` at 360×780, `/settings` at 390×844 and `/settings` at 1440×900 are three pairs, and each one is decided on its own. A pair is **verified** only when a screenshot frame exists and `window.innerWidth` and `window.innerHeight` match the requested CSS size in that same page. Try these steps in order for each pair, and move to the next step only for pairs that the previous step did not verify. Name the step that produced each piece of evidence.

a. **Host browser preview or screenshot capability.** For each pair, use the browser or preview tool the session provides to resize to the pair's width and height, navigate to the route, capture a screenshot frame, and evaluate `({ w: window.innerWidth, h: window.innerHeight })` in that same page. Keep the frame only if it returns and both values match the requested size. A DOM snapshot is not a visual frame. If the tool cannot evaluate those values in that page, the pair is unverified here. Every other pair, and every unverified pair, goes to (b). If the tool verifies the screenshot but cannot run the geometry snippet or the worst-case checks (section 2a and 2b), the pair keeps its screenshot from (a), and those checks run in (b) for the same pair.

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
     4. Only after step 3 passes, call `Page.captureScreenshot` and write the PNG to the evidence directory.
     5. For a route with dense areas (section 2a), run the geometry snippet and the worst-case checks (section 2b) in that same page.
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

Run this in the same page as the screenshot, after the width check in section 1. Set `SELECTOR` to the visible parts themselves, each as its own element: the tab or chip, its label, its icon and its badge. The snippet measures those elements' boxes. It does not look inside them, and it cannot see generated content (`::before`, `::after`); judge such parts on a zoomed screenshot.

```js
(() => {
  const SELECTOR = '<dense-item-selector>';
  const chain = (el) => { const out = []; for (let n = el; n && n.nodeType === 1; n = n.parentElement) out.push(getComputedStyle(n)); return out; };
  const moved = (c) => c.transform !== 'none' || c.rotate !== 'none' || c.scale !== 'none' || (c.offsetPath && c.offsetPath !== 'none');
  // Drawn: has boxes with area, is visible, and no ancestor is fully transparent.
  const isDrawn = (el) => {
    const r = el.getBoundingClientRect();
    if (el.getClientRects().length === 0 || r.width <= 0 || r.height <= 0) return false;
    if (getComputedStyle(el).visibility !== 'visible') return false;
    return chain(el).every((c) => parseFloat(c.opacity) > 0);
  };
  // The padding box of a clipping ancestor, in viewport pixels (scaled boxes included).
  const paddingBox = (el) => {
    const r = el.getBoundingClientRect();
    const sx = el.offsetWidth ? r.width / el.offsetWidth : 1, sy = el.offsetHeight ? r.height / el.offsetHeight : 1;
    const left = r.left + el.clientLeft * sx, top = r.top + el.clientTop * sy;
    return { left, top, right: left + el.clientWidth * sx, bottom: top + el.clientHeight * sy };
  };
  // Every ancestor that cuts overflow, nearest first, with how far the item reaches past it.
  const clipping = (el, box) => {
    const out = [];
    for (let n = el.parentElement; n && n !== document.documentElement; n = n.parentElement) {
      const s = getComputedStyle(n);
      if (s.overflowX === 'visible' && s.overflowY === 'visible') continue;
      const p = paddingBox(n);
      const past = Math.max(p.left - box.left, box.right - p.right, p.top - box.top, box.bottom - p.bottom);
      if (past <= 0.5) continue;
      const scroller = [s.overflowX, s.overflowY].some((v) => v === 'auto' || v === 'scroll');
      const reachable = scroller && (n.scrollWidth > n.clientWidth + 1 || n.scrollHeight > n.clientHeight + 1);
      const margin = s.overflowClipMargin && s.overflowClipMargin !== '0px';
      out.push({
        ancestor: n.getAttribute('aria-label') || n.className || n.tagName,
        pastPx: past,
        result: reachable ? 'scrolled-out' : margin ? 'check-screenshot' : 'clipped',
      });
    }
    return out;
  };
  const items = [];
  const skipped = [];
  for (const el of document.querySelectorAll(SELECTOR)) {
    const name = el.getAttribute('aria-label') || el.textContent.trim().slice(0, 24) || el.tagName;
    if (!isDrawn(el)) { skipped.push(name); continue; } // not drawn, so not a collision candidate
    const box = el.getBoundingClientRect();
    items.push({
      name, el, box,
      // Text cut short inside the item itself (an ellipsized label).
      textCut: el.scrollWidth > el.clientWidth + 1 && getComputedStyle(el).overflowX !== 'visible',
      clippedBy: clipping(el, box),
      transformed: chain(el).some(moved),
    });
  }
  const pairs = [];
  for (let i = 0; i < items.length; i++) {
    for (let j = i + 1; j < items.length; j++) {
      const A = items[i], B = items[j];
      if (A.el.contains(B.el) || B.el.contains(A.el)) continue; // nested on purpose
      const a = A.box, b = B.box;
      const gapX = Math.max(b.left - a.right, a.left - b.right);
      const gapY = Math.max(b.top - a.bottom, a.top - b.bottom);
      pairs.push({
        a: A.name, b: B.name,
        // Axis-aligned border boxes. Positive: clear by this many px. Negative: overlap.
        bboxClearancePx: Math.max(gapX, gapY),
        transformed: A.transformed || B.transformed,
      });
    }
  }
  return {
    w: innerWidth, h: innerHeight, skipped, pairs,
    items: items.map(({ el, box, ...rest }) => ({ ...rest, left: box.left, right: box.right, top: box.top, bottom: box.bottom })),
  };
})()
```

Read the result this way:

- `bboxClearancePx` is the gap between two items' border boxes. Zero or negative means they touch or overlap. Report the number, for example `clearance -1.6 px`, not "looks fine". Pairs where one item contains the other are nested on purpose and left out.
- If a pair is `transformed` (the item or an ancestor is rotated, scaled, or placed on a motion path), its bounding boxes are larger than what is drawn, so a negative value may be a false alarm. Confirm it on a zoomed screenshot before you report a collision.
- `clippedBy` lists each ancestor that cuts overflow and that the item reaches past, by `pastPx`. `clipped` is a failure. `scrolled-out` means the ancestor can scroll to the item: not a failure if that scroller is intended. `check-screenshot` means an `overflow-clip-margin` may keep the part visible: decide on the screenshot.
- `textCut: true` means the item's own text is cut short, for example by an ellipsis. Report it, and decide against the design whether truncation is allowed there.
- `skipped` lists matches that are not drawn: no boxes, zero width or height, not `visibility: visible`, or under a fully transparent ancestor. They are not collision candidates.
- The snippet is a screening tool. Anything it cannot see (generated content, transformed parts, clip margins) is decided on a zoomed screenshot, and the evidence says which.
- Measure the empty state too, where the item may collapse, and the worst case from section 2b.

If the geometry cannot be measured in a pair (for example, the tool cannot evaluate JavaScript), report it as not measured with the reason. Do not claim "no overlap" for a dense area that was not measured.

### 2b. Worst-Case Content

In each dense area, render the worst case at every width, not just the typical data:

- the **longest label** the UI can show (the longest translation, or the longest string the code or data allows);
- the **maximum counter display**, for example `99+` if the cap is 99 (and the next value up if the UI shows one);
- **long names**, including a long unbroken word or email address, which does not wrap at spaces;
- the **empty state**: zero items, no count, no icon, no name.

Prefer content the app produces from real or fixture data. If the app cannot reach a case that way, inject the text into the same page, measure it, and mark the case `injected` in the evidence. An injected result shows the geometry under that text. It does not show that production data reaches it.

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
- geometry: <route> <width>x<height> <item A> / <item B> bbox clearance <n> px (negative = overlap; transformed: confirmed on screenshot yes|no); <item> clipped by <ancestor> <n> px <clipped|scrolled-out|check-screenshot>; <item> text cut yes|no; screenshot-only parts: <list> | none | or: <route> <width>x<height> not measured — <reason> | or: none
- worst-case: <route> <width>x<height> <case>: <content used, injected or real> — <result> | or: <case> not reachable — <reason> | or: none
- screenshots: <evidence-dir>/<file>.png, <evidence-dir>/<file>.png
- console errors: none | <count>, first: <message>
- network errors: none | <status> <method> <url>
- visual: yes | no — <reason>
```

Rules for the `visual:` line:

- `visual: yes` only when every route has a verified screenshot at every required viewport (360×780, 390×844 and 1440×900), meaning each pair was verified by (a) or (b) and its PNG is listed under `screenshots:`.
- Any DOM-only pair (step c), any missing viewport, or any missing screenshot makes it `visual: no`. List each such pair under `viewports:` with its reason.
- Any dense area that was not measured under `geometry:`, any overlap reported there (confirmed on a screenshot for transformed pairs), any `clipped` result, any part judged on the screenshot as cut off or overlapping, and any worst case that was not checked makes it `visual: no`. Name the items and the px numbers. A fix on the candidate needs a new run on the new head.
