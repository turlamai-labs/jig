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
| Boards | 280 px | board cards: identity, state, holder, last run; the add-board form below them |
| Timeline | flexible | header (run, status badge, run picker, open/close, then the run-to-compare-with picker), the action bar, the actions of the current run, and the live target strip docked at its foot |
| Agent | 380 px | the plan the agent wrote, the acceptance condition it is judged against, that judgement, the sign-off that makes it final, the conclusions with their anchors, the run's summary, and the button that exports the run as one file |

A timeline row, in this order, never rearranged: time · action · verdict
chip · duration · one-line result. Expanded, it shows the reason key, what
would settle it, the exact `jig … --flag` call, and the evidence ids it
produced, each of which opens the evidence pane without leaving the
timeline. Rows are the only place `verdict` colours appear in bulk. The
duration cell carries a fixed 28 px track before the number, filled by the
action's share of the run: fixed so the column never shifts, share so the
slow step is visible before it is read.

A compared row keeps the same five columns, with the status where the time
goes: same · changed · added · removed, then the operation, then both
runs' verdicts with an arrow between them. `same` rows stay in the list at
lower contrast, because two runs are only readable when they line up.

Closing a run is a judgement, so the close opens a dialog: the acceptance
condition in full, one line of what the run settled, and three answers —
met, not-met, undecided. On a closed run that line sits under the
acceptance condition, and a `met` carrying a failed or unknown action says
so in the warning colour instead of hiding it.

The run being written into carries a chip in the header, `live — toolchain
calls land here`, and the window re-reads it every five seconds: when an
agent drives the board through its own agent, the rows arrive under the
human's eyes instead of behind a refresh button. The chip is the honest
counterpart of the archive — it says which run will take the next action,
not that something is happening.

The target strip (the selected core's PC, register deltas since the last
action, serial tail with arrival times) wraps rather than scrolls
sideways; on a replay it says in one sentence that nothing is attached.

## Tokens

Semantic names and their use live in `design/prototype/shared.css`
(copied verbatim to `public/shared.css`); nothing in the bench changes
them. The bench places those tokens in `public/bench.css`: the three-column
grid, `.board` cards, `.row` with its verdict edge, `.chip` in the three
verdict colours, `.target-strip`, `.summary` and `.notes`. Shared
components reused as-is: `.panel`, `.panel-head`, `.field`, `.grid2`,
`.stack`, `.badge`, `.status`, `.note`, `.json`, `.dialog`.

### The specimen

`design/prototype/bench.html` is one page holding the window at its real
1440×900 with fixed sample data — a held AM261 board, twelve actions, a
scrub stopped at 22.1 s — and, below it, a board of the states that are easy
to get wrong: the three verdict chips, the three focus chips, the three run
badges, a row already happened / in flight / not started, and the two claims
the window must never break. It links the stylesheets the window itself uses
and has no logic, so it cannot drift: if the page and the window disagree,
the window is right.

It is a board for judging type, colour and density in a browser, not a
second application. The honest photograph comes from the WebView that draws
the product (`webview-navigate` at the `file://` URL, then
`webview-capture!`); a browser works too, at 1440 px or wider.


## Measured rounds

### The bench, three columns (2026-12-31)

The window that ships the new definition. `verify.rkt` runs the engine the
page calls, opens a run on a throwaway board with an acceptance condition,
records one ok action, one failed action through `session_act`, and one
failed action made straight at the operation table while the run is
focused, anchors a conclusion to them, checks that a silent close is
refused, closes it met (and reports the failures it carries), has a second
person sign it off and checks that a late note is then refused, then opens a
second, shorter run and diffs the two. It reloads the window so the capture
shows the result.

| Gate | Result |
| --- | --- |
| page-loaded, url | pass |
| tools-discovered (7 vendors; found here: CCS 21.0, IAR 9.70.2, J-Link) | pass |
| ccs-status, iar-status, keil-status | pass |
| log-tail (skipped with a sentence when this machine has no IDE log) | pass |
| err-arg / err-path (bad call, missing file never reaches a tool) | pass |
| history (the failed flash call is listed with its verdict) | pass |
| bench (board → run with acceptance → an ok action, a failed action through the run, a failed action made straight at the table → anchored note → silent close refused → close met with its conflict → read back → second run → diff, board free) | pass |
| i18n-aligned (en and zh name the same keys) | pass |
| capture | pass |

Capture: `racket verify.rkt` prints the screenshot path.

### The serial line (2027-01-02)

The one channel a target keeps even when no debugger is attached, and the one
the surface was missing: a boot log could not become part of a run.
`serial_tail` reads a port or a capture file and answers with the byte offset
the next call continues from, so a run holds the whole log as a series of
captures rather than one snapshot. Gate 9 exercises both shapes: a temporary
file stands in for the UART on a desk with no target (two lines read, then
`serial.quiet` from the offset the first answer returned), and the port reader
is named only when this machine has a port — an opened port that says nothing
is `unknown`, never a failure.

| Gate | Result |
| --- | --- |
| serial (file capture 2 lines → continue at offset → `unknown` when quiet; port reader named when one exists) | pass |

The gates of the bench round above still pass on the same machine.

The second half of the round was the surface: a capture opens as lines, with the
arrival time as a gutter and the counts as context, because a boot log read as
JSON is a payload rather than a record. A board also names its own port, so
`serial_tail board=<id>` reads the console of the board in hand — the port is a
property of the bench, not something to retype. The specimen carries a block for
it so the reading can be argued against without a target attached.

