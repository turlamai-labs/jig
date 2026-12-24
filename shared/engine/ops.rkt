#lang racket/base
;; Jig's operation table — the one contract every entry point is derived
;; from. The command line (app/cli.rkt) and the MCP server (app/mcp.rkt)
;; are thin adapters over this table; the desktop UI calls the same
;; procedures. It depends on no UI runtime, so an agent can use it without
;; the desktop app running.
;;
;; Results are Keel app-values: hashes carry string keys and every symbol
;; becomes a string. Errors are app-errors whose `code` is a stable key and
;; whose `detail` carries what the agent needs to act (paths, log lines).

(require keel/error
         keel/operation
         keel/schema
         keel/value
         racket/file
         racket/format
         racket/list
         "../i18n/en.rkt"
         "ccs.rkt"
         "discover.rkt"
         "errors.rkt")

(provide jig-operations)

;; ---- value boundary ---------------------------------------------------------

(define (->string-key k) (if (symbol? k) (symbol->string k) (format "~a" k)))

(define (->app-value v)
  (cond
    [(symbol? v) (symbol->string v)]
    [(hash? v)
     (make-immutable-hash
      (for/list ([(k x) (in-hash v)]) (cons (->string-key k) (->app-value x))))]
    [(void? v) (hasheq)]
    [(pair? v) (map ->app-value v)]
    [(path? v) (path->string v)]
    [(and (real? v) (exact? v) (not (fixnum? v))) (exact->inexact v)]
    [else v]))

;; ---- error boundary -----------------------------------------------------------

