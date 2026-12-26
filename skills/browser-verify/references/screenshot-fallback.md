# Viewports, Geometry, Owner Preview and Evidence

Read this before the first check of a UI change. It says what counts as evidence, and what to do when a tool cannot deliver it.

## 1. What counts as verified

Decide each pair of route and width on its own: `/settings` at 360 × 780 is one pair. A pair is verified only when a screenshot exists **and** `({ w: innerWidth, h: innerHeight })`, read in that same page, matches the requested size. A DOM snapshot is not a screenshot. Set the size again for every route, since some tools lose it on navigation.

Try these in order, and move on only with the pairs that are still open:

a. **The host's browser or preview tool.** Resize, navigate, capture, read the size.
b. **Headless Chromium over the DevTools protocol**, with any client or automation library:
   - Start it with a throwaway profile (`--user-data-dir=<temp-dir>`), never the user's, and close it afterwards.
   - Before you navigate, call `Emulation.setDeviceMetricsOverride` with `width`, `height`, `deviceScaleFactor: 1`, and `mobile: true` for the two phone sizes or `false` for desktop.
   - Wait until the changed content has rendered, not only for the load event. Check the size, then capture.
   - `chromium --headless --user-data-dir=<temp-dir> --screenshot --window-size=…` shows only that a route renders. It does not prove the width and cannot measure anything.
c. **Neither worked:** the pair is not visually verified. Report it with this line and claim nothing about its look:

   `visual: no — DOM-only, no visual check for <route> at <width>x<height>: <reason>`

If (a) gives the screenshot but cannot run the measurements, take them in (b) with the same size, data, language, theme and signed-in user.

**Where screenshots go.** If `git check-ignore -q .browser-evidence/` succeeds in the worktree, use that directory. Otherwise use a new `mktemp -d` directory, so that the checked commit stays unchanged. Never commit evidence, and add no ignore rule for it.

## 2. Dense areas

### 2a. Measure

Two boxes can overlap by a pixel or cut off text and still look fine in a screenshot. For each dense area at each width:

- Read the box of each visible part (tab, label, icon, badge) with `getBoundingClientRect()`, and report the clearance between neighbours in px. Zero or less means that they touch or overlap. A badge inside its own tab is no collision, but a badge on top of its label is.
- Check for cut-off parts: compare each box with every ancestor that clips overflow, and look for an ellipsis or more lines than fit.
- Boxes can mislead with scrollers, transforms, `::before` and `::after`, and absolutely positioned parts. If numbers and picture disagree, decide on a zoomed screenshot and say so.

What you could not measure is "not measured, because …", never "no overlap".

### 2b. Worst-case content

At each width, render and measure:

- the longest label the UI can show, translations included;
- the highest counter display, for example `99+`, and the next value up if there is one;
- a long name, and a long word without spaces, such as an email address;
- the empty state: zero items, no count, no icon, no name.

Use real or fixture data where you can. Otherwise inject the text into the page and mark the case `injected`: it shows how the layout holds, not that real data can get there. The empty state must come from the app itself, or it counts as unchecked.

## 3. Owner preview

When the owner wants to look at the running UI:

1. Start it as a background command that the host tracks, so that it has a task ID. Never detach it (`setsid`, `nohup`, `disown`, a bare `&`) and never run it as a service. The same goes for servers you start only for the checks.
2. Bind it to `127.0.0.1` on a stated port, unless the owner asked for network access.
3. Report the URL, the commit it serves, the task ID and how to stop it.
4. Stop it when the check is done, unless the owner wants to keep it. Then list it as **still running** in the handoff.

## 4. Evidence block

One block per UI change. Fill every line, with `none` where there is nothing.

```text
browser-verify evidence
- candidate: <full commit SHA, or base SHA + hash of the uncommitted diff>
- viewports: <route> <width>x<height> via (a) or (b), read as <w>x<h> | DOM-only — <reason>
- geometry: <route> <width>x<height> <part A> / <part B> clearance <n> px | <part> cut off <n> px | not measured — <reason>
- worst-case: <route> <width>x<height> <case>, real or injected — <result> | not reachable — <reason>
- use: <what the page is for> — <how far away it is, what loading and a failed read show> | not checked — <reason>
- screenshots: <path>, <path>
- console errors: none | <count>, first: <message>
- network errors: none | <status> <method> <url>
- visual: yes | no — <reason>
```

`visual: yes` needs a verified screenshot for every route at all three widths, every dense area measured without an overlap or cut-off part, and every worst case checked. Anything else is `visual: no` with the reason. A false alarm that a zoomed screenshot settled does not count against it.
