# Changelog

All notable changes to Jig are documented here. Format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versions are
semver.

## [Unreleased]

## [0.1.0] - 2026-12-24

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
