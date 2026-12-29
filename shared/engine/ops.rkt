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
         "errors.rkt"
         "history.rkt"
         "iar.rkt"
         "iar-cspy.rkt"
         "keil.rkt"
         "csolution.rkt"
         "probe.rkt")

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
    "err-ccs-session" "err-ccs-target" "err-ccs-launch" "err-internal"
    "err-iar-missing" "err-iar-settings" "err-iar-no-image" "err-iar-target" "err-keil-missing" "err-keil-target"
    "err-probe-missing" "err-probe-target" "err-tool-missing"))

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

;; The session id is optional for these: the IDE runs one session at a
;; time and the server uses the active one.
(define (maybe input key)
  (let ([value (opt input key #f)]) (and (not (equal? value "")) value)))

(define (halted-after action input)
  (define session (maybe input "sessionId"))
  (action session)
  (hash 'state (ccs-wait-halted session (opt input "timeoutSeconds" 10))))

(define (handler/ccs-resume input)
  (run (lambda () (halted-after ccs-resume input))))

(define (handler/ccs-pause input)
  (run (lambda () (halted-after ccs-pause input))))

(define (handler/ccs-step input)
  (run (lambda ()
         (define kind (string->symbol (opt input "kind" "over")))
         (hash 'kind kind
               'state (hash-ref (halted-after (lambda (session) (ccs-step session kind)) input) 'state)))))

(define (handler/ccs-restart input)
  (run (lambda () (ccs-restart (maybe input "sessionId")) 'done)))

(define (handler/ccs-reset input)
  (run (lambda () (ccs-reset (maybe input "sessionId")) 'done)))

(define (handler/ccs-load input)
  (run (lambda ()
         (hash 'loaded (ccs-load-program (hash-ref input "program")
                                         (maybe input "sessionId") (maybe input "coreId"))
               'state (ccs-wait-halted (maybe input "sessionId") (opt input "timeoutSeconds" 10))))))

(define (handler/ccs-evaluate input)
  (run (lambda ()
         (ccs-evaluate (hash-ref input "expression")
                       (maybe input "sessionId") (maybe input "coreId") (maybe input "frameId")))))

(define (handler/ccs-stack input)
  (run (lambda () (ccs-stack (maybe input "sessionId")))))

(define (handler/ccs-variables input)
  (run (lambda ()
         (ccs-variables (hash-ref input "coreId") (maybe input "sessionId") (maybe input "reference")))))

(define (handler/ccs-breakpoint-set input)
  (run (lambda () (ccs-breakpoint-set (hash-ref input "source") (hash-ref input "line") (maybe input "sessionId")))))

(define (handler/ccs-breakpoint-remove input)
  (run (lambda () (ccs-breakpoint-remove (hash-ref input "breakpointId") (maybe input "sessionId")))))

(define (handler/ccs-breakpoints input)
  (run (lambda () (ccs-breakpoints (maybe input "sessionId")))))

(define (handler/ccs-breakpoints-clear input)
  (run (lambda () (ccs-breakpoints-clear (maybe input "sessionId")))))

;; The console text of every core of the session, each under its CPU
;; name: what the program wrote through C IO (printf and friends) and
;; what the target itself printed (GEL and startup messages). A C IO
;; stream exists only once the program has written through it.
(define (handler/ccs-output input)
  (run (lambda ()
         (define session (maybe input "sessionId"))
         (define max-chars (opt input "maxChars" 4000))
         (define cores
           (with-handlers ([exn:fail:jig? (lambda (_) '())]) (ccs-cores session)))
         (define names
           (for/list ([core (in-list cores)] #:when (hash? core))
             (ccs-cpu-name (or (hash-ref core 'name #f) (hash-ref core 'cpuName #f) ""))))
         (for/list ([name (in-list (filter (lambda (name) (not (string=? name ""))) names))])
           (hash 'cpu name
                 'text (with-handlers ([exn:fail:jig? (lambda (_) "")]) (ccs-output name max-chars))
                 'debug (with-handlers ([exn:fail:jig? (lambda (_) "")]) (ccs-debug-output name max-chars)))))))

;; ---- IAR ------------------------------------------------------------------------

(define (mode-symbol text default)
  (if (and (string? text) (string-ci=? text "build")) 'build default))

(define (handler/iar-status input)
  (run (lambda () (iar-status))))

(define (handler/iar-build input)
  (run (lambda ()
         (iar-build (hash-ref input "project")
                   (opt input "configuration" "Debug")
                   (mode-symbol (opt input "mode" #f) 'make)))))

(define (handler/iar-flash input)
  (run (lambda ()
         (define r (iar-flash (hash-ref input "project")
                              (opt input "configuration" "Debug")
                              (opt input "image" #f)))
         (unless (hash-ref r 'ok?)
           (raise-jig-error 'err-iar-target (hash "exit" (hash-ref r 'exit) "output" (hash-ref r 'output))))
         r)))

(define (handler/iar-run input)
  (run (lambda ()
         (iar-run (hash-ref input "project")
                  (opt input "configuration" "Debug")
                  (opt input "breakpoint" #f)
                  (opt input "timeoutSeconds" 10)
                  (opt input "image" #f)))))

(define (handler/iar-read-memory input)
  (run (lambda ()
         (iar-read-memory (hash-ref input "project")
                          (opt input "configuration" "Debug")
                          (hash-ref input "address")
                          (opt input "bytes" 64)
                          (opt input "image" #f)))))

;; One C-SPY debug session of the project (its probe, interface and flash
;; loader, as iar_flash) that runs the steps and ends, releasing the probe.
(define (handler/iar-debug input)
  (run (lambda ()
         (define steps (parse-debug-steps (hash-ref input "steps")))
         (define configuration
           (iar-session-configuration (hash-ref input "project")
                                     (opt input "configuration" "Debug")
                                     (opt input "image" #f)))
         (define backend (cspy-start (iar-root)))
         (define started (current-inexact-milliseconds))
         (dynamic-wind
           void
           (lambda ()
             (cspy-session-start backend configuration
                                #:stop-symbol (opt input "stopAt" #f))
             (hash 'steps (cspy-run-steps backend steps)
                   'state (cspy-session-info backend)
                   'seconds (exact->inexact (/ (- (current-inexact-milliseconds) started) 1000.0))))
           (lambda () (with-handlers ([exn:fail? (lambda (_) (void))]) (cspy-stop backend)))))))

;; ---- Keil -----------------------------------------------------------------------

(define (handler/keil-status input)
  (run (lambda () (keil-status))))

(define (handler/keil-targets input)
  (run (lambda () (hash 'targets (keil-targets (hash-ref input "project"))))))

(define (handler/keil-build input)
  (run (lambda ()
         (keil-build (hash-ref input "project")
                     (opt input "target" #f)
                     (mode-symbol (opt input "mode" #f) 'build)))))

(define (handler/keil-flash input)
  (run (lambda ()
         (define r (keil-flash (hash-ref input "project") (opt input "target" #f)))
         (unless (hash-ref r 'ok?)
           (raise-jig-error 'err-keil-target (hash "exit" (hash-ref r 'exit) "output" (hash-ref r 'output))))
         r)))

;; ---- probes: J-Link and OpenOCD ---------------------------------------------------

(define (handler/jlink-status input)
  (run (lambda () (jlink-status))))

(define (handler/jlink-flash input)
  (run (lambda ()
         (jlink-flash (hash-ref input "image")
                      (opt input "device" "")
                      (opt input "interface" "SWD")
                      (opt input "speed" 4000)
                      (opt input "address" #f)
                      (opt input "timeoutSeconds" 300)))))

(define (handler/jlink-read-memory input)
  (run (lambda ()
         (jlink-read-memory (hash-ref input "address")
                            (opt input "bytes" 64)
                            (hash-ref input "device")
                            (opt input "interface" "SWD")
                            (opt input "speed" 4000)))))

(define (handler/openocd-status input)
  (run (lambda () (openocd-status))))

(define (handler/openocd-flash input)
  (run (lambda ()
         (openocd-flash (hash-ref input "image")
                        (hash-ref input "interface")
                        (hash-ref input "target")
                        (opt input "address" #f)
                        (opt input "searchDir" #f)
                        (opt input "transport" "")
                        (opt input "timeoutSeconds" 300)))))

;; ---- csolution (MDK v6) and pyOCD -------------------------------------------------

(define (handler/csolution-status input)
  (run (lambda () (csolution-status))))

(define (handler/csolution-targets input)
  (run (lambda () (hash 'targets (csolution-targets (hash-ref input "solution"))))))

(define (handler/csolution-build input)
  (run (lambda ()
         (csolution-build (hash-ref input "solution")
                          (opt input "target" #f)
                          (opt input "context" #f)
                          (equal? (opt input "mode" "build") "rebuild")))))

(define (handler/pyocd-flash input)
  (run (lambda ()
         (define r (pyocd-flash (hash-ref input "runFile") (opt input "timeoutSeconds" 300)))
         (unless (hash-ref r 'ok?)
           (raise-jig-error 'err-probe-target (hash "exit" (hash-ref r 'exit) "output" (hash-ref r 'output))))
         r)))

;; ---- history and logs ------------------------------------------------------------

(define (handler/history-list input)
  (run (lambda ()
         (define tool (opt input "tool" #f))
         (hash 'records (history-list (max 1 (min 300 (opt input "limit" 50))) (and tool (not (equal? tool "")) tool))))))

(define (handler/log-tail input)
  (run (lambda ()
         (define path (hash-ref input "path"))
         (unless (and (string? path) (file-exists? (string->path path)))
           (raise-jig-error 'err-path-missing path))
         (define lines (file->lines (string->path path)))
         (define wanted (max 1 (min 2000 (opt input "lines" 80))))
         (hash 'log path 'lines (take-right lines (min wanted (length lines)))))))

;; ---- operation table ------------------------------------------------------------

;; The operations whose runs are kept in the history: everything that
;; changes the target or the project, and the two memory reads. Status
;; and list calls are asked dozens of times a session and say nothing
;; about a run.
(define recorded-ops
  '(ccs_build ccs_flash ccs_debug_launch ccs_read_memory ccs_terminate ccs_resume ccs_step ccs_restart ccs_reset ccs_load ccs_breakpoint_set
    iar_build iar_flash iar_run iar_read_memory iar_debug keil_build keil_flash
    jlink_flash jlink_read_memory openocd_flash csolution_build pyocd_flash))

(define (op name parameters description permission handler)
  (make-operation name parameters Value error-codes
                  #:description description
                  #:permission permission
                  #:handler (if (memq name recorded-ops)
                                (lambda (input)
                                  (define result (handler input))
                                  (with-handlers ([exn:fail? (lambda (_) (void))])
                                    (history-append! (record-of name input result)))
                                  result)
                                handler)))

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
        'write handler/ccs-terminate)
    (op 'ccs_resume (list (option 'sessionId String) (option 'timeoutSeconds Int64))
        "Continue the target of a debug session and wait until it halts again (a breakpoint, a pause) or the time limit (timeoutSeconds, 10 by default); answers the state it ended in. The IDE runs one session at a time, so sessionId may be left out."
        'write handler/ccs-resume)
    (op 'ccs_pause (list (option 'sessionId String))
        "Pause the running target and answer its state."
        'write handler/ccs-pause)
    (op 'ccs_step (list (option 'sessionId String) (option 'kind String))
        "Step the halted target: kind is \"over\" (default), \"into\" or \"out\"; waits until it halts again and answers the state."
        'write handler/ccs-step)
    (op 'ccs_restart (list (option 'sessionId String))
        "Restart the loaded program from its entry point (runs to main). Does not reload a rebuilt image - use ccs_load for that."
        'write handler/ccs-restart)
    (op 'ccs_reset (list (option 'sessionId String))
        "Reset the core of a debug session."
        'write handler/ccs-reset)
    (op 'ccs_load (list (schema-parameter 'program String)
                        (option 'sessionId String)
                        (option 'coreId Int64)
                        (option 'timeoutSeconds Int64))
        "Load a built program (.out) into the connected core - the step after a rebuild - and wait until it halts at main; answers the state."
        'write handler/ccs-load)
    (op 'ccs_evaluate (list (schema-parameter 'expression String)
                            (option 'sessionId String)
                            (option 'coreId Int64)
                            (option 'frameId String))
        "Evaluate an expression or a register in the current stack frame of a core, or set one with name=value."
        'read handler/ccs-evaluate)
    (op 'ccs_stack (list (option 'sessionId String))
        "The stack frames of the halted target, innermost first."
        'read handler/ccs-stack)
    (op 'ccs_variables (list (schema-parameter 'coreId Int64)
                             (option 'sessionId String)
                             (option 'reference Int64))
        "The local variables of the top stack frame of a core; reference (from an earlier answer) reads a nested or indexed variable."
        'read handler/ccs-variables)
    (op 'ccs_breakpoint_set (list (schema-parameter 'source String) (schema-parameter 'line Int64)
                                 (option 'sessionId String))
        "Set a breakpoint at a line of a source file (the full path); answers the breakpoint with its id."
        'write handler/ccs-breakpoint-set)
    (op 'ccs_breakpoint_remove (list (schema-parameter 'breakpointId String)
                                     (option 'sessionId String))
        "Remove one breakpoint by its id."
        'write handler/ccs-breakpoint-remove)
    (op 'ccs_breakpoints (list (option 'sessionId String))
        "The breakpoints set in the IDE, with their ids, files and lines."
        'read handler/ccs-breakpoints)
    (op 'ccs_breakpoints_clear (list (option 'sessionId String))
        "Remove every breakpoint."
        'write handler/ccs-breakpoints-clear)
    (op 'ccs_output (list (option 'sessionId String) (option 'maxChars Int64))
        "What the program wrote through the C IO console (printf and friends) of each core since the last read."
        'read handler/ccs-output)
    (op 'iar_status '()
        "State of IAR Embedded Workbench on this computer: install root, whether the headless build utility (iarbuild) and the batch debugger (cspybat) exist."
        'read handler/iar-status)
    (op 'iar_build (list (schema-parameter 'project String)
                         (option 'configuration String)
                         (option 'mode String))
        "Build an IAR project (.ewp) without opening the IDE, through iarbuild: configuration is the project's configuration name (Debug by default); mode is \"make\" (incremental, default) or \"build\" (rebuild). The full output is saved as a log file; the answer carries error and warning counts and the diagnostic lines."
        'write handler/iar-build)
    (op 'iar_flash (list (schema-parameter 'project String)
                         (option 'configuration String)
                         (option 'image String))
        "Download the image of an IAR project (.ewp) to the target with C-SPY in batch mode, using the project's own debug settings (probe, interface, flash loader) - no IDE needed. configuration defaults to Debug; image overrides the project's output file (.out)."
        'write handler/iar-flash)
    (op 'iar_read_memory (list (schema-parameter 'project String)
                                (option 'configuration String)
                                (schema-parameter 'address String)
                                (option 'bytes Int64)
                                (option 'image String))
        "Read target memory through a short C-SPY batch session of an IAR project: address as text (0x20000000), byte count (64 by default, rounded to words). The session ends by itself."
        'read handler/iar-read-memory)
    (op 'iar_run (list (schema-parameter 'project String)
                       (option 'configuration String)
                       (option 'breakpoint String)
                       (option 'timeoutSeconds Int64)
                       (option 'image String))
        "Run the image of an IAR project in one C-SPY batch session and report where the target stopped. breakpoint is a C-SPY location (a function such as main, \"{file.c}.line.col\", or an address); without one the target runs until the time limit (timeoutSeconds, 10 by default). The answer says breakpoint or timeout and the PC; the session releases the probe when it ends."
        'write handler/iar-run)
    (op 'iar_debug (list (schema-parameter 'project String)
                         (option 'configuration String)
                         (option 'steps String)
                         (option 'stopAt String)
                         (option 'image String))
        "Debug the image of an IAR project (.ewp) in one C-SPY session, with the project's own debug settings (probe, interface, flash loader), and run steps in it: steps is a text of semicolon separated commands - \"run <location>\" (run to a function, file:line or address), \"go [seconds]\", \"step over|into|out\", \"halt\", \"break <location>\", \"remove <id>\", \"breakpoints\", \"eval <expression>\", \"locals\", \"stack [depth]\", \"registers\", \"memory <address> [bytes]\", \"terminal\" (what the program wrote), \"state\". The answer has one entry per step (ok? and result, or the error text) and the state the target ended in. The session ends with the call and releases the probe; a failed step does not stop the steps after it."
        'write handler/iar-debug)
    (op 'keil_status '()
        "State of Keil µVision on this computer: install root and whether UV4.exe exists. µVision exists on Windows only."
        'read handler/keil-status)
    (op 'keil_targets (list (schema-parameter 'project String))
        "List the target names of a Keil project (.uvprojx/.uvproj), in project order; keil_build and keil_flash take them as target."
        'read handler/keil-targets)
    (op 'keil_build (list (schema-parameter 'project String)
                          (option 'target String)
                          (option 'mode String))
        "Build a Keil project (.uvprojx) without showing the IDE, through UV4.exe: target is a target name (the project's current target by default); mode is \"build\" (default) or \"rebuild\". Warnings do not fail the build; errors do. The build log is saved; the answer lists the problem lines."
        'write handler/keil-build)
    (op 'keil_flash (list (schema-parameter 'project String)
                          (option 'target String))
        "Download the image of a Keil project to flash with UV4.exe, using the project's debug settings (debug adapter, flash algorithm) - no IDE needed."
        'write handler/keil-flash)
    (op 'jlink_status '()
        "State of SEGGER J-Link Commander on this computer: install root, whether download and memory reads can run. A probe and a powered target must be attached for the actions themselves."
        'read handler/jlink-status)
    (op 'jlink_flash (list (schema-parameter 'image String)
                           (schema-parameter 'device String)
                           (option 'interface String)
                           (option 'speed Int64)
                           (option 'address String)
                           (option 'timeoutSeconds Int64))
        "Download an image to flash with J-Link Commander and the J-Link flash loader, then reset and run. image is an ELF, Intel HEX, Motorola S-Record or BIN file; a BIN needs address (0x08000000). device is the J-Link device name (STM32F103ZE, nRF52840_xxAA); interface is SWD by default (JTAG, ICSP, ...), speed in kHz."
        'write handler/jlink-flash)
    (op 'jlink_read_memory (list (schema-parameter 'device String)
                                 (schema-parameter 'address String)
                                 (option 'bytes Int64)
                                 (option 'interface String)
                                 (option 'speed Int64))
        "Read target memory with J-Link Commander: address as text (0x20000000), byte count (64 by default, rounded to words). The answer lists 32-bit words."
        'read handler/jlink-read-memory)
    (op 'openocd_status '()
        "State of OpenOCD on this computer: install root and whether downloads can run."
        'read handler/openocd-status)
    (op 'openocd_flash (list (schema-parameter 'image String)
                             (schema-parameter 'interface String)
                             (schema-parameter 'target String)
                             (option 'address String)
                             (option 'searchDir String)
                             (option 'transport String)
                             (option 'timeoutSeconds Int64))
        "Download an image with OpenOCD's program command: interface and target are its config files (interface/jlink.cfg, target/stm32f4x.cfg), searchDir adds a scripts folder, transport is swd or jtag when the interface file needs it. The image is verified, the target reset, the session closed."
        'write handler/openocd-flash)
    (op 'csolution_status '()
        "State of CMSIS-Toolbox on this computer: csolution root, whether cbuild can build and pyOCD can download."
        'read handler/csolution-status)
    (op 'csolution_targets (list (schema-parameter 'solution String))
        "Target types of an MDK v6 solution (.csolution.yml), read from the file itself."
        'read handler/csolution-targets)
    (op 'csolution_build (list (schema-parameter 'solution String)
                               (option 'target String)
                               (option 'context String)
                               (option 'mode String))
        "Build an MDK v6 solution with cbuild: solution is the .csolution.yml, target a target type (optionally @set), context a project.build-type when only one project is wanted, mode rebuild for a clean build. The full output is saved as a log; the answer names it and lists the problem lines."
        'write handler/csolution-build)
    (op 'pyocd_flash (list (schema-parameter 'runFile String)
                           (option 'timeoutSeconds Int64))
        "Download an MDK v6 image with pyOCD from the build's run description (the *.cbuild-run.yml cbuild wrote: probe, device, image, reset). The target is left running."
        'write handler/pyocd-flash)
    (op 'history_list (list (option 'limit Int64) (option 'tool String))
        "The runs kept on this computer, newest first: builds, downloads, debug sessions and memory reads of every toolchain, each with its verdict, one line of summary and the log that holds the full output. Read this to see what was already tried on a project and how it ended."
        'read handler/history-list)
    (op 'log_tail (list (schema-parameter 'path String) (option 'lines Int64))
        "The last N lines (80 by default) of a log file a build, flash or history record names."
        'read handler/log-tail))
   (make-app-schema "jig" 1 #:records '())))
