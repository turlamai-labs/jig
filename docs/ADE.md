# An ADE for embedded work

Why the "MCP server around the vendor debugger" answer fails, what is
different about an ADE here, and the contract Jig is built on.

## 1. What actually goes wrong when an agent drives a debugger

Measured on the bench in this repository (CCS 21.0 + XDS110 on AM261x,
IAR EWARM 9.70.2), not inferred from documentation.

| Symptom the agent hits | Root cause | What Jig does instead |
| --- | --- | --- |
| The answer is four thousand lines of vendor output; nobody knows whether it passed | the tool's exit path is text, and the verdict is buried in it | every action returns a `verdict` and a stable `reason` code; the raw stream becomes evidence attached to it |
| "Failed" is the whole diagnosis | probe already in use, license missing, flash algorithm mismatch, workspace not trusted, missing VC++ runtime, real timeout — all look identical | a closed reason vocabulary, one per cause, each naming the action that clears it |
| The call hangs for four minutes and then reports failure | the vendor debug engine fails to start and waits out its own timeout without saying so | a deadline per action and a probe of readiness before the long call |
| Session ids, core ids and breakpoint handles are passed back and forth in the agent's context | the vendor service keeps the state; the agent has to remember it | the session holds its own state; an action addresses a session, not a bag of ids |
| Nothing can be re-run, so nothing can be learned | a one-shot process per call (`cspybat`), no record of what was true | a session archive on disk: actions, evidence, timings, replayable and diffable |
| A breakpoint is accepted and then run straight past | the vendor's own service lists it but does not stop on it | a verdict of `unknown` rather than a lie, plus the fallback that does work (steps, restart) |
| The slow loop is treated like a fast one | flash is minutes, not milliseconds; eleven seconds just to open a session | real progress and expected duration on screen, and a session that stays open instead of being reopened |
| The tool's own API is experimental and moves | newly opened vendor MCP servers say so themselves | adapters are pinned and version-reported; the contract above the adapter does not move |

The common shape: **the vendor hands back text and state; the agent
needs judgement and memory.** Everything below follows from that.

## 2. Four elements, translated

An ADE in software engineering is organised around supervising agents:
isolation, session model, supervision, review. Those four are defined by
"several agents edit the same repository". On a bench, the scarce thing
is a physical board, so the four land somewhere else.

| Element | Software ADE | Embedded ADE |
| --- | --- | --- |
| Isolation | git worktree or container per agent | one board per session, reserved and locked; a board cannot be cloned |
| Session | agent conversation plus a branch | one target run, open to close, archived |
| Supervision | status of each agent: working, waiting, done | the live target, who holds the board, and what the last action did to it |
| Review | file-by-file diff | the evidence chain: snapshots, serial timeline, timings, action audit |

So the centre of gravity is not a diff view. It is **a timeline of runs**.

## 3. The three objects

### Board

Identity is physical, not nominal: probe serial number, target part,
serial port, optionally the power channel. A board carries:

- `state`: `free` / `held` / `fault`
- `holder`: a person or an agent, with the session id it holds
- `last`: the last session on it, its verdict and its end reason
- `notes`: what the bench knows about this one, e.g. "second boot stage
  needs the FPGA configured first"

Reservation is a lock with an owner and a lease. An agent that dies
leaves a lease that expires; a board is never stuck because a process
was killed.

### Session

One run of one board, from `open` to `close`. Ordered `actions`. Each
action has an input, a `verdict`, a `reason`, evidence ids and a
duration. A session can be:

- **archived** — written to disk as one readable file
- **replayed** — reopened and read without a board attached; each action's
  duration shows as its share of the run, so slow reads as slow, and the run
  can be scrubbed and walked at four times over the sum of those durations
  (the work, not the wall clock, so the idle gaps are skipped rather than
  watched)
- **diffed** — two sessions of the same board compared action by action
- **exported** — one Markdown file carrying the plan, the actions, the
  verdicts, the conclusions and the commands to replay them, for anyone who
  does not run Jig
