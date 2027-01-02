#lang racket/base
;; Jig's operation table: the one contract every entry point is derived
;; from. The command line (app/cli.rkt) and the MCP server (app/mcp.rkt)
;; are thin adapters over this table; the desktop UI calls the same
;; procedures. It depends on no UI runtime, so an agent can use it without
;; the desktop app running.
;;
;; Results are Keel app-values: hashes carry string keys and every symbol
;; becomes a string. Errors are app-errors whose `code` is a stable key and
;; whose `detail` carries what the agent needs to act (paths, log lines).

(require json
         keel/error
         keel/json
         keel/operation
         keel/schema
         keel/value
         racket/file
         racket/format
         racket/list
         racket/string
         "../i18n/en.rkt"
         "board.rkt"
         "ccs.rkt"
         "discover.rkt"
         "errors.rkt"
         "history.rkt"
         "iar.rkt"
         "iar-cspy.rkt"
         "keil.rkt"
         "csolution.rkt"
         "probe.rkt"
         "serial.rkt"
         "session.rkt"
         "verdict.rkt")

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
;; English); `detail` carries the specifics: the path, the log lines.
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
    "err-probe-missing" "err-probe-target" "err-tool-missing"
    "err-serial-no-port" "err-serial-open-failed" "err-serial-quiet"
    "board-unknown" "board-locked" "board-fault"
    "session-unknown" "session-closed" "session-open" "session-sealed" "session-self-signed"))

;; ---- helpers -------------------------------------------------------------------

(define (opt input key default)
  (if (and (hash-has-key? input key) (hash-ref input key))
      (hash-ref input key)
      default))

(define (option name type)
  (schema-parameter name (optional-type type)))

(define (json-params-strings params)
  (if (hash? params)
      (for/hash ([(k v) (in-hash params)])
        (values (if (symbol? k) (symbol->string k) (format "~a" k)) v))
      (hash)))

;; The parameters an operation declares; anything else is bookkeeping.
(define (declared-parameters name)
  (define op (lookup-operation jig-operations name))
  (for/list ([p (in-list (schema-command-parameters (operation-command op)))])
    (cons (schema-parameter-name p) (schema-parameter-type p))))

(define (declared-parameter-names name)
  (map car (declared-parameters name)))

(define (unwrap-optional type)
  (if (optional-type? type) (optional-type-element type) type))

