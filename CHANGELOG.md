# Changelog

All notable changes to Jig are documented here. Format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versions are
semver.

## [Unreleased]

### Fixed

- **The release pipeline builds what it says it builds.** Every job installs
  the Racket it calls; the Windows job runs its bash steps under bash, so the
  family glaze pin is no longer expanded to nothing (`${VAR}` is not
  interpolation in PowerShell) and the build stops compiling against glaze
  main; and the macOS bundle gets the `.icns` copied in, `CFBundleIconFile`
  written and `com.turlamai.jig` as its identifier before it is re-sealed and
  notarized, because the pinned glaze leaves all three to the app.

## [0.1.0] - 2027-01-02

The first release: the embedded ADE as an environment layer — a board, a run
that records what happened, and the evidence behind every answer — with one
operation table behind two agent faces (MCP and command line) and a window that
reads the same record. It carries the whole history below, including the first
slice that was never published.

### Added

- **The serial line is part of the record.** `serial_tail` reads what the target
  printed on its UART — from a live port (`port`, `baud`, read for `seconds`
  through the platform's own reader, in a child process so a wedged driver can
  be killed) or from a capture file a terminal is already writing (`path`, with
  `since` continuing from the byte offset the previous answer returned). The
  answer carries the lines, their bytes, the source and, for a file, the offset
  to continue from; a port that opened and stayed quiet is `unknown`
  (`serial.quiet`), not a failure, and a port this computer does not have is
  named as such instead of being tried. `serial_ports` answers which ports exist
  before one is named, and `serial_tail board=<id>` uses the port that board
  records, so reading the console of the board in hand does not mean typing the
  port again; a board that names no port says so instead of opening nothing.
  While a run is focused the capture lands in it as an
  action, so a boot log joins the archive instead of living in a scrollback:
  the timeline row says how many lines arrived, how many bytes, and what the
  target said last. The window opens that capture as lines with their arrival
  times rather than as stored JSON, the target strip prints the last line the
  run captured with the time it arrived, and the specimen shows the reading.

- **The record lands whole or not at all.** Boards, runs, evidence and the focus
  pointer are written to a temporary file beside the target and renamed over it,
  so the window and the next agent never read half a board list or half a run.
  The temporary is a hidden sibling, which keeps a leftover from a killed
  process visible in the directory instead of mixed in with the archives; the
  rename is retried briefly, because on Windows a reader holding the file makes
  it fail for a moment.

- **The design has a specimen to argue against.** `design/prototype/bench.html`
  holds the window at its real size with fixed sample data — a held AM261
  board, twelve actions, a scrub stopped inside the flash — and, below it, a
  board of the states that are easy to get wrong: the three verdict chips, the
  three focus chips, the three run badges, a row already happened / in flight /
  not started, and the two claims the surface must never break. It links the
  stylesheets the window itself uses and has no logic of its own, so it is a
  picture of the product rather than a second implementation of it.

- **A run can be walked by the time it took.** The timeline gains a scrub over
  the sum of the actions' durations — the work, not the wall clock, so the idle
  gaps between a flash and the next read are skipped instead of watched.
  Scrubbing dims the actions that have not started and outlines the one in
  flight, with `elapsed / total` beside it; `Play` walks the run at four times
  and `End` returns to the whole archive. The bar appears only when there is
  real time in the run (half a second of work), so a run of milliseconds is
  still read as a list rather than scrubbed as a film.
  `tests/bench-test.rkt` also holds a forty-action morning (161 assertions):
  the window asks for the tail of the list, so the summary counts all forty and
  a tail of ten is numbered 31 to 40.

- **The window keeps up with the run it is showing.** The bench redraws the
  selected run every three seconds while it is still being written into —
  whether the actions come from `session_act` run anywhere or from toolchain
  calls made straight at the operations while the run is focused — and keeps
  watching a closed run until someone signs it, because the reviewer may be at
  another desk. It redraws only when something actually changed: the
  comparison is a signature over status, decision, seal and the summary counts,
  not over the rows on screen, so a run longer than the fifty rows the window
  asks for is still seen to grow. The scroll stays where the person left it
  unless they were at the last row (then it follows the new row), and a row
  they opened stays open.

