#lang racket/base
;; The IAR C-SPY backend over its Thrift service registry.
;;
;; CSpyServer2.exe -standalone -sockets starts the debugger without the
;; IDE and prints the port of its service registry. The backend calls
;; back into a few services of ours (the frontend, for dialogs; the
;; terminal I/O; the debug event listener), so those are served here on
;; 127.0.0.1 and registered with it. A session is started from the
;; batch debug settings of a project (the .xcl files iarbuild writes),
;; not from an IDE.
;;
;; The field ids follow the IDL IAR publishes with its Python client
;; (cspy-py, MIT). One CSpyServer2 process carries one session; the
;; backend is restarted for the next one.
;;
;; [impl-note] The field ids of the IDL structs are spelled out in the
;; specs below; a changed IDL shows up as a missing key, not as a misread.

(require racket/bytes
         racket/file
         racket/format
         racket/list
         racket/match
         racket/path
         racket/port
         racket/string
         racket/tcp
         "errors.rkt"
         "thrift.rkt")

(provide cspy-start
         cspy-stop
         cspy-alive?
         cspy-log
         cspy-call
         cspy-service-location
         cspy-events
         cspy-version
         cspy-session-start
         cspy-session-stop
         cspy-session-info
         cspy-core-state
         cspy-go
         cspy-wait-stopped
         cspy-halt
         cspy-reset
         cspy-step
         cspy-run-to
         cspy-breakpoint-set
         cspy-breakpoint-remove
         cspy-breakpoints
         cspy-eval
         cspy-locals
         cspy-stack
         cspy-read-memory
         cspy-write-memory
         cspy-registers
         cspy-terminal-output
         cspy-terminal-clear
         parse-debug-steps
         cspy-run-steps)

;; ---- backend process ----------------------------------------------------------