;; Session bindings and JSON params arrive as text while the operation
;; declares Int64 or Bool; convert here instead of failing the call.
(define (coerce-value type value)
  (define t (unwrap-optional type))
  (cond
    [(not (scalar-type? t)) value]
    [else
     (case (scalar-type-name t)
       [(Int64)
        (cond [(exact-integer? value) value]
              [(and (string? value) (string->number value) (exact? (string->number value))) (string->number value)]
              [(and (string? value) (string->number value)) (inexact->exact (truncate (string->number value)))]
              [else value])]
       [(Float64)
        (cond [(number? value) value]
              [(and (string? value) (string->number value)) (string->number value)]
              [else value])]
       [(Bool)
        (cond [(boolean? value) value]
              [(and (string? value) (member value '("true" "#t" "1"))) #t]
              [(and (string? value) (member value '("false" "#f" "0"))) #f]
              [else value])]
       [(String) (if (string? value) value (format "~a" value))]
       [else value])]))

;; ---- handlers (one per operation; plain so the table stays readable) -----------

(define (handler/tools-list input)
  (run (lambda () (installed-tools))))

;; ---- the serial line ------------------------------------------------------------

(define (maybe-string input key)
  (let ([value (opt input key #f)])
    (and (string? value) (non-empty-string? value) value)))

;; A port, a file a terminal is writing, or a board that names its own port;
;; the answer is the bytes that arrived, and where the next capture continues.
(define (handler/serial-tail input)
  (run (lambda ()
         (define board-id (maybe-string input "board"))
         (define board (and board-id
                            (or (board-find board-id)
                                (raise-jig-error 'board-unknown board-id))))
         (define board-port (and board (hash-ref board 'serial "")))
         (define port (or (maybe-string input "port") board-port))
         (define path (maybe-string input "path"))
         ;; A board that names no port cannot stand in for one; saying so is
         ;; better than opening nothing and calling it quiet.
         (when (and board (not (maybe-string input "port")) (not path)
                    (not (and (string? board-port) (non-empty-string? board-port))))
           (raise-jig-error 'err-arg
                            (format "board ~a names no serial port; give port or path" board-id)))
         (serial-capture #:port port
                         #:path path
                         #:baud (opt input "baud" 115200)
                         #:seconds (opt input "seconds" 2)
                         #:since (opt input "since" 0)
                         #:lines (opt input "lines" 40)))))

(define (handler/serial-ports input)
  (run (lambda ()
         (define ports ((current-port-list)))
         (hash 'ports ports
               'reader (if (eq? (system-type) 'windows) "powershell" "stty")
               'none (if (null? ports)
                         "No serial port on this computer. Plug the target's UART in, or give serial_tail a capture file."
                         "")))))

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

;; ---- boards and sessions ------------------------------------------------------

(define board-field-names
  '("id" "label" "toolchain" "part" "probe" "serial" "power" "workspace" "ccxml" "project" "note"))

(define (board-fields input)
  (for/hash ([k (in-list board-field-names)])
    (values (string->symbol k)
            (let ([v (opt input k "")])
              (cond [(path? v) (path->string v)]
                    [(string? v) v]
                    [else (format "~a" v)])))))

;; `params` on the session operations is a JSON object in one string: the
;; operation table takes typed parameters, and an agent has to be able to
;; forward them without a second schema.
(define (json-params text)
  (cond
    [(or (not (string? text)) (equal? (string-trim text) "")) (hash)]
    [else
     (define v (with-handlers ([exn:fail? (lambda (_)
                                            (raise-jig-error 'err-arg "params must be a JSON object"))])
                 (string->jsexpr text)))
     (unless (hash? v) (raise-jig-error 'err-arg "params must be a JSON object"))
     (for/hash ([(k x) (in-hash v)])
       (values k (cond [(string? x) x] [(number? x) (format "~a" x)] [else (format "~a" x)])))]))

(define (handler/board-add input)
  (run (lambda () (board-add! (board-fields input)))))

(define (handler/board-list input)
  (run (lambda () (hash 'boards (board-list)))))

(define (handler/board-remove input)
  (run (lambda () (board-remove! (format "~a" (hash-ref input "id"))))))

(define (handler/board-note input)
  (run (lambda () (board-note! (format "~a" (hash-ref input "id")) (format "~a" (hash-ref input "text"))))))

(define (handler/board-acquire input)
  (run (lambda ()
         (board-acquire! (format "~a" (hash-ref input "id"))
                         (opt input "holder" "agent")
                         (opt input "minutes" 45)
                         (opt input "session" "")
                         (opt input "kind" "agent")))))

(define (handler/board-release input)
  (run (lambda ()
         (board-release! (format "~a" (hash-ref input "id")) (opt input "session" "")))))

(define (handler/session-open input)
  (run (lambda ()
         (session-open! (let ([b (opt input "board" "")]) (if (path? b) (path->string b) b))
                        (opt input "toolchain" "ccs")
                        (opt input "holder" "agent")
                        (json-params-strings (json-params (opt input "params" "")))
                        (opt input "plan" "")
                        (opt input "acceptance" "")))))

(define (handler/session-focus input)
  (run (lambda ()
         (define id (format "~a" (opt input "session" "")))
         (if (non-empty-string? id)
             (hash 'focused (session-focus! id))
             (hash 'focused (session-focus-clear!))))))

(define (handler/session-list input)
  (run (lambda ()
         (define focused (session-focused))
         (hash 'sessions
               (for/list ([s (in-list (session-list (max 1 (min 200 (opt input "limit" 20)))) )])
                 (hash 'id (hash-ref s 'id)
                       'board (hash-ref s 'board "")
                       'toolchain (hash-ref s 'toolchain)
                       'opened (hash-ref s 'opened "")
                       'closed (hash-ref s 'closed "")
                       'status (hash-ref s 'status "open")
                       'plan (hash-ref s 'plan "")
                       'acceptance (hash-ref s 'acceptance "")
                       'decision (hash-ref s 'decision "")
                       'signed (hash-ref s 'signed "")
                       ;; The run the environment is writing into right now.
                       'focused (equal? focused (hash-ref s 'id))
                       'summary (session-summary s)))))))

(define (handler/session-show input)
  (run (lambda ()
         (define s (session-required (format "~a" (hash-ref input "session"))))
         (define tail (max 1 (min 500 (opt input "actions" 50))))
         (define actions (hash-ref s 'actions '()))
         (define summary (session-summary s))
         (define id (hash-ref s 'id))
         (hash 'session (hash 'id id
                              'board (hash-ref s 'board "")
                              'toolchain (hash-ref s 'toolchain)
                              'holder (hash-ref s 'holder "")
                              'opened (hash-ref s 'opened "")
                              'closed (hash-ref s 'closed "")
                              'status (hash-ref s 'status "open")
                              'plan (hash-ref s 'plan "")
                              'acceptance (hash-ref s 'acceptance "")
                              'decision (hash-ref s 'decision "")
                              'closedBy (hash-ref s 'closedBy "")
                              'closedNote (hash-ref s 'closedNote "")
                              ;; The sign-off, and the fact that a signed run
                              ;; no longer changes (session-sign!).
                              'signed (hash-ref s 'signed "")
                              'signedBy (hash-ref s 'signedBy "")
                              'signedAnswer (hash-ref s 'signedAnswer "")
                              'signedNote (hash-ref s 'signedNote "")
                              'sealed (session-sealed? s)
                              ;; A run called met while something failed or
                              ;; stayed unknown: true, and the surface says so.
                              'conflict (and (equal? (hash-ref s 'decision "") "met")
                                             (> (+ (hash-ref summary 'fail 0) (hash-ref summary 'unknown 0)) 0))
                              ;; True while the environment writes the actions
                              ;; the agent runs straight at the toolchain.
                              'focused (equal? (session-focused) id)
                              'summary summary)
               'bindings (session-bindings s)
               'notes (hash-ref s 'notes '())
               'actions (take-right actions (min tail (length actions)))
               'path (path->string (session-path (hash-ref s 'id)))))))

;; Keel handlers answer a value; a failed action is not an error of the
;; call but a `verdict` in the archive, so the agent reads it from the
;; action instead of from an exception.
(define (op-summary v)
  (cond
    [(not (hash? v)) ""]
    ;; A capture says how much the line gave, not how many bytes a file had.
    [(serial-summary v)]
    [(hash-has-key? v "ports") (format "~a port(s)" (length (hash-ref v "ports")))]
    [(hash-has-key? v "errors")
     (format "~a error(s), ~a warning(s)" (hash-ref v "errors") (hash-ref v "warnings" 0))]
    [(hash-has-key? v "bytes") (format "~a byte(s)" (hash-ref v "bytes"))]
    [(hash-has-key? v "pc") (format "~a at ~a" (hash-ref v "state" "") (hash-ref v "pc" ""))]
    [(hash-has-key? v "state") (format "target ~a" (hash-ref v "state"))]
    ;; The IDE service up is the fact worth a line; the log path is not.
    [(hash-has-key? v "service-running?")
     (if (hash-ref v "service-running?")
         (format "IDE service up on port ~a" (hash-ref v "port" "?"))
         "IDE service not running")]
    [(hash-has-key? v "sessions") (format "~a session(s)" (length (hash-ref v "sessions")))]
    [(hash-has-key? v "breakpoint") (format "stopped at ~a" (hash-ref v "breakpoint"))]
    [(let ([log (hash-ref v "log" #f)])
       (and (string? log) (> (string-length log) 0)))
     (format "log ~a" (hash-ref v "log"))]
    [else ""]))

(define (handler/session-act input)
  (run (lambda ()
         (define sid (format "~a" (hash-ref input "session")))
         (define s (session-required sid))
         ;; A signed run is final, and that is the fact worth naming: closed is
         ;; only the state it passed through on the way there.
         (when (session-sealed? s)
           (raise-jig-error 'session-sealed sid))
         (when (equal? (hash-ref s 'status) "closed")
           (raise-jig-error 'session-closed sid))
         (define opname (format "~a" (hash-ref input "op")))
         (unless (hash-has-key? (operation-table-operations jig-operations) opname)
           (raise-jig-error 'err-arg (format "unknown operation: ~a" opname)))
         ;; `string->jsexpr` gives symbol keys; parameters are named by strings.
         (define extra (json-params-strings (json-params (opt input "params" ""))))
         (define bound (session-bindings s))
         (define merged
           (for/fold ([acc (hash)]) ([(k v) (in-hash bound)]) (hash-set acc k v)))
         (define with-extra
           (for/fold ([acc merged]) ([(k v) (in-hash extra)]) (hash-set acc k v)))
         ;; One archive is one vendor session: an operation that asks for a
         ;; `sessionId` gets the archive's id unless the caller named its own.
         (define with-binding (if (hash-has-key? with-extra "sessionId") with-extra (hash-set with-extra "sessionId" sid)))
         ;; Keel refuses parameters an operation never declared, and the
         ;; session carries its own bookkeeping (`session`, `op`, ...), so only
         ;; the declared names are handed to the operation.
         (define final
           (for/hash ([pair (in-list (declared-parameters opname))]
                      #:when (hash-has-key? with-binding (car pair)))
             (values (car pair) (coerce-value (cdr pair) (hash-ref with-binding (car pair))))))
         (define started (current-inexact-milliseconds))
         ;; The archive is written here, with this call's own row: the operation
         ;; must not also archive itself on the way through (auto-archive?).
         (define result (parameterize ([auto-archive? #f])
                          (call-operation jig-operations opname final)))
         (define seconds (/ (- (current-inexact-milliseconds) started) 1000.0))
         (define ok? (call-result-ok? result))
         (define verdict
           (if ok?
               (ok-verdict (op-summary (call-result-value result)))
               (verdict-of-error-code (app-error-code (call-result-value result))
                                      (app-error-message (call-result-value result)))))
         (define payload (if ok?
                            (->app-value (call-result-value result))
                            (app-error-data (call-result-value result))))
         (define action (action-of opname final verdict seconds #f
                                  (app-value->json-string (if (hash? payload) payload (hasheq "value" payload)))))
         (define numbered (session-append-action! sid action))
         ;; Acting on a run is working on it: the toolchain calls that follow
         ;; from anywhere land in this archive too.
         (session-focus! sid)
         (hash 'session sid
               'action numbered
               'verdict (hash-ref numbered 'verdict)
               'reason (hash-ref numbered 'reason)
               'message (hash-ref numbered 'message)
               'next (hash-ref numbered 'next)
               'seconds (hash-ref numbered 'seconds)
               'result (if ok? (->app-value (call-result-value result)) (hasheq 'error (app-error-code (call-result-value result))))))))

(define (handler/session-note input)
  (run (lambda ()
         (define anchors
           (let ([a (opt input "anchors" "")])
             (if (string? a)
                 (filter non-empty-string? (map string-trim (string-split a ",")))
                 '())))
         (session-note! (format "~a" (hash-ref input "session"))
                        (format "~a" (hash-ref input "text"))
                        (opt input "author" "person")
                        anchors))))

(define (handler/session-close input)
  (run (lambda ()
         (session-close! (format "~a" (hash-ref input "session"))
                         (opt input "note" "")
                         (opt input "decision" "")
                         (opt input "author" "person")))))

(define (handler/session-sign input)
  (run (lambda ()
         (session-sign! (format "~a" (hash-ref input "session"))
                        (format "~a" (hash-ref input "author"))
                        (opt input "note" "")
                        (opt input "answer" "agreed")))))

(define (handler/session-remove input)
  (run (lambda ()
         (session-remove! (format "~a" (hash-ref input "session"))))))

(define (handler/session-export input)
  (run (lambda ()
         (session-export! (format "~a" (hash-ref input "session"))
                          (opt input "path" "")))))

(define (handler/session-diff input)  (run (lambda ()
         (hash 'a (format "~a" (hash-ref input "a"))
               'b (format "~a" (hash-ref input "b"))
               'rows (session-diff (format "~a" (hash-ref input "a"))
                                   (format "~a" (hash-ref input "b")))))))

(define (handler/evidence-show input)
  (run (lambda ()
         (define id (format "~a" (hash-ref input "id")))
         (define path (build-path (current-data-dir) "evidence" (format "~a.json" id)))
         (unless (file-exists? path)
           (raise-jig-error 'err-path-missing (path->string path)))
         (hash 'id id 'path (path->string path) 'payload (file->string path)))))

;; ---- operation table ------------------------------------------------------------

;; The operations whose runs are kept in the history: everything that
;; changes the target or the project, and the two memory reads. Status
;; and list calls are asked dozens of times a session and say nothing
;; about a run.
(define recorded-ops
  '(ccs_build ccs_flash ccs_debug_launch ccs_read_memory ccs_terminate ccs_resume ccs_step ccs_restart ccs_reset ccs_load ccs_breakpoint_set
    iar_build iar_flash iar_run iar_read_memory iar_debug keil_build keil_flash
    jlink_flash jlink_read_memory openocd_flash csolution_build pyocd_flash
    serial_tail))

;; ---- archiving what the toolchain does ------------------------------------------

;; Off while `session_act` writes its own action, so one call is not archived
;; twice: the explicit path builds the row itself.
(define auto-archive? (make-parameter #t))

;; A toolchain operation that changes the target is an action of the run being
;; worked on: the agent calls `ccs_flash` the way it already does, and the
;; verdict, the reason key and the evidence land in the archive with no second
;; call to record it. The answer gains an `archived` field so the caller can
;; name the row it produced.
(define (archive-action name input value ok? seconds)
  (define sid (session-focused))
  (and sid
       (let* ([verdict (if ok?
                           (ok-verdict (op-summary (->app-value value)))
                           (verdict-of-error-code (app-error-code value)
                                                  (app-error-message value)))]
              [payload (if ok? (->app-value value) (app-error-data value))]
              [action (action-of name input verdict seconds #f
                                 (app-value->json-string
                                  (if (hash? payload) payload (hasheq "value" (->app-value payload)))))]
              [numbered (session-append-action! sid action)])
         (hash "session" sid
               "n" (hash-ref numbered 'n 0)
               "verdict" (hash-ref numbered 'verdict)
               "reason" (hash-ref numbered 'reason)))))

;; `archived` is the row when the action landed, `#f` when no run is watching,
;; and "lost" when a run was watching but the write failed. All three are said
;; out loud: a toolchain call that leaves no record should not look like one
;; that did.
(define (attach-archived value archived)
  (cond
    [(app-error? value)
     (make-app-error (app-error-code value) (app-error-message value)
                     (hash-set (if (hash? (app-error-data value)) (app-error-data value) (hasheq))
                               "archived" archived))]
    [(hash? value) (hash-set value "archived" archived)]
    [else value]))

(define (op name parameters description permission handler)
  (define wrapped
    (if (memq name recorded-ops)
        (lambda (input)
          (define started (current-inexact-milliseconds))
          (define value (handler input))
          (define seconds (/ (- (current-inexact-milliseconds) started) 1000.0))
          (define ok? (not (app-error? value)))
          (with-handlers ([exn:fail? (lambda (_) (void))])
            (history-append! (record-of name input value)))
          ;; A run that closed between two calls must not take the action, and
          ;; a broken archive must not fail the toolchain call: the answer
          ;; stands, the row is what was lost.
          (define archived
            (and (auto-archive?)
                 (with-handlers ([exn:fail? (lambda (_) "lost")])
                   (archive-action name input value ok? seconds))))
          (if (auto-archive?)
              (attach-archived value archived)
              value))
        handler))
  (make-operation name parameters Value error-codes
                  #:description description
                  #:permission permission
                  #:handler wrapped))

(define jig-operations
  (make-operation-table
   (list
    (op 'tools_list '()
        "List the vendor toolchains this computer has (CCS, IAR, Keil, GCC, J-Link, OpenOCD): where each one is installed, its version when known, which systems it exists on, and whether it is found here. Call this first to see what you can drive."
        'read handler/tools-list)
    (op 'serial_ports '()
        "The serial ports this computer has (COM7, /dev/ttyUSB0). A board names its own port; this answers which ports exist before you name one, and says so when there are none."
        'read handler/serial-ports)
    (op 'serial_tail (list (option 'port String) (option 'path String) (option 'board String)
                           (option 'baud Int64) (option 'seconds Int64)
                           (option 'since Int64) (option 'lines Int64))
        "Read what a target said on its UART. Give port (a live port, read for seconds at baud, 2 s at 115200 by default), path (a capture file a terminal is writing; since is the byte offset that call's next field returned last time, so each call reads only what arrived) or board (the port that board records). Answers the lines with their bytes, the port or file they came from and, for a file, the offset to continue from; an opened port that stayed quiet is `unknown` (serial.quiet), not a failure. While a run is focused the capture lands in it as an action, which is what makes a boot log part of the record instead of a scrollback."
        'read handler/serial-tail)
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
        "State of Keil 碌Vision on this computer: install root and whether UV4.exe exists. 碌Vision exists on Windows only."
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
        'read handler/log-tail)
    (op 'board_list '()
        "The boards on this bench, with identity (part, probe, serial port, power channel), state (free, held, fault), the holder and the lease left, and the last session with its verdict. Call this first: a board is held by one session at a time, so two agents never share one."
        'read handler/board-list)
    (op 'board_add (list (option 'id String)
                         (schema-parameter 'label String)
                         (option 'toolchain String)
                         (option 'part String)
                         (option 'probe String)
                         (option 'serial String)
                         (option 'power String)
                         (option 'workspace String)
                         (option 'ccxml String)
                         (option 'project String)
                         (option 'note String))
        "Declare a board: label is what a person calls it (\"LP-AM261 on the left bench\"); id defaults to a slug of the label. part is the target part, probe its debug probe, serial the UART port, power the supply channel. workspace/ccxml/project are the defaults a session on this board starts with."
        'write handler/board-add)
    (op 'board_remove (list (schema-parameter 'id String))
        "Remove a board from the bench. A held board is not removed; release it first."
        'write handler/board-remove)
    (op 'board_note (list (schema-parameter 'id String) (schema-parameter 'text String))
        "Add one line to a board's note - what the bench knows about this one (\"second boot stage needs the FPGA configured first\"). Notes are appended and never replaced."
        'write handler/board-note)
    (op 'board_acquire (list (schema-parameter 'id String)
                             (option 'holder String)
                             (option 'minutes Int64)
                             (option 'session String)
                             (option 'kind String))
        "Hold a board for one holder: answers the board with its lease. A board already held by someone else answers board.locked and names the holder. The lease expires, so a dead process never leaves a board stuck."
        'write handler/board-acquire)
    (op 'board_release (list (schema-parameter 'id String) (option 'session String))
        "Release a board. When session is given, it is refused if another session holds it."
        'write handler/board-release)
    (op 'session_open (list (option 'board String)
                            (option 'toolchain String)
                            (option 'holder String)
                            (option 'params String)
                            (option 'plan String)
                            (option 'acceptance String))
        "Open a session on a board: it holds the board (when board is given), remembers the bindings (params, a JSON object such as {\"sessionId\":\"1\",\"coreId\":\"0\"}), and writes the archive. Write the plan (what you mean to establish) and the acceptance condition (what would make the run met) before you touch the target: they are what the archive is judged against later. Every later action goes through session_act, so the agent stops carrying session ids and core ids itself."
        'write handler/session-open)
    (op 'session_act (list (schema-parameter 'session String)
                           (schema-parameter 'op String)
                           (option 'params String))
        "Run one operation inside a session and record it in the archive: verdict, reason, duration and evidence. Missing parameters are filled from the session's bindings. A failed operation is not an error of this call - read the action's verdict. Example: session=s-..., op=ccs_read_memory, params={\"address\":\"0x60080000\",\"bytes\":\"64\"}."
        'write handler/session-act)
    (op 'session_focus (list (option 'session String))
        "Point the environment at one open run, so the toolchain operations you call directly (ccs_flash, iar_build, jlink_flash ...) are archived as actions of that run with a verdict, a reason key and evidence - no need to wrap each one in session_act. Call it with no session to record nothing; session_open already focuses the run it opens."
        'write handler/session-focus)
    (op 'session_list (list (option 'limit Int64))
        "The sessions archived on this computer, newest first, each with its counts (ok, fail, unknown) and total duration."
        'read handler/session-list)
    (op 'session_show (list (schema-parameter 'session String) (option 'actions Int64))
        "One archived session: bindings, counts, notes, and the last N actions with their verdicts, reasons, evidence ids and durations. Read this instead of re-running a board: it is the same run, without the hardware."
        'read handler/session-show)
    (op 'session_note (list (schema-parameter 'session String)
                            (schema-parameter 'text String)
                            (option 'author String)
                            (option 'anchors String))
        "Attach a conclusion to a session. anchors is a comma separated list of action numbers or evidence ids the conclusion rests on; a note without anchors is shown as unknown, never as a finding."
        'write handler/session-note)
    (op 'session_close (list (schema-parameter 'session String)
                             (option 'note String)
                             (option 'decision String)
                             (option 'author String))
        "Close a session: stamp it, count the actions, release the board. decision answers the acceptance condition the run declared and is required when there is one: met, not-met or undecided. A run closed met while an action failed or stayed unknown answers conflict: true - that is allowed, the surface prints it."
        'write handler/session-close)
    (op 'session_sign (list (schema-parameter 'session String)
                            (schema-parameter 'author String)
                            (option 'note String)
                            (option 'answer String))
        "A second person signs a closed run: answer agreed or disputed, with a note. Either answer seals the archive - a signed run takes no further action, note or close - and the signer must be someone other than the person who closed it. This is the review step: the runner judges, someone else makes it final."
        'write handler/session-sign)
    (op 'session_remove (list (schema-parameter 'session String))
        "Delete one archived session file. Only a closed, unsigned run can be removed: an open run is being written into (session.open), and a signed run is final (session.sealed) - export it instead. Use this for a run opened on the wrong board or abandoned a minute in, so the picker stays readable. Evidence is kept: it is content addressed and another run may cite it."
        'write handler/session-remove)
    (op 'session_export (list (schema-parameter 'session String) (option 'path String))
        "Write one archived session as a Markdown file: target, plan, acceptance condition, decision, sign-off, every action with its verdict, reason, duration and evidence ids, the conclusions with their anchors, and the exact commands to replay it. Readable without Jig, so it can be attached to a ticket or mailed. path defaults to exports/<session>.md under the data root. A signed run exports like any other; the seal stops edits, not copies."
        'read handler/session-export)
    (op 'session_diff (list (schema-parameter 'a String) (schema-parameter 'b String))
        "Compare two archived sessions of the same board action by action: rows line up by what the action was (not by its index, so an inserted step does not shift the rest), and each row is named same, changed (operation, verdict, reason or message differ), added (only in b) or removed (only in a). Use it for \"this boot took 7 s, that one 26 min\"."
        'read handler/session-diff)
    (op 'evidence_show (list (schema-parameter 'id String))
        "The stored evidence behind an action: the operation's full answer, kept by id and readable without the board."
        'read handler/evidence-show))
   (make-app-schema "jig" 1 #:records '())))