| Gate | Result |
| --- | --- |
| i18n-aligned (two new strings, both languages) | pass |
| capture (the specimen's new block, read at 1200 px) | pass |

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

## Settled by the bench round

- **The raw JSON pane is gone.** It is replaced by the evidence dialog: the
  bytes behind one action, opened from the row that produced them, with the
  evidence id as the address. A pane that shows the last answer of anything
  is a debugger's console, not a bench.
- **A replayed run says so in the header badge** (`closed — replay`), keeps
  its rows at full contrast, and disables the action bar. The target strip
  then says, in a sentence, that nothing is attached to the board: the
  archive reads, the live state does not pretend.
- **The agent column holds the plan and the conclusions, not a chat.** The
  conversation belongs to the agent the user already runs; Jig stores what
  the agent wrote and every anchor back to an action.
- **A run is judged, not bookmarked.** The acceptance condition is written
  before the first action and answered at the close; a run that declared one
  cannot be closed without saying met, not-met or undecided. Calling a run
  met while an action failed is allowed — pretending is not, so the surface
  prints the conflict.
- **The judgement is final only when someone else says so.** The sign-off sits
  under the judgement, on a closed run, behind a dialog that says what signing
  freezes: agreed or disputed, either way the archive stops taking actions.
  The closer cannot sign their own run, and a sealed run says so in the badge.
- **Comparing two runs is one click, not an export.** The header offers the
  previous run of the same board; rows are paired by what the action was, so an
  inserted step is `added` and the rows after it stay `same`, and a paired row
  whose verdict changed is `changed`.
- **The agent is not asked to book-keep.** A toolchain call made straight at
  the operation table is archived by the environment while a run is focused,
  so the agent keeps the working style it already has (call the tool, read
  the answer) and still leaves a run behind. `session_act` remains for the
  case where the caller wants the archive's bindings filled in — and to keep
  an action recorded once, not twice.
- **A run is handed over as one file, not a link.** `Export run` writes the
  whole run as Markdown — plan, actions with verdicts and reasons, conclusions
  with anchors, the commands to replay it — and the button names the file it
  wrote. The reader does not need Jig, a board, or this machine; a sealed run
  exports like any other, because the seal stops edits, not copies.
- **A stray run can be taken back, a signed one cannot.** `Remove run` sits
  beside `Export run` and is enabled only for a closed, unsigned run; its
  dialog says that the file goes and the evidence stays. A run being written
  into cannot vanish under the agent, and a signed run leaves this machine
  only as an export. That is the whole lifecycle of an archive: it exists, it
  is judged, it is signed, and then it is either handed over or deleted.
- **A capture is read as lines, not as the JSON it was stored in.** The bytes
  are stored payloads like every other answer, but a boot log is read line by
  line, with the arrival time in a gutter and the dropped count stated. The
  evidence dialog decides by what the payload is, not by which operation made
  it, so the rule holds for any future channel that answers in lines.
- **The port belongs to the board, not to the command.** `serial_tail board=`
  reads the UART that board records; naming the port again would be asking the
  person at the bench to repeat what the bench already knows. A board that
  names no port says so, rather than opening nothing and calling it quiet.
- **The window follows the run it is showing.** Three seconds, no refresh
  button to press: while a run is being written into, and after it closes
  until someone signs it. A redraw keeps the scroll where the person left it
  and re-opens the row they had open — an interface that jumps while you read
  is worse than one that is three seconds late.
- **The chip tells the truth in three states.** `live — toolchain calls land
  here` on the focused run; `idle — calls land in <run>` on an open run that is
  not the focused one, naming where they do go; `idle — nothing is watching`
  when no run is focused at all. No chip used to mean "not live", but it also
  looked like "this run is quiet", which is not the same claim.
- **Slow is shown as slow.** Each row's duration sits beside a small track
  filled by that action's share of the run, so the eighteen second flash is a
  full bar and the millisecond read is a stub before either number is read.
- **The run can be walked, not only read.** A scrub over the sum of the
  actions' durations — the work, not the wall clock, because the idle gaps
  between a flash and the next read are the thing to skip. Scrubbing dims what
  has not started and outlines the action in flight; playing runs at four
  times, which is roughly the gap it skips. Its track is thin and its buttons
  are text: it is a cursor over the list, not a media player.
  The number stays exact beside it.
- **A card that holds buttons is not a button.** A board card carries
  `Release` or `Remove` inside it, and interactive elements do not nest: the
  card is a div wearing `role="button"` and `tabindex="0"`, with the ring and
  the Enter/Space keys the real element would have had. The markup the browser
  parses is then the markup that was written — nesting a button in a button
  makes the parser close the card early and heap the rest of the panel on top
  of it.
- **A quiet line is not a failed one.** A port that opened and gave nothing
  back within the window answers `unknown` with `serial.quiet`, because a
  target that prints nothing is a fact about the target and the baud, not about
  the read. What arrived is one row on the timeline — how many lines, how many
  bytes, the last thing the target said — so the log from the boot that just
  failed sits beside the flash that preceded it and is read next.
- **The strip answers "what did it just say".** Behind the board's own facts,
  the target strip prints the last line the run captured and the time it
  arrived, read from that capture's evidence rather than by opening the port
  again. One fetch per session load, not a live tail: the strip is where a
  glance lands, and a glance must not cost a driver call. Two lines of strip
  when the target has spoken, and nothing when it has not.

## Still open

- The strip's memory and program-counter fields still have no probe behind them
  on this machine: the serial line is real, the register half is not attached.