(struct cspy (process registry-port lock log-lines events terminal exited session)
  #:transparent)

;; Any path or string as the text the backend expects.
(define (->text value)
  (cond
    [(path? value) (path->string value)]
    [(string? value) value]
    [else (format "~a" value)]))

;; Debug events since the backend started, each (note description params).
(define (cspy-alive? backend)
  (define status
    (with-handlers ([exn:fail? (lambda (_) 'running)])
      (subprocess-status (cspy-process backend))))
  (eq? status 'running))

;; The last lines the backend wrote, newest first, for an error detail.
(define (cspy-log backend [lines 20])
  (define all (unbox (cspy-log-lines backend)))
  (take all (min lines (length all))))

(define (cspy-push-log! backend line)
  (set-box! (cspy-log-lines backend) (cons line (unbox (cspy-log-lines backend)))))

;; Start CSpyServer2 from `install-root` (the directory holding
;; common/bin) and wait for the port of its service registry.
(define (cspy-start install-root #:timeout-s [timeout-s 30.0])
  (define executable (build-path install-root "common" "bin" "CSpyServer2.exe"))
  (unless (file-exists? executable)
    (raise-jig-error 'err-iar-missing (path->string executable)))
  ;; The backend writes into its working directory; keep that out of the
  ;; installation and of the project.
  (define work-dir (make-temporary-directory "jig-cspy-~a"))
  (define-values (process out _in err)
    (parameterize ([current-directory work-dir])
      (subprocess #f #f #f (path->string executable) "-standalone" "-sockets")))
  (close-output-port _in)
  ;; Racket waits for a running subprocess before it exits, so a backend
  ;; still alive at the end of the process is killed here.
  (exit-handler
   (let ([previous (exit-handler)])
     (lambda (code)
       (cspy-kill backend)
       (previous code))))
  (define log-cell (box '()))
  (define (drain port)
    (thread
     (lambda ()
       (let loop ()
         (define line (read-line port))
         (unless (eof-object? line)
           (cspy-push-log! backend line)
           (loop))))))
  (define backend (cspy process #f (make-semaphore 1) log-cell (box '()) (box #"") (box #f) (box #f)))
  (drain out)
  (drain err)
  (define deadline (+ (current-inexact-milliseconds) (* 1000 timeout-s)))
  (define registry-port
    (let loop ()
      (define hit
        (for/first ([line (in-list (reverse (unbox log-cell)))]
                    #:when (regexp-match? #rx"port: ([0-9]+)" line))
          (string->number (cadr (regexp-match #rx"port: ([0-9]+)" line)))))
      (cond
        [hit hit]
        [(not (cspy-alive? backend))
         (raise-jig-error 'err-iar-target
                          (format "CSpyServer2 exited before publishing a service registry.~a"
                                  (string-join (cspy-log backend) "\n")))]
        [(< (current-inexact-milliseconds) deadline) (sleep 0.1) (loop)]
        [else
         (cspy-kill backend)
         (raise-jig-error 'err-iar-target
                          (format "CSpyServer2 did not publish a service registry within ~a s.~a"
                                  timeout-s (string-join (cspy-log backend) "\n")))])))
  (define ready (struct-copy cspy backend [registry-port registry-port]))
  (register-callbacks ready)
  ready)

(define (cspy-kill backend)
  (when (cspy-alive? backend)
    (with-handlers ([exn:fail? (lambda (_) (void))])
      (subprocess-kill (cspy-process backend) #t)
      (subprocess-wait (cspy-process backend)))))

;; Stop the session if one is active, then the backend process.
(define (cspy-stop backend)
  (with-handlers ([exn:fail? (lambda (_) (void))])
    (when (unbox (cspy-session backend))
      (cspy-session-stop backend)))
  (cspy-kill backend))

;; ---- the services the backend calls back into --------------------------------

;; The frontend: every dialog is answered "cancel" so a session never
;; waits on a person.
(define (frontend-handler method _args)
  (case method
    [(GetServiceVersion) (list 'struct (tstruct (list (cons 1 (i32 1)) (cons 2 (i32 0)))))]
    [(isAlive messageBoxAsync showFileProperties openFileExplorer closeProgressBar showView editSourceLocation)
     'void]
    [(messageBox) (list 'i32 1)]                              ; kMsgResCancel
    [(openFileDialog openIHostFileDialog openDirectoryDialog openSaveDialog)
     (list 'list (tlist 'string '()))]
    [(createProgressBar) (list 'i32 1)]
    [(updateProgressBarValue updateProgressBarMessage) (list 'bool #f)]
    [(openElementSelectionDialog) (list 'i32 -1)]
    [(openMultipleElementSelectionDialog) (list 'list (tlist 'i32 '()))]
    [(handlesAliasStorage) (list 'bool #f)]
    [(loadAliases) (list 'map (tmap 'string 'string '()))]
    [(resolveAliasForFile) (list 'string "")]
    [(getActiveTheme) (list 'map (tmap 'i32 'string '()))]  ; no theme for a headless frontend
    [(invokeDialog) (list 'struct (tstruct (list (cons 1 (i32 1)))))]  ; kCancel
    [(getCapabilities) (list 'struct (tstruct (list (cons 1 #f))))]
    [else (raise (format "frontend: unknown method ~a" method))]))

;; The terminal I/O of the program under debug: its output is kept for
;; `cspy-terminal-output`; input is answered with nothing.
(define (libsupport-handler backend)
  (lambda (method args)
    (case method
      [(GetServiceVersion) (list 'struct (tstruct (list (cons 1 (i32 1)) (cons 2 (i32 0)))))]
      [(printOutputBinary printOutput)
       (define data (cdar args))
       (set-box! (cspy-terminal backend)
                 (bytes-append (unbox (cspy-terminal backend)) (if (bytes? data) data #"")))
       'void]
      [(exit)
       (set-box! (cspy-exited backend) (if (null? args) 0 (cdar args)))
       'void]
      [(reportAssert) 'void]
      [(requestInputBinary) (list 'binary #"")]
      [(requestInput) (list 'string "")]
      [else (raise (format "libsupport: unknown method ~a" method))])))

;; Debug events and log lines from the backend. Events are kept newest
;; last with a running number so a wait can ask for those after a mark.
(define (event-handler backend)
  (lambda (method args)
    (case method
      [(GetServiceVersion) (list 'struct (tstruct (list (cons 1 (i32 1)) (cons 2 (i32 0)))))]
      [(postDebugEvent)
       (define event (struct->hash debug-event-spec (cdar args)))
       (define note (hash-ref event 'note #f))
       (when note
         (set-box! (cspy-events backend)
                   (append (unbox (cspy-events backend))
                           (list (list note (hash-ref event 'descr "") (hash-ref event 'params '()))))))
       'void]
      [(postLogEvent)
       (define event (struct->hash log-event-spec (cdar args)))
       (cspy-push-log! backend (format "backend: ~a" (hash-ref event 'text "")))
       'void]
      [else 'void])))

(define debug-event-spec (hash 1 '(note . i32) 2 '(descr . string) 3 '(params . (list string))))
(define log-event-spec (hash 1 '(cat . i32) 2 '(text . string) 3 '(timestamp . i64)))

;; Register the callback services with the backend's registry.
(define (register-callbacks backend)
  (for ([entry (in-list (list (cons "frontend" frontend-handler)
                             (cons "libsupport" (libsupport-handler backend))
                             (cons "debugger.eventhandler" (event-handler backend))))])
    (define name (car entry))
    (define handler (cdr entry))
    ;; Every callback is logged: when a session stalls, the last line
    ;; names the call the backend is waiting on.
    (define server
      (thrift-serve
       (lambda (method args)
         (cspy-push-log! backend (format "callback: ~a.~a" name method))
         (handler method args))))
    (define location
      (tstruct (list (cons 1 "127.0.0.1")
                     (cons 2 (i32 (thrift-server-port server)))
                     (cons 3 (i32 0))                   ; Binary
                     (cons 4 (i32 0)))))                 ; Socket
    (registry-call backend "registerService" (list (cons 1 (car entry)) (cons 2 location)))))

;; ---- calls ---------------------------------------------------------------------

(define service-exception-spec
  (hash 1 '(message . string) 2 '(service-name . string) 3 '(exception-descr . string)))

(define (raise-service-error method fields)
  (define decoded (struct->hash service-exception-spec fields))
  (raise-jig-error 'err-iar-target
                   (format "registry.~a: ~a" method (hash-ref decoded 'message "?"))))

;; One call to the service registry.
(define (registry-call backend method args #:deadline [deadline-s 10.0])
  (match (thrift-call "127.0.0.1" (cspy-registry-port backend) method args
                      #:deadline deadline-s #:result-type 'void)
    [(list 'ok _) (void)]
    [(list 'throw fields) (raise-service-error method fields)]
    [(list 'error message) (raise-jig-error 'err-iar-target (format "registry.~a: ~a" method message))]
    [(list 'exn e) (raise-jig-error 'err-iar-target (format "registry.~a: ~a" method (exn-message e)))]))

;; Where a service listens, as (host . port). The services of a session
;; appear once it has started, so they are looked up on first use.
(define (cspy-service-location backend name)
  (match (thrift-call "127.0.0.1" (cspy-registry-port backend) "waitForService"
                      (list (cons 1 name) (cons 2 (i32 15000)))
                      #:deadline 20.0
                      #:result-type (hash 1 '(host . string) 2 '(port . i32)))
    [(list 'ok location) (cons (hash-ref location 'host "127.0.0.1") (hash-ref location 'port 0))]
    [(list 'throw fields) (raise-service-error "waitForService" fields)]
    [(list 'error message) (raise-jig-error 'err-iar-target message)]
    [(list 'exn e) (raise-jig-error 'err-iar-target (exn-message e))]))

(define cspy-exception-spec
  (hash 1 '(code . i32) 2 '(method . string) 3 '(message . string) 4 '(culprit . string)))

;; shared.DcResultConstant, for the exceptions that carry no message.
(define dc-result-names
  '#("kDcOk" "kDcRequestedStop" "kDcOtherStop" "kDcUnconditionalStop" "kDcSympatheticStop"
     "kDcBusy" "kDcError" "kDcFatalError" "kDcLicenseViolation" "kDcSilentFatalError"
     "kDcFailure" "kDcDllLoadLibFailed" "kDcDllFuncNotFound" "kDcDllFuncSlotEmpty"
     "kDcDllVersionMismatch" "kDcUnavailable"))

(define (dc-result-name code)
  (if (and (exact-nonnegative-integer? code) (< code (vector-length dc-result-names)))
      (vector-ref dc-result-names code)
      (format "code ~a" code)))

(define (raise-cspy-exception method fields)
  (define decoded (struct->hash cspy-exception-spec fields))
  (define message (hash-ref decoded 'message "?"))
  (define text (if (string=? message "") (dc-result-name (hash-ref decoded 'code -1)) message))
  (raise-jig-error 'err-iar-target
                   (format "~a: ~a~a"
                           method
                           text
                           (let ([culprit (hash-ref decoded 'culprit "")])
                             (if (string=? culprit "") "" (format " (~a)" culprit))))))

;; One call to a backend service, serialized with the other calls.
(define (cspy-call backend service method args
                    #:deadline [deadline-s 60.0]
                    #:result-type [result-type 'void])
  (call-with-semaphore (cspy-lock backend)
    (lambda ()
      (define location (cspy-service-location backend service))
      (cspy-push-log! backend (format "call: ~a.~a" service method))
      (match (thrift-call (car location) (cdr location) method args
                          #:deadline deadline-s #:result-type result-type)
        [(list 'ok value) value]
        [(list 'throw fields) (raise-cspy-exception method fields)]
        [(list 'error message) (raise-jig-error 'err-iar-target (format "~a: ~a" method message))]
        [(list 'exn e) (raise-jig-error 'err-iar-target (format "~a: ~a" method (exn-message e)))]))))

;; ---- session -------------------------------------------------------------------

;; The debugger's own stack settings; these only matter to the IDE's
;; stack window, a headless session uses the defaults of the workbench.
(define stack-settings
  (tstruct (list (cons 1 #f) (cons 2 #t) (cons 3 #t) (cons 4 #t) (cons 5 (i32 90))
                  (cons 6 #t) (cons 7 "main") (cons 8 #f) (cons 9 (i32 50)))))

;; Start a session from a configuration with the keys driver (the driver
;; DLL), processor (the processor DLL), executable, options (the driver
;; options), setup-macros (device macros), plugins, flash-loader (a board
;; file, or #f), project (the .ewp path or #f), config (its name or #f).
;; The target is left stopped at `stop-symbol` ("main") when given.
(define (cspy-session-start backend configuration #:stop-symbol [stop-symbol "main"])
  (when (unbox (cspy-session backend))
    (raise-jig-error 'err-iar-target "a debug session is already active"))
  (define executable (hash-ref configuration 'executable))
  (unless (and executable (file-exists? executable))
    (raise-jig-error 'err-iar-no-image (format "~a" executable)))
  (define project (hash-ref configuration 'project #f))
  (define project-dir (if project (path->string (path-only project)) (path-only executable)))
  (define session
    (tstruct
     (list (cons 1 (->text (hash-ref configuration 'type "simulator")))
           (cons 2 (->text (hash-ref configuration 'driver)))
           (cons 3 (->text (hash-ref configuration 'processor)))
           (cons 4 (tlist 'string (map ->text (hash-ref configuration 'options '()))))
           (cons 8 (->text executable))
           (cons 9 (->text (hash-ref configuration 'toolkit-dir)))
           (cons 10 (hash-ref configuration 'target "arm"))
           (cons 11 (if project (->text (file-name-from-path project)) (->text (file-name-from-path executable))))
           (cons 12 (->text project-dir))
           (cons 14 stack-settings)
           (cons 15 (tlist 'string (map ->text (hash-ref configuration 'setup-macros '()))))
           (cons 16 (tlist 'string (map ->text (hash-ref configuration 'plugins '()))))
           (cons 17 (hash-ref configuration 'config ""))
           (cons 18 #f) (cons 19 #f) (cons 20 #f))))
  (set-box! (cspy-exited backend) #f)
  (set-box! (cspy-terminal backend) #"")
  (set-box! (cspy-events backend) '())
  (cspy-call backend "debugger" "startSession" (list (cons 1 session)))
  (for ([macro (in-list (hash-ref configuration 'setup-macros '()))])
    (cspy-call backend "debugger" "loadMacroFile" (list (cons 1 (->text macro)))))
  (define flash-loader (hash-ref configuration 'flash-loader #f))
  (when flash-loader
    (cspy-call backend "debugger" "flashModule"
               (list (cons 1 (->text flash-loader)) (cons 2 (->text executable))
                     (cons 3 (tlist 'string '())) (cons 4 (tlist 'string '())))
               #:deadline 600.0))
  (define loading
    (tstruct (list (cons 1 #t)      ; resetAfterLoad
                   (cons 2 #t)      ; callUserMacros
                   (cons 3 #f)      ; onlyPrefixNotation
                   (cons 4 #f)      ; suppressDownload
                   (cons 5 #f)      ; shouldAttach
                   (cons 6 #f)      ; shouldLeaveRunning
                   (cons 7 (tlist 'struct '())))))
  (cspy-call backend "debugger" "loadModuleWithOptions"
             (list (cons 1 (->text executable)) (cons 2 loading))
             #:deadline 600.0)
  (when (and stop-symbol (not (string=? stop-symbol "")))
    (cspy-run-to backend stop-symbol))
  (set-box! (cspy-session backend)
            (hash 'executable (->text executable)
                  'driver (->text (hash-ref configuration 'driver))
                  'processor (->text (hash-ref configuration 'processor))
                  'project (and project (->text project))
                  'config (hash-ref configuration 'config #f)
                  'stop-symbol stop-symbol))
  (cspy-session-info backend))

;; End the session; the backend process ends with it and is restarted
;; for the next one.
(define (cspy-session-stop backend)
  (when (unbox (cspy-session backend))
    (with-handlers ([exn:fail:jig? (lambda (_) (void))])
      (cspy-call backend "debugger" "exit" '() #:deadline 30.0))
    (set-box! (cspy-session backend) #f)
    (cspy-kill backend)))

(define (cspy-session-info backend)
  (define session (unbox (cspy-session backend)))
  (if session
      (hash 'active #t
            'executable (hash-ref session 'executable)
            'driver (hash-ref session 'driver)
            'processor (hash-ref session 'processor)
            'project (hash-ref session 'project)
            'config (hash-ref session 'config)
            'state (cspy-core-state-name (cspy-core-state backend)))
      (hash 'active #f)))

;; ---- run control ----------------------------------------------------------------

;; 0 stopped, 1 running, 2 sleeping, 3 unknown, 4 no power.
(define (cspy-core-state backend)
  (cspy-call backend "debugger" "getCoreState" (list (cons 1 (i32 0)))))

(define (cspy-core-state-name state)
  (case state
    [(0) "stopped"] [(1) "running"] [(2) "sleeping"] [(3) "unknown"] [(4) "no-power"]
    [else "unknown"]))

;; A stop is reported by a target-stopped event (note 0) that follows a
;; target-started one (note 1) after the mark; a core that reads stopped
;; before the target has started is still the old stop.
(define (cspy-wait-stopped backend mark #:timeout-s [timeout-s 30.0])
  (define deadline (+ (current-inexact-milliseconds) (* 1000 timeout-s)))
  (let loop ()
    (define events (list-tail (unbox (cspy-events backend))
                             (min mark (length (unbox (cspy-events backend))))))
    (define started? (for/or ([event (in-list events)]) (= (car event) 1)))
    (define stopped? (for/or ([event (in-list events)]) (and started? (= (car event) 0))))
    (cond
      [(unbox (cspy-exited backend))
       (hash 'state "exited" 'exit-code (unbox (cspy-exited backend)))]
      [stopped?
       (hash 'state "stopped" 'core-state (cspy-core-state-name (cspy-core-state backend)))]
      [(> (current-inexact-milliseconds) deadline)
       (hash 'state "running" 'core-state (cspy-core-state-name (cspy-core-state backend)))]
      [else (sleep 0.05) (loop)])))

;; The number of events recorded so far: a mark for `cspy-wait-stopped`.
(define (cspy-event-mark backend)
  (length (unbox (cspy-events backend))))

;; Start execution and wait until it stops again (a breakpoint, a halt or
;; the end of the program) or `timeout-s` pass.
(define (cspy-go backend #:timeout-s [timeout-s 30.0])
  (define mark (cspy-event-mark backend))
  (cspy-call backend "debugger" "go" '())
  (cspy-wait-stopped backend mark #:timeout-s timeout-s))

;; Run until the location `ule` (a symbol or file:line) is reached.
(define (cspy-run-to backend ule #:timeout-s [timeout-s 30.0])
  (define mark (cspy-event-mark backend))
  (cspy-call backend "debugger" "runToULE" (list (cons 1 ule) (cons 2 #t)))
  (cspy-wait-stopped backend mark #:timeout-s timeout-s))

(define (cspy-halt backend)
  (define mark (cspy-event-mark backend))
  (cspy-call backend "debugger" "stop" '())
  (cspy-wait-stopped backend mark #:timeout-s 5.0))

(define (cspy-reset backend)
  (cspy-call backend "debugger" "reset" '()))

;; One step of the given kind: over, into or out.
(define (cspy-step backend kind #:timeout-s [timeout-s 10.0])
  (define mark (cspy-event-mark backend))
  (case kind
    [(over) (cspy-call backend "debugger" "stepOver" (list (cons 1 #f)))]
    [(into) (cspy-call backend "debugger" "step" (list (cons 1 #f)))]
    [(out) (cspy-call backend "debugger" "stepOut" '())]
    [else (raise-jig-error 'err-arg (format "unknown step kind: ~a" kind))])
  (cspy-wait-stopped backend mark #:timeout-s timeout-s))

(define (cspy-version backend)
  (cspy-call backend "debugger" "getVersionString" '() #:result-type 'string))

;; ---- breakpoints ---------------------------------------------------------------

(define breakpoint-spec
  (hash 1 '(id . i32) 2 '(ule . string) 3 '(category . string) 4 '(descriptor . string)
        5 '(description . string) 6 '(enabled . bool) 7 '(is-ule-based . bool) 8 '(access-type . i32)
        9 '(valid . bool)))

(define (breakpoint->hash bp)
  (hash 'id (hash-ref bp 'id #f)
        'ule (hash-ref bp 'ule "")
        'description (hash-ref bp 'description "")
        'enabled (hash-ref bp 'enabled #t)
        'valid (hash-ref bp 'valid #t)))

;; Set a breakpoint at `ule` as C-SPY resolves it: a symbol ("main"), a
;; file and line ("main.c:12" or "C:/path/main.c#12") or a plain
;; address. `access` is 'fetch (a code breakpoint, the default), 'read,
;; 'write or 'read-write (a watchpoint on a variable or address). The
;; backend answers an invalid breakpoint (valid #f) for a location it
;; cannot resolve.
(define (cspy-breakpoint-set backend ule #:access [access 'fetch])
  (define access-code (case access
                        [(fetch) 1] [(read) 2] [(write) 3] [(read-write) 4]
                        [else (raise-jig-error 'err-arg (format "unknown breakpoint access: ~a" access))]))
  (define bp
    (breakpoint->hash
     (cspy-call backend "breakpoints" "setBreakpointOnUle"
                (list (cons 1 (->text ule)) (cons 2 (i32 access-code)))
                #:result-type breakpoint-spec)))
  (unless (hash-ref bp 'valid #f)
    (raise-jig-error 'err-iar-target (format "setBreakpointOnUle: ~a is not a location in the image" ule)))
  bp)

(define (cspy-breakpoint-remove backend id)
  (cspy-call backend "breakpoints" "removeBreakpoint" (list (cons 1 (i32 id))) #:result-type 'bool))

(define (cspy-breakpoints backend)
  (map breakpoint->hash
       (cspy-call backend "breakpoints" "getBreakpoints" '() #:result-type (list 'list breakpoint-spec))))

;; ---- values, stack, memory ------------------------------------------------------

(define location-spec (hash 1 (cons 'zone (hash 1 '(id . i32))) 2 '(address . i64)))

(define expr-value-spec
  (hash 1 '(expression . string) 2 '(value . string) 3 '(type . string) 4 '(is-lvalue . bool)
        5 '(has-location . bool) 6 (cons 'location location-spec)
        7 '(sub-expr-count . i32) 8 '(basic-type . i32) 9 '(size . i32)))

(define current-base (tstruct (list (cons 1 (i32 0)))))        ; ContextType.CurrentBase
(define current-inspection (tstruct (list (cons 1 (i32 1)))))  ; ContextType.CurrentInspection

;; Evaluate `expression` in the current context, decimal format.
(define (cspy-eval backend expression #:inspection? [inspection? #f])
  (cspy-call backend "debugger" "evalExpression"
             (list (cons 1 (if inspection? current-inspection current-base))
                   (cons 2 expression)
                   (cons 3 (tlist 'i32 '()))
                   (cons 4 (i32 3))   ; kDec
                   (cons 5 #f))
             #:result-type expr-value-spec))

;; The local variables of the current frame, each with its value. A
;; local the backend cannot read (kept in a register, or without a
;; location yet at a function's first instruction) gets the reason.
(define (cspy-locals backend #:limit [limit 100])
  (define names
    (cspy-call backend "debugger.contextmanager" "getLocals" (list (cons 1 current-base))
               #:result-type (list 'list (hash 1 '(name . string)))))
  (for/list ([symbol (in-list (take names (min limit (length names))))]
             #:when (hash-ref symbol 'name #f))
    (define name (hash-ref symbol 'name))
    (with-handlers ([exn:fail:jig? (lambda (e) (hash 'name name 'value #f 'error (exn-message e) 'type ""))])
      (define value (cspy-eval backend name))
      (hash 'name name 'value (hash-ref value 'value "") 'type (hash-ref value 'type "") 'error #f))))

(define source-range-spec
  (hash 1 '(filename . string)
         2 (cons 'first (hash 1 '(filename . string) 2 '(line . i32) 3 '(col . i32)))
         3 (cons 'last (hash 1 '(filename . string) 2 '(line . i32) 3 '(col . i32)))
         4 '(text . string)))

(define context-info-spec
  (hash 1 (cons 'context (hash 1 '(type . i32) 2 '(level . i32) 3 '(core . i32) 4 '(task . i32)))
        2 (list 'list source-range-spec)
        3 (cons 'exec-location location-spec)
        4 '(function-name . string)))

;; The call stack of the current context, innermost frame first.
(define (cspy-stack backend #:depth [depth 32])
  (define frames
    (cspy-call backend "debugger.contextmanager" "getStack"
               (list (cons 1 current-base) (cons 2 (i32 0)) (cons 3 (i32 depth)))
               #:result-type (list 'list context-info-spec)))
  (for/list ([frame (in-list frames)])
    (define ranges (hash-ref frame 'source-ranges '()))
    (hash 'function (hash-ref frame 'function-name "")
          'file (if (pair? ranges) (hash-ref (car ranges) 'filename "") "")
          'line (if (pair? ranges) (hash-ref (hash-ref (car ranges) 'first (hash)) 'line 0) 0))))

(define (location-thrift address [zone 0])
  (tstruct (list (cons 1 (tstruct (list (cons 1 (i32 zone))))) (cons 2 (i64 address)))))

(define (parse-address address)
  (define (bad) (raise-jig-error 'err-arg (format "not an address: ~a" address)))
  (cond
    [(exact-integer? address) address]
    [(not (string? address)) (bad)]
    [else
     (define trimmed (string-trim address))
     (cond
       [(regexp-match? #rx"^(0x|0X)[0-9a-fA-F]+" trimmed)
        (or (string->number (substring trimmed 2) 16) (bad))]
       [(regexp-match? #rx"^[0-9]+$" trimmed)
        (or (string->number trimmed) (bad))]
       [else (bad)])]))

;; Read `count` bytes at `address` (an integer or a hex/decimal string).
(define (cspy-read-memory backend address count #:zone [zone 0])
  (cspy-call backend "debugger.memory" "readMemory"
             (list (cons 1 (location-thrift (parse-address address) zone))
                   (cons 2 (i32 1)) (cons 3 (i32 8)) (cons 4 (i32 count)))
             #:result-type 'bytes))

(define (cspy-write-memory backend address data #:zone [zone 0])
  (cspy-call backend "debugger.memory" "writeMemory"
             (list (cons 1 (location-thrift (parse-address address) zone))
                   (cons 2 (i32 1)) (cons 3 (i32 8))
                   (cons 4 (i32 (bytes-length data))) (cons 5 data))))

(define named-location-spec
  (hash 1 '(name . string) 2 '(name-alias . string) 4 '(readonly . bool) 5 '(writeonly . bool)
        6 (cons 'location location-spec) 7 (cons 'real-location location-spec)
        8 '(value-bit-size . i16) 9 '(full-bit-size . i16) 10 '(default-base . i16)
        11 '(uses-mask . bool) 13 '(description . string)))

;; The registers of `group` (the first group when it does not exist),
;; each with its raw value as hex, little-endian bytes as read.
(define (cspy-registers backend [group "CPU Registers (ABI)"])
  (define groups (cspy-call backend "debugger" "getRegisterGroups" '() #:result-type (list 'list string)))
  (cond
    [(null? groups) '()]
    [else
     (define selected (if (member group groups) group (car groups)))
     (define names (cspy-call backend "debugger" "getLocationNamesInGroup" (list (cons 1 selected))
                              #:result-type (list 'list string)))
     (for/list ([name (in-list names)])
       (define named (cspy-call backend "debugger" "getNamedLocation" (list (cons 1 name))
                                #:result-type named-location-spec))
       (define bits (hash-ref named 'full-bit-size 0))
       (define size (max 1 (quotient (+ (if (> bits 0) bits 32) 7) 8)))
       (define location (hash-ref named 'location #f))
       (define value
         (and location
              (with-handlers ([exn:fail:jig? (lambda (_) #f)])
                (cspy-call backend "debugger.memory" "readMemory"
                           (list (cons 1 (location-thrift (hash-ref location 'address 0)
                                                          (hash-ref (hash-ref location 'zone (hash)) 'id 0)))
                                 (cons 2 (i32 1)) (cons 3 (i32 8)) (cons 4 (i32 size)))
                           #:result-type 'bytes))))
       (hash 'name name
             'bits bits
             'value (and value (bytes->hex value))))]))

(define (bytes->hex bstr)
  (apply string-append
         (for/list ([byte (in-bytes bstr)])
           (define digits (number->string byte 16))
           (if (= (string-length digits) 1) (string-append "0" digits) digits))))

;; The text the program wrote since the last clear.
(define (cspy-terminal-output backend)
  (bytes->string/utf-8 (unbox (cspy-terminal backend)) #\?))

(define (cspy-terminal-clear backend)
  (set-box! (cspy-terminal backend) #""))

;; ---- a plan of steps --------------------------------------------------------------

;; Parse the steps text of iar_debug: semicolon separated commands,
;; each a verb and its arguments. The arguments of run, break and eval
;; are joined with spaces so an expression may contain them.
(define (parse-debug-steps text)
  (define commands
    (filter (lambda (line) (not (string=? line "")))
            (map string-trim (string-split text ";"))))
  (for/list ([command (in-list commands)])
    (define words (filter (lambda (word) (not (string=? word "")))
                          (string-split command)))
    (unless (pair? words) (raise-jig-error 'err-arg "an empty debug step"))
    (cons (string->symbol (car words)) (cdr words))))

(define (step-text step)
  (string-join (map (lambda (part) (if (symbol? part) (symbol->string part) part)) step) " "))

(define (step-number step default)
  (if (and (pair? (cdr step)) (string? (cadr step)))
      (or (string->number (cadr step)) default)
      default))

;; Run the steps in the open session and answer one entry per step:
;; ok? with its result, or ok? #f with the error text. A failed step
;; does not stop the steps after it; the session is still up.
(define (cspy-run-steps backend steps)
  (for/list ([step (in-list steps)])
    (define verb (car step))
    (define (perform)
      (cond
        [(eq? verb 'run) (cspy-run-to backend (string-join (cdr step) " "))]
        [(eq? verb 'go) (cspy-go backend #:timeout-s (step-number step 10))]
        [(eq? verb 'step) (cspy-step backend (if (pair? (cdr step)) (string->symbol (cadr step)) 'into))]
        [(eq? verb 'halt) (cspy-halt backend)]
        [(eq? verb 'reset) (cspy-reset backend)]
        [(eq? verb 'break) (cspy-breakpoint-set backend (string-join (cdr step) " "))]
        [(eq? verb 'remove) (cspy-breakpoint-remove backend (step-number step 0))]
        [(eq? verb 'breakpoints) (cspy-breakpoints backend)]
        [(eq? verb 'eval) (cspy-eval backend (string-join (cdr step) " "))]
        [(eq? verb 'locals) (cspy-locals backend)]
        [(eq? verb 'stack) (cspy-stack backend #:depth (step-number step 8))]
        [(eq? verb 'registers) (cspy-registers backend)]
        [(eq? verb 'memory) (cspy-read-memory backend (parse-address (cadr step)) (step-number (cdr step) 64))]
        [(eq? verb 'terminal) (cspy-terminal-output backend)]
        [(eq? verb 'clear-terminal) (cspy-terminal-clear backend)]
        [(eq? verb 'state) (cspy-session-info backend)]
        [else (raise-jig-error 'err-arg (format "unknown debug step: ~a" verb))]))
    (with-handlers ([exn:fail:jig? (lambda (e)
                                    (hash 'step (step-text step) 'ok? #f 'error (exn-message e)))])
      (hash 'step (step-text step) 'ok? #t 'result (perform)))))
