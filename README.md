# Jig

The environment layer of an embedded ADE — the bench between your own
agent and a live target. You keep the agent you already trust (Claude
Code, Codex, anything that speaks CLI or MCP); Jig keeps what that agent
cannot: the board, the session and the evidence. It is not an agent, not
an editor and not an ECU flasher.

## Why Jig?

An agent that has to drive a vendor IDE through the GUI gets stuck: the
click paths are opaque, the errors are buried in the IDE log and nothing
is reproducible. The current industry answer — wrap the vendor debugger
in an MCP server and hand the agent a list of tools — demos well and
fails in the afternoon: the answer is four thousand lines of vendor
output, a failure has no stable name, the target keeps state nobody
wrote down, and the next attempt starts from zero. `docs/ADE.md` lists
those failures as measured on this bench.

Jig keeps the three things a tool list does not have:

- **Boards.** A board is a target plus its probe, serial port and power
  channel, with an identity and a holder. Two agents on one board corrupt
  each other; a lock with a lease makes that impossible.
- **Sessions.** One run of a target, open to close, archived to disk:
  actions, verdicts, evidence, timings. Replayable, diffable, and handed
  to the agent instead of the board. A run declares what would make it met
  before the first action and cannot close without answering that — met,
  not-met or undecided — because a run that quietly ends is a guess with a
  timestamp. The run being worked on is focused, so the toolchain calls an
  agent makes straight at the table (`ccs_flash`, `iar_build`) are archived
  into it: the agent keeps its own working style, the environment keeps the
  record. A second person then signs the closed run off — agreed or disputed —
  and either answer seals it. The sealed run exports as one Markdown file
  (`session_export`), so the review, the ticket or the next engineer gets the
  plan, the actions, the verdicts and the commands to replay them, without
  installing Jig. A run opened by mistake can be removed from the picker while
  it is closed and unsigned; a signed run leaves only as that file.
- **Evidence.** Log lines, register and memory snapshots, stack,
  variables, serial output, durations — stored once, referenced by id.
  Every conclusion on screen points at one.

Behind them, one contract: every action answers with `ok` / `fail` /
`unknown` and a stable `reason` key, never a guess parsed out of vendor
text.

- **Agent-neutral.** Jig implements no agent and holds no key. Every
  operation is a CLI command and an MCP tool generated from the same
  table (`shared/engine/ops.rkt`) the desktop app uses.
- **Vendor tools as they are.** CCS, IAR and Keil adapters call the
  vendor toolchain the way the IDE does (see `docs/TOOLCHAIN-HOSTS.md`).
- **Local by design.** Nothing leaves the machine; no account, no cloud.

## Status