- **A stray run can be taken back.** `session_remove` deletes one archive
  file, under the same two rules the rest of the archive has: an open run is
  being written into (`session.open`) and a signed run is final
  (`session.sealed`, export it instead). Evidence stays — it is content
  addressed, and another run may cite it. The window gains a `Remove run`
  button beside `Export run`, enabled only for a closed unsigned run, behind a
  dialog that says what is deleted and what is kept.

- **The run leaves the tool.** `session_export` writes one archived run as a
  Markdown file — target, plan, acceptance condition, decision, sign-off, every
  action with its verdict, reason, duration and evidence ids, the conclusions
  with their anchors, and the commands to replay it — so it can be attached to
  a ticket or mailed to someone who does not run Jig. `path` defaults to
  `exports/<session>.md` under the data root; the file is written UTF-8
  whatever the console is. A sealed run exports like any other: the seal stops
  edits, not copies. The window gains an `Export run` button in the Agent
  column that names the file it wrote.

- **A duration bar per action.** Each timeline row carries a small track whose
  fill is the action's share of the run, so an eighteen second flash and a one
  millisecond read read as what they are before the number is read. The number
  beside it stays exact.

- **A second person makes the run final.** `session_sign` takes a closed run,
  the signer's name, a note and `answer` (`agreed` or `disputed`); either
  answer writes `signed`, `signedBy`, `signedAnswer` and `signedNote` and
  **seals** the archive: from then on `session_act`, `session_note`,
  `session_close` and a second `session_sign` are refused with
  `session.sealed`. An open run is refused with `session.open`, and the person
  who closed the run cannot sign it (`session.self-signed`) — the runner
  judges, someone else makes it final. The window gains a sign-off button on a
  closed run, a dialog that says what signing freezes, a signed line under the
  judgement, and a `sealed — signed off` badge.

- **A diff lines up by what the action was.** `session_diff` pairs the two runs
  with a longest common subsequence over the operation names instead of by
  index, so one inserted step no longer pushes every later row into `changed`:
  the inserted row is `added`, the rows after it stay `same`. Paired rows whose
  verdict, reason or message differ are still `changed`, and unpaired leftovers
  keep their own run's number.

- **A toolchain call lands in the run, without a second call.** A run is
  focused when it opens (`_focus` in the sessions directory, set again by
  `session_act`, moved or cleared by `session_focus`). Every recorded
  operation — `ccs_build`, `ccs_flash`, `iar_build`, `jlink_flash`, the
  memory reads — appends itself to the focused run with its verdict, its
  reason key, its duration and its evidence, and the answer gains an
  `archived` field naming the row (`session`, `n`, `verdict`, `reason`).
  An agent that calls the toolchain the way it already does therefore
  leaves a run behind, instead of a session bookkeeping step it has to
  remember. A call that fails is archived too, and a call that ran out of
  time is `unknown` rather than `fail` (`verdict-of-error-code`). Closing a
  run clears the pointer, so a closed run never takes a later action.
  `session_show` and `session_list` say which run is focused, the window
  prints `live — toolchain calls land here` on it, and polls every five
  seconds so the human watches an agent's actions arrive.

- **A run is judged, not bookmarked.** `session_open` takes an
  `acceptance` condition beside the plan; `session_close` takes
  `decision` (met, not-met, undecided) and `author`. A run that declared
  an acceptance condition cannot be closed without answering it — the
  close fails with `session.decision-unstated` instead of silently
  stamping the file. Closing a run met while an action failed or stayed
  unknown is allowed and answers `conflict: true`, which the window prints
  in the warning colour. The archive gains `acceptance`, `decision` and
  `closedBy` fields; `session_show` returns them, and the close dialog
  asks the judgement rather than offering a bare button.

- **Two runs on one line each.** `session_diff` names every row instead of
  flagging a boolean: `same`, `changed` (operation, verdict, reason or
  message differ), `added` (only in the second run) and `removed` (only in
  the first), each carrying both sides' verdicts, durations and evidence
  ids. The window's header offers the previous run of the same board, and
  comparing shows the two runs aligned, `same` rows at lower contrast.

