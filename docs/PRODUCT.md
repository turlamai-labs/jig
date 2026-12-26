# Jig — product definition

Decision record: https://github.com/turlamai-labs/jig/issues/1

## The problem

Agents and engineers who work on embedded targets already have the vendor
tools: Code Composer Studio, IAR Embedded Workbench, Keil MDK, J-Link,
OpenOCD. What they lack is a way to *drive* them without sitting in the
IDE: build this project, flash that image, attach to the target, read
that memory — and, when something fails, to be told why by the tool
that failed. Driving the IDE through its GUI is slow, opaque and
unreproducible; the errors end up in a log nobody reads.

## What Jig is

A scheduling layer over the vendors' own debug services. Jig does not
re-implement any toolchain: it calls the headless launcher the IDE uses
(`ccs-server-cli`), the standalone flash loader (`dslite`), and the IDE's
debug service (MCP over HTTP in CCS) and returns their answers as data.

Jig is **not** an agent (Claude Code and friends are the agent layer),
**not** a debugger (it attaches the vendor debugger and reads through
it), **not** an ECU flasher (FBL/OTA flashing belongs to Crucible).

## Deliveries

| Delivery | Stack | Status |
| --- | --- | --- |
| Desktop app, Windows x64 / macOS arm64 / Linux x64 | Glaze line, native WebView | first-slice window |
| CLI | Keel operation table + `keel/cli` | available |
| MCP server (stdio) | same operation table + `mcp-stdio` | available |

The operation table (`shared/engine/ops.rkt`) is the contract; each
delivery is a thin adapter over it.

## Slices

1. **CCS slice (current).** Tool discovery on this computer; CCS status
   (install, headless build, flash loader, debug service, IDE log);
   headless build; flash; debug session launch; sessions, cores,
   connect, target state, memory read, disconnect, terminate. Failures
   carry the IDE log lines written during the attempt.
2. **Workbench.** Delivered as one panel per toolchain over the same
   operations (build, flash, attach, memory); the target view with a
   build/flash history and the prototype round remain open.
3. **IAR adapter.** Delivered: `iar_*` over `iarbuild`/`cspybat`. A real
   project builds headless (incremental build, 0 errors); the download and
   the run-to-breakpoint session reach cspybat, which stops at the probe
   it cannot find. The macro language of the run and memory sessions
   (setup, `__setCodeBreak`, the stop callback, `__abortLaunch`) was
   checked on IAR's simulator; the success paths on a board are open.
   **Keil** has an adapter (`keil_*` over `UV4.exe`, tested against a
   fake process) but is deferred until a project needs it; `csolution`
   (MDK v6 / CMSIS-Toolbox) has an adapter (`csolution_*` over `cbuild`,
   `pyocd_flash` over pyOCD) tested against a fake process; neither tool
   is installed here yet. CCS and IAR come first.
4. **Probe tools** (J-Link, OpenOCD) for targets that have no vendor
   IDE. Delivered: `jlink_*` (flash, memory read) and `openocd_*`
   (flash) as single process runs; tested against a fake process, the
   real J-Link Commander is installed here but no probe is attached.

## Measured against

- Every operation answers on this machine without the IDE open when the
  operation does not need the IDE; when it does, the error names what to
  do (open the IDE on that workspace, enable the AI integration once).
- A failing launch reports the IDE log line that explains it.
- Unit tests need no probe or board; real-hardware evidence is recorded
  when a bench is attached.

## Commercialization

Decided separately in `PORTFOLIO.md`. Until then the product is built
quality-first with no paid gates.