Three adapters: Code Composer Studio (tools, headless build, flash through
UniFlash's `dslite`, debug sessions through the IDE's MCP service, memory
reads), IAR Embedded Workbench (`iarbuild` builds, `cspybat` downloads
and memory reads with the project's own debug settings) and Keil MDK
(`UV4.exe` build, rebuild, download, target list). The bench drives all
three through one operation table, and gives every action a verdict and an
archive. macOS, Windows and Linux desktops are declared; the agent entry
points run wherever Racket and the vendor tools run (µVision exists on
Windows only).

What the CCS debug service does not do yet (CCS 21.0, seen against a
live XDS110 session on AM261x): a breakpoint set through it is listed
by the IDE but the target ran past it on `continue`, so use steps and
`restart` to move for now; the C IO console stream only exists after
the program has written through it, and `ccs_output` reports the
target's own debug output beside it. The IDE must trust the workspace
folder before it starts its AI services — once per folder, in the IDE.

## Install

No release assets are published yet. Build and run from source (Racket,
then glaze):

```bash
git clone https://github.com/turlamai-labs/jig.git
cd jig
raco pkg install --auto --no-docs --skip-installed \
  git+https://github.com/turlamai-labs/glaze.git#efa18d4e1a5620060a500abaa89dfb12d86c44f2
raco pkg install --auto --no-docs --skip-installed git+https://github.com/turlamai-labs/keel.git git+https://github.com/turlamai-labs/mcp-stdio.git crypto
raco make main.rkt
racket main.rkt
```

When a release exists, install the asset for your system (MSI on Windows,
DMG on macOS, `tar.gz` on Linux) from the [releases page](https://github.com/turlamai-labs/jig/releases) and check it against the
`SHA256SUMS` file published with it (`sha256sum -c SHA256SUMS`).

### Updates

Releases publish a signed update feed (`update-manifest.json`, an asset of
the latest GitHub release). The application checks it over HTTPS, verifies
the Ed25519 signature against the public key embedded in the application,
selects the artifact for the installed package format and downloads it
with the signed size and SHA-256 checked. Nothing is installed without the
user's confirmation. The entry point is **About Jig…** in the title bar.
The signing private key lives only in the release pipeline's secret; a
release without a usable key is refused before anything is built.

## Using it from an agent

Headless, one operation per process over the operation table. Results are
JSON on stdout; the exit code is 0 on success, 1 when the operation
reports an error (the error JSON still prints) and 2 for a usage error.
`racket app/cli.rkt --help` lists every operation with its parameters:

```bash
racket app/cli.rkt tools_list
racket app/cli.rkt ccs_status
racket app/cli.rkt ccs_build project=/path/to/ccs/project configuration=Debug
racket app/cli.rkt ccs_flash ccxml=/path/target.ccxml image=/path/app.out
racket app/cli.rkt ccs_debug_launch workspace=/path/workspace ccxml=/path/target.ccxml
racket app/cli.rkt ccs_sessions
racket app/cli.rkt ccs_read_memory sessionId=1 coreId=0 address=0x60080000 bytes=64
racket app/cli.rkt ccs_resume sessionId=1
racket app/cli.rkt ccs_step sessionId=1 kind=over
racket app/cli.rkt ccs_evaluate sessionId=1 expression=g_state
racket app/cli.rkt ccs_stack sessionId=1
racket app/cli.rkt ccs_breakpoint_set sessionId=1 source=/path/app.c line=42
racket app/cli.rkt ccs_log_tail lines=80
racket app/cli.rkt iar_build project=/path/to/demo.ewp configuration=Debug
racket app/cli.rkt iar_flash project=/path/to/demo.ewp configuration=Debug
racket app/cli.rkt iar_read_memory project=/path/to/demo.ewp address=0x20000000 bytes=64
racket app/cli.rkt iar_run project=/path/to/demo.ewp breakpoint=main timeoutSeconds=10
racket app/cli.rkt iar_debug project=/path/to/demo.ewp "steps=run main; break app_tick; go 5; locals; stack; eval g_state"
racket app/cli.rkt keil_targets project=/path/to/demo.uvprojx
racket app/cli.rkt keil_build project=/path/to/demo.uvprojx target=Flash
racket app/cli.rkt keil_flash project=/path/to/demo.uvprojx target=Flash
racket app/cli.rkt jlink_flash image=app.hex device=STM32F103ZE interface=SWD
racket app/cli.rkt jlink_read_memory device=STM32F103ZE address=0x20000000 bytes=64
racket app/cli.rkt openocd_flash image=app.bin address=0x08000000 interface=interface/stlink.cfg target=target/stm32f4x.cfg
racket app/cli.rkt csolution_targets solution=/path/to/demo.csolution.yml
racket app/cli.rkt csolution_build solution=/path/to/demo.csolution.yml target=MyBoard
racket app/cli.rkt pyocd_flash runFile=/path/to/out/MyBoard+app.cbuild-run.yml
```

Build and flash need no IDE running. IAR downloads and memory reads
prepare the project's batch debug settings with `iarbuild
-cspybat_cmds` and run `cspybat` with them (probe, interface and flash
loader come from the project's `.ewd`); the image must exist first —
`iar_build` it or pass `image=`. Keil runs `UV4.exe` hidden; warnings
do not fail a build, errors do. Debug sessions need Code Composer
Studio open on the workspace with its AI assistant integration enabled
once (Help > Get Started with AI); `ccs_status` says whether that service
is up and on which port. When a launch does not start, the error's detail
carries the IDE log lines written during the attempt.

MCP clients connect to `racket app/mcp.rkt` over stdio; its tools are
generated from the same operation table, so they cannot drift from the
command line:

```json
{ "mcpServers": { "jig": { "command": "racket", "args": ["/path/to/jig/app/mcp.rkt"] } } }
```

## Documentation languages

Public default documentation is English; a complete Chinese user path is
kept in [README.zh-CN.md](README.zh-CN.md), with reciprocal links.

## License

AGPL-3.0; see [LICENSE](LICENSE).
