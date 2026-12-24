#lang racket/base
;; Jig MCP server: a stdio JSON-RPC process an MCP client launches. The
;; tools are generated from the same operation table the command line
;; uses (shared/engine/ops.rkt), so the two agent entry points cannot drift
;; apart. Point an MCP client at it:
;;
;;   { "mcpServers": { "jig": { "command": "racket",
;;                              "args": ["app/mcp.rkt"] } } }
;;
;; stdout carries protocol frames only; diagnostics go to stderr.

(require keel/operation
         mcp-stdio
         mcp-stdio/operations
         "version.rkt"
         "../shared/engine/ops.rkt")

(module+ main
  (serve #:name "jig"
         #:version app-version
         #:tools (tools-from-operations jig-operations)))