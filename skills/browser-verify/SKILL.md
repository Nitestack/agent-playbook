---
name: browser-verify
description: Check a UI change visually in a real browser on the exact head before calling it done. Covers routes, mobile and desktop widths, console errors, network failures, focus and empty states. Use when a task changes web UI, layout, routing or client-side API behavior.
---

# Browser Verify

Unit tests and `curl` do not show that a page works. A UI change is checked in a real browser, on the exact head it will merge from.

## Checklist

1. **Serve the exact head.** Build or run the dev server from the head commit being verified. Never a stale build or a cached artifact.
2. **Drive a real browser.** Prefer the browser the host provides, such as T3 Code's `preview_*` tools, so the owner can watch. Otherwise use headless Chromium. See `references/screenshot-fallback.md` for the viewport rules and the fallback order.
3. **Check each changed route** at a mobile width (390 × 844) and a desktop width (1440 × 900):
   - take a screenshot and check layout, contrast, overflow and wrapping;
   - check keyboard focus and every control you changed: buttons, forms, dialogs and links;
   - exercise at least one error or empty state where the change makes one reachable.
4. **Check the console and network.** Expect no `console.error` entries, no uncaught page errors and no unexpected 4xx or 5xx responses on the happy paths.
5. **Clean up.** Stop the servers and close the preview tabs you opened. Keep an owner preview only when the owner asked for one, and report it as still running with its stop command.
6. **Report with evidence.** Name the exact head SHA, the routes and widths checked, the screenshot paths, and the console and network results. End with the evidence block from `references/screenshot-fallback.md`, including its `visual: yes|no` line. A missing screenshot is reported as `visual: no`, never left out.

Any later change to the UI needs a new run on the new head.
