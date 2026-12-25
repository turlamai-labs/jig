# Jig design record

The formal workbench is designed here before it is implemented: an
interactive prototype in `design/prototype/`, user acceptance, then the
implementation in `public/`. Until that round, the window is the honest
face of the first slice.

## Principles (from the family design standard)

- The workbench shows what the tools report; it never invents state.
  Every number, path and log line on screen comes from an operation.
- A failure explains itself: the vendor's own words are shown, with the
  one action that resolves them when there is one.
- One operation set for people and agents; the UI never grows a feature
  the operation table does not have.

## Tokens

Semantic names and their use live in `design/prototype/shared.css`
(copied verbatim to `public/shared.css`). Jig-specific additions at the
end of the file: `.grid2` (two-column action forms), `.stack` (vertical
form layout), `.json` (raw operation answer), `.panel.sidebar` (tool
table column).

## Workbench (2026-12-24, multi-toolchain)

Measured on a 150 % display at 1440×900 (CSS viewport ≈ 945 px):

| Gate | Result |
| --- | --- |
| page-loaded, url | pass |
| tools-discovered (7 vendors; found here: CCS 21.0, IAR 9.70.2, J-Link) | pass |
| ccs-status, iar-status, keil-status | pass |
| log-tail (5 lines of the IDE log) | pass |
| err-arg / err-path (bad call, missing file never reaches a tool) | pass |
| history (the failed flash call is listed with its verdict) | pass |
| capture | pass |

### Run history panel (2026-12-25)

A fourth panel under the result, `section.panel.history` (max-height 240 px,
its own scroll): one `table.trace.history-table` row per recorded run —
time, operation, project, verdict, one-line summary — newest first, the
last 20. The vendor's own words are the summary when a run failed. A
row click shows the record; a record that names a log shows the end of
that log (`log_tail`) in the result panel. Empty state: one `.note` line.
Tokens: `.panel`, `table.trace`, `td.ok` / `td.err`, `button.quiet`.

Layout: tool cards in the left column select the toolchain; the action
forms below it are shared, fields that belong to one toolchain carry
`data-for` and are hidden for the others. At this viewport the action
rows stack (`.rows` collapses under 400 px per column).

## First-slice window (2026-12-24)

Measured on a 150 % display at 1440×900 (CSS viewport ≈ 945 px):

| Gate | Result |
| --- | --- |
| page-loaded, url | pass |
| tools-discovered (7 vendors, 3 found: CCS 21.0, IAR 9.70.2, J-Link) | pass |
| ccs-status (headless build, flash loader, log, service) | pass |
| log-tail (5 lines of the IDE log) | pass |
| err-arg / err-path (bad call, missing file never reaches a tool) | pass |
| capture | pass |

Capture: `racket verify.rkt` prints the screenshot path.

## Open design questions (prototype round)

- How the target view shows sessions, cores and memory reads next to
  the build/flash history.
- Whether the raw JSON pane stays as a developer affordance or moves
  behind a toggle.
- How a failed launch presents the IDE log lines (inline list vs. the
  log pane).