;; Keel handlers return an app-error, they never raise one. The message
;; is the English sentence of the stable key (the agent faces are
;; English); `detail` carries the specifics — the path, the log lines.
(define (jig-failure e)
  (define key (exn:fail:jig-key e))
  (define detail (exn:fail:jig-detail e))
  (define sentence (hash-ref strings key (symbol->string key)))
  (make-app-error (symbol->string key)
                  (if (and detail (string? detail) (regexp-match? #px"~a" sentence))
                      (format sentence detail)
                      sentence)
                  (if detail
                      (make-immutable-hash (list (cons "detail" (->app-value detail))))
                      (hasheq))))

(define (guarded thunk)
  (with-handlers ([exn:fail:jig? jig-failure]
                  [exn:fail? (lambda (e)
                               (make-app-error "err-internal" (exn-message e) (hasheq)))])
    (thunk)))

;; Run `body` and answer its value as an app-value, or an app-error.
(define (run body)
  (guarded (lambda () (->app-value (body)))))

(define error-codes
  '("err-arg" "err-path-missing" "err-ccs-missing" "err-ccs-service" "err-ccs-timeout"
    "err-ccs-session" "err-ccs-target" "err-ccs-launch" "err-internal"))

;; ---- helpers -------------------------------------------------------------------

(define (opt input key default)
  (if (and (hash-has-key? input key) (hash-ref input key))
      (hash-ref input key)
      default))

(define (option name type)
  (schema-parameter name (optional-type type)))

;; ---- handlers (one per operation; plain so the table stays readable) -----------

(define (handler/tools-list input)
  (run (lambda () (installed-tools))))

(define (handler/ccs-status input)
  (run (lambda () (ccs-status))))

(define (handler/ccs-log-tail input)
  (run (lambda ()
         (define path (ccs-log-path))
         (unless path (raise-jig-error 'err-ccs-missing "IDE log"))
         (define lines (file->lines path))
         (define wanted (max 0 (hash-ref input "lines")))
         (hash 'log path 'lines (take-right lines (min wanted (length lines)))))))

(define (handler/ccs-build input)
  (run (lambda ()
         (ccs-build (hash-ref input "project") (opt input "configuration" "Release")))))

(define (handler/ccs-flash input)
  (run (lambda ()
         (define r (ccs-flash (hash-ref input "ccxml") (hash-ref input "image")))
         (unless (hash-ref r 'ok?)
           (raise-jig-error 'err-ccs-target
                            (hash "exit" (hash-ref r 'exit) "output" (hash-ref r 'output))))
         r)))

(define (handler/ccs-debug-launch input)
  (run (lambda ()
         (ccs-debug-launch (hash-ref input "workspace")
                           (opt input "ccxml" #f)
                           (opt input "configurationName" #f)
                           (opt input "timeoutSeconds" 260)))))

(define (handler/ccs-sessions input)
  (run (lambda () (ccs-sessions))))

(define (handler/ccs-cores input)
  (run (lambda () (ccs-cores (hash-ref input "sessionId")))))

(define (handler/ccs-connect input)
  (run (lambda () (ccs-connect (hash-ref input "sessionId") (hash-ref input "coreId")))))

(define (handler/ccs-state input)
  (run (lambda () (ccs-target-state (hash-ref input "sessionId")))))

(define (handler/ccs-read-memory input)
  (run (lambda ()
         (ccs-read-memory (hash-ref input "sessionId")
                          (hash-ref input "coreId")
                          (hash-ref input "address")
                          (opt input "bytes" 64)))))

(define (handler/ccs-disconnect input)
  (run (lambda () (ccs-disconnect (hash-ref input "sessionId") (hash-ref input "coreId")))))

(define (handler/ccs-terminate input)
  (run (lambda () (ccs-terminate (hash-ref input "sessionId")))))

;; ---- operation table ------------------------------------------------------------

(define (op name parameters description permission handler)
  (make-operation name parameters Value error-codes
                  #:description description
                  #:permission permission
                  #:handler handler))

(define jig-operations
  (make-operation-table
   (list
    (op 'tools_list '()
        "List the vendor toolchains this computer has (CCS, IAR, Keil, GCC, J-Link, OpenOCD): where each one is installed, its version when known, which systems it exists on, and whether it is found here. Call this first to see what you can drive."
        'read handler/tools-list)
    (op 'ccs_status '()
        "State of Code Composer Studio on this computer: install root, whether the headless build and flash loaders exist, whether the IDE debug service is running (and its port), and where the IDE log is. Debug operations need the service; build and flash do not."
        'read handler/ccs-status)
    (op 'ccs_log_tail (list (schema-parameter 'lines Int64))
        "The last N lines of the Code Composer Studio IDE log. Read this when an operation fails without a clear reason."
        'read handler/ccs-log-tail)
    (op 'ccs_build (list (schema-parameter 'project String) (option 'configuration String))
        "Build a Code Composer Studio project directory without opening the IDE, through TI's own headless launcher (the build the IDE performs). The full output is saved as a log file; the answer names it and lists the problem lines."
        'write handler/ccs-build)
    (op 'ccs_flash (list (schema-parameter 'ccxml String) (schema-parameter 'image String))
        "Load an image into the target with the standalone flash loader (no IDE needed): ccxml is the target configuration file, image the .out/.hex/.bin to load."
        'write handler/ccs-flash)
    (op 'ccs_debug_launch (list (schema-parameter 'workspace String)
                                (option 'ccxml String)
                                (option 'configurationName String)
                                (option 'timeoutSeconds Int64))
        "Start a debug session in the running Code Composer Studio IDE and answer the new session id. Give either ccxml (a target configuration file; Jig registers it in the workspace's launch configurations first) or configurationName (an entry the workspace already has). The workspace must be open in the IDE. If the session does not start, the error's detail carries the IDE log lines written during the attempt - read them, they state the cause."
        'write handler/ccs-debug-launch)
    (op 'ccs_sessions '()
        "List the debug sessions open in the IDE: id and name."
        'read handler/ccs-sessions)
    (op 'ccs_cores (list (schema-parameter 'sessionId String))
        "List the cores of a debug session with their ids, as ccs_connect and ccs_read_memory take them."
        'read handler/ccs-cores)
    (op 'ccs_connect (list (schema-parameter 'sessionId String) (schema-parameter 'coreId Int64))
        "Connect the debugger to one core of a debug session."
        'write handler/ccs-connect)
    (op 'ccs_state (list (schema-parameter 'sessionId String))
        "Report whether the target of a debug session is running or halted."
        'read handler/ccs-state)
    (op 'ccs_read_memory (list (schema-parameter 'sessionId String)
                               (schema-parameter 'coreId Int64)
                               (schema-parameter 'address String)
                               (option 'bytes Int64))
        "Read target memory through a connected core: address as text (0x60080000), byte count (64 by default)."
        'read handler/ccs-read-memory)
    (op 'ccs_disconnect (list (schema-parameter 'sessionId String) (schema-parameter 'coreId Int64))
        "Disconnect the debugger from one core; the target keeps running."
        'write handler/ccs-disconnect)
    (op 'ccs_terminate (list (schema-parameter 'sessionId String))
        "End a debug session and release the debug probe."
        'write handler/ccs-terminate))
   (make-app-schema "jig" 1 #:records '())))
