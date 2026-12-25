#lang racket/base
;; Jig command line: one command per operation of the operation table.
;;
;;   racket app/cli.rkt --help
;;   racket app/cli.rkt tools_list
;;   racket app/cli.rkt ccs_status
;;   racket app/cli.rkt ccs_read_memory sessionId=... coreId=0 address=0x60080000
;;
;; Results print as JSON; the exit code is 0 for success, 1 when the
;; operation reports an error (printed as JSON on stdout), 2 for usage
;; errors. This entry loads no desktop runtime: an agent uses it with the
;; desktop app closed.

(require keel/cli
         racket/format
         "version.rkt"
         "../shared/engine/ops.rkt")

(module+ main
  (exit (operations-cli jig-operations
                        (current-command-line-arguments)
                        #:program "jig"
                        #:version app-version)))