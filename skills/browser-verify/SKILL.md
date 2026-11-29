---
name: browser-verify
description: Verify a UI change in a real browser against the exact candidate build before claiming it done, checking routes, console errors, network failures, focus and empty states. Use when a task changes web UI, layout, routing or client-side API behavior.
---

# Browser Verification Protocol

Use this whenever a task changes web UI, layout, routing or client-side API behavior. Unit tests and `curl` do not prove that a page works.

## Checklist
1. **Serve the exact candidate build.** Use a freshly built bundle or the live dev server of the current worktree. Never a stale build or a cached artifact.
2. **Drive a real browser.** Use the browser tooling the session provides, ideally in a way the user can watch; see `README.md` for host mappings. Do not rely on `curl` or unit tests alone.
3. **Check every changed route and interaction:**
   - Capture a screenshot frame of the page at the mobile and desktop widths, and inspect layout, contrast, overflow and responsive behavior. Success is per route and width: a screenshot counts only when `innerWidth` and `innerHeight` match in the same page. If any route and width pair is not verified this way, or the owner wants to look at the UI, read `references/screenshot-fallback.md`.
   - Check keyboard focus and every interactive control: buttons, forms, dialogs and links.
   - Expect zero `console.error` entries, zero uncaught page errors, and zero unexpected HTTP 4xx or 5xx responses on happy paths.
   - Exercise at least one error or empty state where the change makes one reachable.
4. **Clean up.** Stop every verification server you started for these checks, and close any preview tab you opened. An owner preview that the owner asked for is the exception: keep it running and list it as still running in the report, with its URL and stop command, until the owner is done or runs that command (see `references/screenshot-fallback.md` section 3).
5. **Report.** List the exact URLs and routes checked, what was observed, and any failures with their output. End with the evidence block from `references/screenshot-fallback.md`, including its `visual: yes|no` line. Missing visual evidence is reported as `visual: no`, never omitted. A UI verdict counts only with this evidence on the exact candidate build: the build SHA, the routes checked, and screenshot paths or a recording. A headless `curl` or an HTTP 200 is not evidence. Record the **verified candidate SHA or build identity**. For uncommitted work, record the pre-commit worktree state instead: the base SHA plus a hash of the diff. Bind the record to the final candidate; any later change needs a new run. For a PR, the report carries the line `UI evidence: <full head SHA> (browser-verify: <evidence-dir>)` followed by ` pass`, where the SHA is the committed head the run served and `<evidence-dir>` is a nonempty path to its screenshots or recording. The line is emitted only on a full pass: every changed route and width verified with `visual: yes`, zero failures in the checks of item 3, and the run made on the exact committed head. A failed check, `visual: no`, a fallback without verified screenshots, or a headless-only run emits no `UI evidence:` line, and the UI approval is withheld. The coordinator copies the line into the verdict (`blind-review` section 5) only when it is present. Uncommitted work has no head SHA, so it never produces that line.