- **The bench, as code (2026-12-31).** The three objects the new definition
  rests on now exist in the engine and the window: `shared/engine/verdict.rkt`
  (ok / fail / unknown, a closed set of reason keys such as `tool.missing`,
  and the `next` sentence that says what would settle an unknown),
  `shared/engine/board.rkt` (boards.sexp, one holder at a time, a lease that
  expires instead of blocking forever, the last run that touched the board),
  and `shared/engine/session.rkt` (one line per action in
  `sessions/<id>.sexp`, evidence stored by content, notes with anchors, a
  diff between two runs). Fourteen operations join the table, so the CLI,
  the MCP server and the window all reach them: `board_list`,
  `board_add`, `board_note`, `board_acquire`, `board_release`,
  `board_remove`, `session_open`, `session_list`, `session_show`,
  `session_act`, `session_note`, `session_close`, `session_diff`,
  `evidence_show`. `session_act` runs any operation of the table inside a
  run and records the verdict instead of raising, which is what makes a
  failed flash an archived fact rather than a lost error. `tests/bench-test.rkt`
  (161 assertions) and a new verify gate cover the loop add board → open run
  → three actions with opposite verdicts (one made straight at the operation
  table while the run is focused) → anchored note → judged close → second
  person's sign-off sealing it → read back → diff a second run.

- **Three-column surface** (`public/index.html`, `public/bench.css`,
  `public/app.js`): boards, the timeline of one run, and the agent's column,
  rebuilt to the taste rules in `design/DESIGN.md`. Every state the window
  shows comes from `api/op`; a row carries time, operation, verdict chip,
  duration and the result sentence, and opens to show the stable reason,
  what would settle it, the evidence ids and the equivalent `jig … --flag`
  call. A closed run reads back with no board attached. The old
  per-toolchain panel and its string table are gone.

### Changed

- **Four source files lost the marks of an earlier rewrite.** `board.rkt`,
  `ops.rkt`, `tests/bench-test.rkt` and `verify.rkt` each began with a UTF-8
  byte-order mark, and five em dashes in their comments had been mangled into
  two characters of another encoding by a tool that read them as bytes. The
  BOMs are gone and the dashes read as punctuation again.

- **A board card is no longer a button inside a button.** Each card carries its
  own `Release` or `Remove` button, and interactive elements do not nest; the
  card is now a div wearing `role="button"`, `tabindex="0"` and the Enter/Space
  keys, so it is still reachable from the keyboard and still reads as a button.
  The browser had been closing the card early and heaping the rest of the
  boards panel on top of it, which only showed when the markup was written by
  hand in the design specimen.

- **The focus chip is a sentence, not a headline.** `live — toolchain calls
  land here` was set in the shared chip's uppercase, which turned a one-line
  statement into shouting. The chip now keeps its own case and size.

- **A toolchain call with no run watching says so.** A recordable operation
  now answers `archived` in every case: the row itself (`session`, `n`,
  `verdict`, `reason`) when a focused run took it, `false` when no run was
  focused, and `"lost"` when a run was watching but the write failed. Before,
  the field was simply absent when nothing watched, so an agent could not tell
  a recorded flash from one that left no trace at all. The window's header chip
  tells the same truth for the human: an open run that is not the focused one
  now shows `idle — calls land in <run>` (or `idle — nothing is watching`)
  instead of no chip at all, which read as "this run is being written into".

- **A status answer reads as a sentence, not a log path.** `ccs_status` rows
  said `log #f` in the result column; they now say `IDE service up on port
  12345` or `IDE service not running`, and the log path is only used when it
  is a path.

- `run-operation` re-keys a route body to string keys before validating it,
  so a page call means the same thing as the CLI call (a JSON object carries
  symbol keys, the operation table names its parameters with strings; before
  this, `session_list` from the window failed with `invalid-args` while the
  same call on the command line worked).

- **Product definition reset (2026-12-31).** Jig is no longer described
  as an operation layer over vendor debug services; it is the environment
  layer of an embedded ADE, built on three first-class objects — board,
  session, evidence — with a three-state `verdict` and a stable `reason`
  contract on every action. `docs/PRODUCT.md` rewritten, `docs/ADE.md`
  added (the failure modes that retired the old framing, measured on this
  bench), `design/DESIGN.md` now carries the surface taste and the
  three-column layout, `AGENTS.md` invariants follow. Code migration is
  tracked in the issues that this change opened; the operation table still
  exposes the old vendor verbs until the bench slice lands.

