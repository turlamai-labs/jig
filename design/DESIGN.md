# Jig design record

The surface is designed here before it is implemented: an interactive
prototype in `design/prototype/`, acceptance, then the implementation in
`public/`. Tokens live in `design/prototype/shared.css`; `public/shared.css`
is a verbatim copy checked by CI.

## Taste

What this product is allowed to feel like, in the order it decides things.

1. **The board comes first.** Opening the app answers "which boards are
   here and who is on them", not "welcome". A bench with no board is the
   empty state and it says how to get one.
2. **Physical facts are never hidden.** Probe model and serial, target
   part, supply voltage, reset count, flash duration, the moment power
   dropped. If the tool knows it, the surface shows it; a hidden physical
   fact is a future lie.
3. **Every conclusion has an anchor.** A sentence like "the DMA never
   started" must be clickable down to the log line or the register
   snapshot that says so. No anchor, no sentence — the surface shows
   `unknown` and what would settle it.
4. **Slow is shown as slow.** Flashing takes eighteen seconds and opening
   a session takes eleven. Show progress and the expected remainder; never
   a spinner that pretends the work is fast.
5. **The agent's actions are objects.** Each one can be refused before it
   runs, inspected after, replayed later and compared with the last. The
   agent is never a voice coming out of a vent.
6. **Text is the interface.** Every control can print the exact command it
   ran, and that command reproduces the action. The CLI and the window are
   the same surface at two densities.
7. **Silence is an error.** A panel with nothing to say says why it has
   nothing to say. A blank target view is a bug, not a calm interface.
8. **Three states, three colours.** `ok`, `fail`, `unknown`. No fourth
   tone for decoration, no animation that carries meaning the data does
   not.

## Layout

Three columns, fixed order, the middle one is the product:

| Column | Width | Holds |
| --- | --- | --- |
| Boards | 280 px | board cards: identity, state, holder, last session |
| Timeline | flexible | actions of the current session, newest at the bottom; the live target strip is docked at its foot |
| Agent | 380 px | plan, conversation, conclusions with anchors |

A timeline row, in this order, never rearranged: time · action · verdict
chip · duration · one-line result. Expanded, it shows the evidence ids it
produced, each of which opens the evidence pane without leaving the
timeline. Rows are the only place `verdict` colours appear in bulk.

The target strip (the selected core's PC, register deltas since the last
action, serial tail with arrival times) is one line high and scrolls
horizontally; it never reflows into a second row.

## Tokens

Semantic names and their use live in `design/prototype/shared.css`
(copied verbatim to `public/shared.css`). Jig-specific additions at the
end of the file: `.grid2` (two-column action forms), `.stack` (vertical
form layout), `.json` (raw operation answer), `.panel.sidebar` (board
column).

## Measured rounds

### Workbench, one panel per toolchain (2026-12-24, retired 2026-12-31)

Superseded: a panel per vendor is a table of verbs, not a bench. The
measurements stand as history for the window that shipped them.

| Gate | Result |
| --- | --- |
| page-loaded, url | pass |
| tools-discovered (7 vendors; found here: CCS 21.0, IAR 9.70.2, J-Link) | pass |
| ccs-status, iar-status, keil-status | pass |
| log-tail (5 lines of the IDE log) | pass |
| err-arg / err-path (bad call, missing file never reaches a tool) | pass |
| history (the failed flash call is listed with its verdict) | pass |
| capture | pass |

Capture: `racket verify.rkt` prints the screenshot path.

## Open questions

- Whether the raw JSON pane survives as a developer affordance or moves
  behind a per-row disclosure.
- How a replayed session shows "this is not a live board" without turning
  the timeline grey and unreadable.
- Whether the agent column keeps the conversation or only the plan and
  the conclusions, with the conversation left to the user's own agent.
