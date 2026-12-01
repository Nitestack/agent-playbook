---
name: browser-verify
description: Check a UI change visually in a real browser on the exact head before calling it done. Covers routes, narrow, mobile and desktop widths, element geometry in dense areas, worst-case content, console errors, network failures, focus and empty states. Use when a task changes web UI, layout, routing or client-side API behavior.
---

# Browser Verify

Unit tests and `curl` do not show that a page works. A UI change is checked in a real browser, on the exact head it will merge from.

## Checklist

1. **Serve the exact head.** Build or run the dev server from the head commit being verified. Never a stale build or a cached artifact.
2. **Drive a real browser.** Prefer the browser the host provides, such as T3 Code's `preview_*` tools, so the owner can watch. Otherwise use headless Chromium. See `references/screenshot-fallback.md` for the viewport rules and the fallback order.
3. **Check each changed route** at three widths: narrow phone (360 × 780), mobile (390 × 844) and desktop (1440 × 900):
   - take a screenshot and check layout, contrast, overflow and wrapping;
   - check keyboard focus and every control you changed: buttons, forms, dialogs and links;
   - exercise at least one error or empty state where the change makes one reachable.
4. **Measure dense areas.** For tab bars, nav rails, badges, chips, toolbars and anything else with a fixed width, measure the rendered boxes with `getBoundingClientRect()` at each width, and report overlap and clipping in px. Screenshots alone do not prove there is no collision. Procedure and snippet: `references/screenshot-fallback.md`, section 2a.
5. **Test worst-case content.** In each dense area, check the longest label, the maximum counter display (for example `99+`), long unbroken names and the empty state (zero items, no icon, no name), at every width.
6. **Check the console and network.** Expect no `console.error` entries, no uncaught page errors and no unexpected 4xx or 5xx responses on the happy paths.
7. **Clean up.** Stop the verification servers you started and close the preview tabs you opened. Keep an owner preview running only when the owner asked for one. Report it as still running with its URL, task ID and stop action (see `references/screenshot-fallback.md`, section 3).
8. **Report with evidence.** Name the exact head SHA, the routes and widths checked, the screenshot paths, the geometry numbers, the worst-case results, and the console and network results. End with the evidence block from `references/screenshot-fallback.md`, including its `visual: yes|no` line. A missing screenshot is reported as `visual: no`, never left out.

Any later change to the UI needs a new run on the new head.