### Added

- **CCS run control** (`shared/engine/ccs.rkt`, `shared/engine/ops.rkt`):
  the remaining debug-service verbs behind one table — `ccs_resume`
  (returns when the target halts again), `ccs_pause`, `ccs_step`
  (`kind` over|into|out), `ccs_restart`, `ccs_reset`, `ccs_load`,
  `ccs_evaluate`, `ccs_stack`, `ccs_variables`, `ccs_breakpoint_set`,
  `ccs_breakpoint_remove`, `ccs_breakpoints`, `ccs_breakpoints_clear` and
  `ccs_output` (C I/O console). `sessionId` is optional and falls back to
  the active session. The workbench gets a run-control row (resume, pause,
  the three steps, restart, evaluate) for the session chosen in the
  memory form. Verified against a live XDS110 session on AM261x
  (launch, connect, load, evaluate, stack, step, restart, debug output):
  IDE-style paths keep the slash after the drive letter (every launch
  failed on "Unable to read file" before), breakpoint calls take
  `sessionId`, `ccs_load` reports the call's outcome,
  `ccs_resume`/`ccs_step` wait until the target has actually run and
  halted again, and `ccs_output` carries the target's debug output
  beside the C IO text. A breakpoint set through the service is listed
  but not honoured on `continue` (vendor side, documented).
- **IAR adapter** (`shared/engine/iar.rkt`): `iar_status`, `iar_build`
  (`iarbuild -make|-build -log all`, error/warning counts and the
  diagnostic lines, full log saved), `iar_flash` (the project's batch
  debug settings prepared with `iarbuild -cspybat_cmds`, downloaded by
  `cspybat --download_only` with the project's own probe and flash loader
  settings) and `iar_read_memory` (a short batch session running a Jig
  macro that prints the words). A missing build output is reported as
  such before cspybat runs. `iar_run` downloads the image, sets an
  optional breakpoint (`main`, `{file.c}.line.col` or an address) and
  reports the PC where the target stopped — at the breakpoint or at the
  time limit — in one batch session that releases the probe at the end.
  The workbench has a matching "Run to breakpoint" form.
- **IAR debug sessions** (`shared/engine/thrift.rkt`,
  `shared/engine/iar-cspy.rkt`): a Racket client of C-SPY's Thrift
  services (the interface IAR's own `cspy-py` drives, taken from its
  published IDL; no vendor code is bundled or imported). Jig starts
  `CSpyServer2` itself, answers the frontend, library-support and event
  callbacks, loads the project's image with its own debug settings and
  offers `iar_debug`: one session that runs a plan of steps — `run`,
  `go`, `step`, `halt`, `break`, `remove`, `breakpoints`, `eval`,
  `locals`, `stack`, `registers`, `memory`, `terminal`, `state` — and
  answers each step's result or error text, then releases the probe.
  The session settings come from the same `iarbuild -cspybat_cmds`
  files the batch tools use (`iar_session-configuration`), so the probe,
  interface, flash loader and device macros are the project's own.
  `startSession` is byte-identical to the vendor client's; a loopback
  test covers the protocol, oneway callbacks and the vendor's bool
  encoding.
- **csolution adapter** (`shared/engine/csolution.rkt`): `csolution_status`
  (cbuild and pyOCD on this host; `CSOLUTION_EXE`, `CBUILD_EXE` and
  `PYOCD_EXE` override the lookup), `csolution_targets` (the `target-types`
  of the solution file), `csolution_build` (`cbuild <solution>
  --active <target-type> [--rebuild]`, log saved, error and warning
  counts) and `pyocd_flash` (`pyocd load --cbuild-run <file>`, the file
  found by target under the solution directory or given explicitly). The
  workbench has the same status, build and flash forms as the other
  toolchains.