- **removed** — a closed, unsigned run can be deleted from the picker; an
  open run is being written into, and a signed one may only leave as a file

A session outlives the process, the IDE and the agent. That is the point:
an agent's next attempt starts from a record, not from zero.

One session is **focused** at a time: the environment writes into it
whatever the toolchain does next. An agent that calls `ccs_flash` or
`iar_build` directly — the way it already works, from its own loop — is
not asked to record anything; the action arrives with its verdict, its
reason and its evidence, and the answer names the row. The record is a
property of the environment, not a habit of the agent. When no run is
focused the answer says `archived: false` instead of staying silent, and
when a run was watching but the write failed it says `"lost"` — an
operation that left no trace never looks like one that did.

### Evidence

Whatever the target or the tool actually produced, stored once and
referenced by id:

| Kind | Example | Anchor |
| --- | --- | --- |
| `log` | IDE log lines, build output, `cspybat` output | byte range, line numbers |
| `registers` | core register file, peripheral registers by SVD name | address, timestamp |
| `memory` | a dump: address, length, checksum, and the bytes | address range |
| `stack` | frames with source locations | PC, frame index |
| `variables` | evaluated expressions with types | expression, scope |
| `serial` | UART/RTT stream with arrival timestamps | first byte offset |
| `timing` | duration of each action, flash time, boot time | monotonic clock |

Rule: **a conclusion on screen must point at an anchor.** If there is no
anchor, the surface says `unknown` and shows what would settle it.

**The serial line** is the one channel that is not a vendor API: a target
prints its boot log whether or not a debugger is attached, and that log is
usually the first thing that says why the target is not running. `serial_tail`
reads a live port — through the platform's own reader (Racket has no serial
API), in a child process, so a wedged driver can always be killed — or a
capture file that a terminal program is already writing, and answers the bytes
together with the offset the next call continues from. A port that opened and
said nothing is `unknown` (`serial.quiet`), not a failure: silence from a
running target is a fact about the target. While a run is focused the capture
lands in it as an action, which is what makes a boot log part of the record
instead of a scrollback. A board carries its own port, so `board=<id>` reads the
console of the board you are already working on; the window shows that capture
as lines with their arrival times, not as the JSON it is stored in.


## 4. The contract

One shape for every action, whether it comes from the app, the CLI or
MCP:

```
verdict : ok | fail | unknown
reason  : a closed key, e.g. probe.busy, flash.algo-mismatch,
          license.missing, ide.workspace-untrusted, deadline.exceeded
evidence: [ids]
next    : the one action that clears this, or empty
```

Three states, not two. `unknown` is what keeps the agent honest: the
breakpoint that does not stop, the C IO stream that does not exist yet,
the register that came back but whose peripheral was never clocked.

`reason` keys are checked into the repository and tested; they are not
parsed out of vendor text at runtime. Text matching is how the current
generation of wrappers guesses, and it is why they are unreliable.

## 5. The surface

Three columns, one of them is the product:

```
┌──────────┬───────────────────────────────┬─────────────┐
│ Boards   │ Timeline                      │ Agent       │
│          │                               │             │
│ board A  │ 12:04:11 open                 │ plan        │
│ held by  │ 12:04:22 flash  ok   18.4 s   │  "boot to   │
│ agent    │ 12:04:30 run    fail …        │   7 s"      │
│          │   └ evidence: serial, log     │             │
│ board B  │ 12:05:02 snapshot regs        │ conclusion  │
│ free     │                               │  └ anchor → │
└──────────┴───────────────────────────────┴─────────────┘
```

The timeline is the main view, the live target sits at its bottom, and
every sentence in the agent column can be clicked back to the action and
the evidence it rests on.

## 6. Who does what

| Layer | Owner |
| --- | --- |
| deciding what to try next | the user's agent (Claude Code, Codex, …) |
| holding the board, keeping the session, naming the reason, keeping the evidence | Jig |
| building and flashing | the vendor toolchain, called by Jig |
| signing off | the person |

Jig never decides to flash. It makes flashing, failing and re-running
cost one line and leave a record.
