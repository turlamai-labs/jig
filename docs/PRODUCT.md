# Jig — product definition

Decision record: https://github.com/turlamai-labs/jig/issues/1 (the
"operation layer over vendor debug services" framing is retired; the
failure modes that retired it are in `docs/ADE.md`).

## The gap

Every other part of embedded work has an agent story now: writing
drivers, reading a datasheet, generating pinmux. Getting the agent
**onto the board** is where it falls apart. The industry answer so far
is to wrap the vendor debugger in an MCP server and hand the agent a
list of tools — flash this, read that address, set this breakpoint. It
demos well and fails in the afternoon: the tool answers with four
thousand lines of vendor output, a failure has no stable name, the
target keeps state nobody wrote down, and the next attempt starts from
zero. Measured on this bench, see `docs/ADE.md`.

## What Jig is

The **environment layer of an embedded ADE** — the thing between a
person's own agent and a live target.

Jig does not implement an agent. The user brings Claude Code, Codex, or
whatever they already trust; Jig gives that agent a bench to work on:
boards that are identified and reserved, sessions that keep their state,
and evidence that outlives the run.

Three objects are first-class; everything else is plumbing.

| Object | What it is | Why it must be first-class |
| --- | --- | --- |
| **Board** | a target plus its probe, its serial port and optionally its power channel | the board is the scarce resource and cannot be cloned; two agents on one board corrupt each other |
| **Session** | one run of a target, open to close: ordered actions, each with its evidence | the loop is slow and not reproducible; without a record every attempt is a guess |
| **Evidence** | what the target or the vendor tool actually said — log lines, register and memory snapshots, stack, variables, serial output, timings | a claim with no anchor is not allowed on the surface |

A **Plan** — the agent's intent and its acceptance condition — sits
above a session. Jig stores it and shows it; it does not author it.

## Deliveries

| Delivery | Stack | Role |
| --- | --- | --- |
| Desktop app, Windows / macOS / Linux | Glaze, native WebView (`main.rkt`, `public/`) | the bench: boards, timeline, agent |
| CLI | Keel table (`app/cli.rkt`) | one command per operation, for agents and CI |
| MCP server (stdio) | the same table (`app/mcp.rkt`) | for agents that speak MCP |

All three read one session contract. The app adds no capability the CLI
lacks, and every control on screen can print the command it just ran.

The agent is not asked to book-keep. The run a bench is working on is
*focused*; a toolchain operation called straight at the table —
`ccs_flash`, `iar_build`, a memory read — is archived into it with its
verdict, reason, duration and evidence, and the answer names the row. An
agent keeps the working style it already has and still leaves a run
behind, which is the point of being an environment layer instead of a
tool list.

## Non-goals

- **Not an agent runtime.** No model, no prompt, no key. Troupe is the
  agent hub; Jig is the bench.
- **Not an editor.** The IDE stays where it is: Jig drives it, or
  replaces its debug pane and nothing else.
- **Not a compiler.** It calls the vendor's build.
- **Not an ECU flasher** (Crucible) and **not a calibration tool**
  (Vernier).

## The name

`Jig` stays. A jig holds a workpiece and makes the next cut land in the
same place; that is the product — a fixture for a live target, so a run
can be repeated and compared instead of hoped for.

## Slices

1. **Bench.** Board inventory and reservation, session archive on disk,
   timeline in the app, `verdict` contract on every action. CCS is the
   first toolchain because it is the only one measured on a real board
   here; IAR and Keil answer on the same contract. **Landed** — #15.
   **Landed: the run writes itself.** While a run is focused, the toolchain
   operations an agent calls directly land in it with their verdict,
   reason and evidence — the agent does not maintain the archive, the
   environment does.
2. **Replay.** An archived run opens with no board attached, and two runs
   of the same board compare line by line (`same`, `changed`, `added`,
   `removed`) in the window and from the CLI. **Landed** — #15, #18. Rows are
   paired by what the action was, so a step inserted in one run does not
   shift every later row.
3. **Plan and review.** A plan and an acceptance condition are written
   before the first action; the close answers that condition (met,
   not-met, undecided) and refuses to be silent; a `met` carrying a failed
   action says so. **Landed** — the review round. **Landed: the sign-off.**
   A second person answers agreed or disputed, the signer must not be the
   person who closed the run, and either answer seals the archive: a signed
   run takes no further action, note or close. **Landed: the handover.** A
   sealed run exports as one Markdown file — plan, actions with verdicts and
   reasons, conclusions with anchors, the commands to replay it — for anyone
   who does not run Jig. The file, not a link, is what a review or a ticket
   gets. **Landed: the exit.** A closed unsigned run can be removed from the
   picker (the evidence stays); a signed run cannot — it leaves this machine
   only as an export.

Breadth comes last: a toolchain is added when it has a board and a
session, not when it has an adapter.