- **Probe tools** (`shared/engine/probe.rkt`): `jlink_status`,
  `jlink_flash` (J-Link Commander with a command file: `loadfile`,
  reset, go; the device is named on the command line so Commander
  never asks), `jlink_read_memory` (`mem32`), `openocd_status` and
  `openocd_flash` (OpenOCD's `program ... verify reset exit`). Each
  action is one process run that connects, does its work and
  disconnects; the words of a missing probe or target come back as
  `err-probe-target` with the tool's output. The workbench shows the
  probe forms (device, interface, speed, config files) and a target
  panel with what the last operations saw.
- **Keil adapter** (`shared/engine/keil.rkt`): `keil_status`,
  `keil_targets`, `keil_build` (`UV4.exe -b|-r -j0 -o log`, exit codes
  as the µVision guide states them) and `keil_flash` (`UV4.exe -f`).
- **Workbench**: one panel for every toolchain — pick a tool on the
  left, see what it reports, build/flash/attach from the same forms;
  results show a one-line verdict, the lines that explain it and the raw
  answer on request. Project files are remembered per toolchain.

### Added

- **Run history**: every build, download, debug session and memory read
  is kept in `<data dir>/history.jsonl` (newest last, bounded). Each
  record carries the time, the operation, the project, the verdict, one
  line of summary — the vendor's own words when it failed — and the log
  that holds the full output. `history_list` reads it (by tool, a limit),
  `log_tail` reads the end of a log by path; the workbench lists the last
  runs and shows a record's log on click. Status and list calls are not
  recorded.
- **Real-tool acceptance** (`scripts/real-tools.rkt`): runs the operations
  against the vendor tools installed on the machine — CCS's debug
  service when the IDE is open, a real incremental IAR build and download
  when a project is given — and prints PASS / FAIL / SKIP with the
  vendor's own words. CI has none of these tools; this is run on a
  machine that has them.

### Fixed

- **CCS client against the real IDE.** The HTTP layer was written against
  an older `http-sendrecv` (Racket 9 changed its arguments, its header
  format and its answer headers), the port was read from the first number
  of the IDE's port file — the install directory's version — instead of
  the debug server's own port, and the handshake lacked the
  `Content-Type` the transport requires. Against the running IDE the
  service now answers (`ccs_sessions`, `ccs_state`); a failed handshake
  reports its cause next to the "enable AI support" hint.

## [0.0.1] - 2026-12-24

The first slice, kept as history: it was never published. Everything below was
carried into 0.1.0, the first release.

### Added

- **Operation table** (`shared/engine/ops.rkt`): the one contract every
  entry point is derived from — tool discovery, CCS status and IDE log
  tail, headless build (`ccs-server-cli`), flash (`dslite`), debug
  session launch, sessions, cores, connect, target state, memory reads,
  disconnect, terminate. The command line (`keel/cli`) and the MCP
  server (`mcp-stdio`) are thin adapters over it.
- **CCS adapter** (`shared/engine/ccs.rkt`): locates the installation,
  the IDE's debug service (port file under `%TEMP%\ccs-ai`) and the IDE
  log; speaks MCP over streamable HTTP to the IDE's debug server
  (initialize, session header, SSE or JSON replies); registers a
  `jig-attach` launch configuration when a `.ccxml` is given and judges
  success by a new session appearing. A failed launch answers with the
  IDE log lines written during the attempt.
- **Tool discovery** (`shared/engine/discover.rkt`): the vendor host
  table (CCS, IAR, Keil, csolution, GCC, J-Link, OpenOCD — which systems
  each exists on) and what is installed here; scanning uses
  `directory-list` because `file/glob` cannot match a wildcard in a
  parent segment of a Windows path.
- **Desktop app** (glaze line): a first-slice workbench window (tools on
  this computer, CCS state, build/flash/debug actions, raw operation
  results), bilingual strings, About dialog with the update entry.
- **Release infrastructure** (family "infrastructure first" kit): signed
  update engine and routes, `release.yml` that refuses to release
  without the signing key, version consistency checks, update manifest
  and feed verification scripts.
- **Tests**: engine unit tests against a fake CCS service (no probe, no
  board), operation-table / CLI / MCP contract tests, native-UI
  acceptance script (`verify.rkt`).
