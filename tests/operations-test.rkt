#lang racket/base

;; Agent entry point contract: the operation table is the whole agent
;; surface. The command line and the MCP server are generated from it, so
;; this file checks the table, then the CLI and MCP adapters over it. No
;; probe or board is needed: the target operations are exercised on their
;; argument errors, which never reach the vendor tool.

(require json
         keel/error
         keel/operation
         mcp-stdio/operations
         rackunit
         racket/file
         racket/port
         racket/string
         "../shared/engine/board.rkt"
         "../shared/engine/ccs.rkt"
         "../shared/engine/history.rkt"
         "../shared/engine/serial.rkt"
         "../shared/engine/iar-cspy.rkt"
         "../shared/engine/iar.rkt"
         "../shared/engine/ops.rkt"
         "../shared/engine/process.rkt")

(define (ok-value name input)
  (define result (call-operation jig-operations name input))
  (unless (call-result-ok? result)
    (fail "~a failed: ~a" name (call-result-value result)))
  (call-result-value result))

(define (error-code name input)
  (define result (call-operation jig-operations name input))
  (check-false (call-result-ok? result) (format "~a unexpectedly succeeded" name))
  (app-error-code (call-result-value result)))

;; ---- table ------------------------------------------------------------------

(check-equal? (operation-table-names jig-operations)
              '("board_acquire" "board_add" "board_list" "board_note" "board_release" "board_remove"
                "ccs_breakpoint_remove" "ccs_breakpoint_set" "ccs_breakpoints" "ccs_breakpoints_clear"
                "ccs_build" "ccs_connect" "ccs_cores" "ccs_debug_launch" "ccs_disconnect"
                "ccs_evaluate" "ccs_flash" "ccs_load" "ccs_log_tail" "ccs_output" "ccs_pause"
                "ccs_read_memory" "ccs_reset" "ccs_restart" "ccs_resume" "ccs_sessions" "ccs_stack"
                "ccs_state" "ccs_status" "ccs_step" "ccs_terminate" "ccs_variables"
                "csolution_build" "csolution_status" "csolution_targets"
                "evidence_show"
                "history_list"
                "iar_build" "iar_debug" "iar_flash" "iar_read_memory" "iar_run" "iar_status"
                "jlink_flash" "jlink_read_memory" "jlink_status"
                "keil_build" "keil_flash" "keil_status" "keil_targets"
                "log_tail" "openocd_flash" "openocd_status" "pyocd_flash"
                "serial_ports" "serial_tail"
                "session_act" "session_close" "session_diff" "session_export" "session_focus" "session_list"
                "session_note" "session_open" "session_remove" "session_show" "session_sign" "tools_list"))

;; Every operation is described and declares its permission.
(for ([name (in-list (operation-table-names jig-operations))])
  (define operation (hash-ref (operation-table-operations jig-operations) name))
  (check-true (> (string-length (operation-description operation)) 20) name)
  (check-not-false (member (format "~a" (operation-permission operation)) '("read" "write" "sensitive")) name))

;; ---- operations on this computer (no hardware) ------------------------------

(define tools (ok-value "tools_list" (hash)))
(check-true (pair? tools))
(for ([tool (in-list tools)])
  (check-true (pair? (hash-ref tool "platforms")) (hash-ref tool "name")))
(check-true (for/or ([tool (in-list tools)]) (equal? (hash-ref tool "name") "ccs")))

;; ---- history: the run record and the logs it names -----------------------------

(define history-dir (make-temporary-directory "jig-history-~a"))
;; No operation of this file may touch the user's own run history.
(current-history-path (build-path history-dir "history.jsonl"))

;; A failed run is recorded with its verdict; a status call is not.
(parameterize ([current-iar-data-dir history-dir])
  (error-code "iar_build" (hash "project" "Z:/no/such/project.ewp")))
(ok-value "iar_status" (hash))
(define records (hash-ref (ok-value "history_list" (hash)) "records"))
(check-equal? (length records) 1)
(define record (car records))
(check-equal? (hash-ref record "op") "iar_build")
(check-equal? (hash-ref record "ok?") #f)
(check-equal? (length (hash-ref (ok-value "history_list" (hash "tool" "ccs")) "records")) 0)

;; The log a record names is read back by path, its last lines first.
(define log (build-path history-dir "run.log"))
(with-output-to-file log #:exists 'replace
  (lambda () (for ([i (in-range 5)]) (printf "line ~a~n" i))))
(define tail (ok-value "log_tail" (hash "path" (path->string log) "lines" 2)))
(check-equal? (hash-ref tail "lines") '("line 3" "line 4"))
(check-equal? (error-code "log_tail" (hash "path" "Z:/no/such/log.txt")) "err-path-missing")

(define status (ok-value "ccs_status" (hash)))
(for ([key (in-list '("headless-build" "flash" "service-running?"))])
  (check-true (hash-has-key? status key) key))

;; Target operations fail on their arguments before touching a tool:
;; a path that does not exist is reported, never passed to the vendor.
;; On a machine without CCS the missing tool is reported first; both
;; are stable answers; the call never reaches a vendor tool either way.
(define (argument-error? name input)
  (check-not-false (member (error-code name input) '("err-path-missing" "err-ccs-missing"))
              name))

(argument-error? "ccs_build" (hash "project" "Z:/no/such/project"))
(argument-error? "ccs_flash" (hash "ccxml" "Z:/no/such/target.ccxml" "image" "a.out"))
(check-equal? (error-code "ccs_debug_launch" (hash "workspace" "Z:/no/such/workspace"))
              "err-path-missing")
(check-equal? (error-code "ccs_build" (hash))
              "invalid-args")
(check-equal? (error-code "nope" (hash)) "unknown-operation")

;; IAR and Keil follow the same rule: a path that does not exist is
;; reported before any vendor tool runs (or the tool itself is missing).
(define (iar-or-keil-error? name input)
  (check-not-false (member (error-code name input)
                          '("err-path-missing" "err-iar-missing" "err-keil-missing"))
                   name))

(iar-or-keil-error? "iar_build" (hash "project" "Z:/no/such/project.ewp"))
(iar-or-keil-error? "iar_flash" (hash "project" "Z:/no/such/project.ewp"))
(iar-or-keil-error? "iar_debug" (hash "project" "Z:/no/such/project.ewp" "steps" "state"))
;; The steps text is split on semicolons; an expression keeps its words.
(check-equal? (parse-debug-steps "run main;  eval g_phase + 1 ;step over;memory 0x20000000 16")
              '((run "main") (eval "g_phase" "+" "1") (step "over") (memory "0x20000000" "16")))
(iar-or-keil-error? "keil_build" (hash "project" "Z:/no/such/project.uvprojx"))
(check-equal? (error-code "keil_targets" (hash "project" "Z:/no/such/project.uvprojx"))
              "err-path-missing")
(check-equal? (error-code "iar_build" (hash)) "invalid-args")
(check-not-false (member (hash-ref (ok-value "iar_status" (hash)) "headless-build") '(#t #f)))

;; ---- the serial line ---------------------------------------------------------

;; A capture file a terminal is writing: the first call reads what is there,
;; the second reads from the byte offset the first one returned, and a line
;; that stayed quiet is `unknown` rather than a failure. No hardware: the file
;; stands in for the UART, which is the shape a bench without a target has.
(define serial-dir (make-temporary-directory "jig-serial-~a"))
(define capture (build-path serial-dir "console.log"))
(display-to-file "boot 7.2 s\r\nregs ok\r\n" capture #:exists 'replace)

(define first-capture (ok-value "serial_tail" (hash "path" (path->string capture))))
(define first-size (file-size capture))
(check-equal? (length (hash-ref first-capture "lines")) 2)
(check-equal? (hash-ref (car (hash-ref first-capture "lines")) "text") "boot 7.2 s")
(check-equal? (hash-ref first-capture "bytes") first-size)
(check-equal? (hash-ref first-capture "next") first-size)
;; Every line carries the moment the file was last written, so a capture reads
;; on the timeline with a time of its own.
(check-true (string? (hash-ref (car (hash-ref first-capture "lines")) "at")))

;; The next call continues where the last one stopped.
(check-equal? (error-code "serial_tail" (hash "path" (path->string capture) "since" first-size))
              "err-serial-quiet")
(display-to-file "g_phase=3\r\n" capture #:exists 'append)
(define second-capture (ok-value "serial_tail" (hash "path" (path->string capture) "since" first-size)))
(check-equal? (map (lambda (l) (hash-ref l "text")) (hash-ref second-capture "lines"))
              '("g_phase=3"))
(check-equal? (hash-ref second-capture "since") first-size)
(check-equal? (hash-ref second-capture "next") (+ first-size 11))

;; Naming a capture that is not there, or asking for too much at once, is the
;; argument error it looks like.
(check-equal? (error-code "serial_tail" (hash "path" (path->string (build-path serial-dir "nope.log"))))
              "err-path-missing")
(check-equal? (error-code "serial_tail" (hash "port" "COM1" "path" (path->string capture)))
              "err-arg")

;; A live port is read by the platform's reader; the reader is the injection
;; point the tests replace, so no real port is opened here.
(define (fake-reader . command)
  (define text (string-join (map (lambda (x) (format "~a" x)) command) " "))
  (if (string-contains? text "GetPortNames")
      (hash 'exit 0 'stdout "COM7\r\n" 'stderr "" 'seconds 0.0 'timed-out? #f)
      (hash 'exit 0 'stdout "hello from the target\r\n" 'stderr "" 'seconds 0.0 'timed-out? #f)))

(parameterize ([current-run-process fake-reader] [current-port-list (lambda () '("COM7"))])
  (define ports (ok-value "serial_ports" (hash)))
  (check-equal? (hash-ref ports "ports") '("COM7"))
  (check-equal? (hash-ref ports "none") "")
  (define live (ok-value "serial_tail" (hash "port" "COM7" "seconds" 1)))
  (check-equal? (hash-ref (car (hash-ref live "lines")) "text") "hello from the target")
  ;; A port that is not on this computer is named as such, not tried.
  (check-equal? (error-code "serial_tail" (hash "port" "COM99"))
                "err-serial-no-port"))

;; Both platform readers build a command with every hole filled: a format
;; string that promises more arguments than it gets must fail here, on whichever
;; computer runs the tests, not on the bench of the other platform.
(for ([os (in-list '(windows unix))]
      #:when (find-executable-path (if (eq? os 'windows) "powershell.exe" "sh")))
  (define cmd (port-command "COM7" 115200 1 os))
  (check-true (and (list? cmd) (> (length cmd) 1)) (format "~a reader" os))
  (check-false (string-contains? (string-join (map (lambda (x) (format "~a" x)) cmd) " ") "~a")
               (format "~a reader leaves no hole" os)))

;; A board carries its own port, so reading the console of the board you are
;; working on does not mean typing the port again -- and a board with no port
;; says that instead of opening nothing and calling it quiet.
(define board-data (make-temporary-directory "jig-serial-board-~a"))
(parameterize ([current-data-dir board-data] [current-run-process fake-reader]
               [current-port-list (lambda () '("COM7"))])
  (define with-uart (board-add! (hash 'label "serial bench" 'serial "COM7")))
  (define cap (ok-value "serial_tail" (hash "board" (hash-ref with-uart 'id "id") "seconds" 1)))
  (check-equal? (hash-ref (car (hash-ref cap "lines")) "text") "hello from the target")
  (define without-uart (board-add! (hash 'label "no uart")))
  (check-equal? (error-code "serial_tail" (hash "board" (hash-ref without-uart 'id "id")))
                "err-arg")
  (check-equal? (error-code "serial_tail" (hash "board" "no-such-board"))
                "board-unknown"))

;; ---- CLI --------------------------------------------------------------------

(require keel/cli)

(define (cli . args)
  (define out (open-output-string))
  (define code (operations-cli jig-operations args
                               #:program "jig" #:version "test" #:out out))
  (cons code (with-input-from-string (get-output-string out) read-json)))

(define run (cli "tools_list"))
(check-equal? (car run) 0)
(check-true (pair? (cdr run)))

(define failed (cli "ccs_flash" "ccxml=Z:/no/such/target.ccxml" "image=a.out"))
(check-equal? (car failed) 1)
(check-not-false (member (hash-ref (hash-ref (cdr failed) 'error) 'code) (quote ("err-path-missing" "err-ccs-missing"))))

(define usage (cli "no-such-operation"))
(check-equal? (car usage) 2)
(check-equal? (hash-ref (hash-ref (cdr usage) 'error) 'code) "usage")

(define listing (cli "--help"))
(check-equal? (car listing) 0)
(check-equal? (hash-ref (cdr listing) 'program) "jig")
(check-equal? (length (hash-ref (cdr listing) 'operations)) 68)

;; ---- MCP: the real server over pipes ---------------------------------------

(define serve (dynamic-require 'mcp-stdio 'serve))
(define tools-for-mcp (tools-from-operations jig-operations))

(define-values (client->server-in client->server-out) (make-pipe))
(define-values (server->client-in server->client-out) (make-pipe))
(void (thread (lambda () (serve #:name "jig-test" #:version "0" #:tools tools-for-mcp
                                #:in client->server-in
                                #:out server->client-out))))

(define next-id (box 0))
(define (send! object)
  (write-json object client->server-out)
  (newline client->server-out)
  (flush-output client->server-out))
(define (reply)
  (unless (sync/timeout 30 server->client-in)
    (fail "no MCP reply within 30s"))
  (define message (with-handlers ([exn:fail? (lambda (_) #f)])
                    (string->jsexpr (read-line server->client-in))))
  (unless (hash? message) (fail "non-JSON MCP reply"))
  message)
(define (request method params)
  (define id (begin0 (unbox next-id) (set-box! next-id (add1 (unbox next-id)))))
  (send! (hasheq 'jsonrpc "2.0" 'id id 'method method 'params params))
  (define message (reply))
  (check-equal? (hash-ref message 'id) id)
  message)
(define (result-text message)
  (hash-ref (car (hash-ref (hash-ref message 'result) 'content)) 'text))

(define init (request "initialize" (hasheq 'protocolVersion "2024-11-05"
                                           'capabilities (hasheq)
                                           'clientInfo (hasheq 'name "test" 'version "0"))))
(check-equal? (hash-ref (hash-ref init 'result) 'protocolVersion) "2024-11-05")
(send! (hasheq 'jsonrpc "2.0" 'method "notifications/initialized" 'params (hasheq)))

(define listed (request "tools/list" (hasheq)))
(check-equal? (length (hash-ref (hash-ref listed 'result) 'tools)) 68)

;; The same answer the CLI gives: tools discovered on this computer.
(define via-mcp (string->jsexpr (result-text (request "tools/call"
                                                     (hasheq 'name "tools_list"
                                                             'arguments (hasheq))))))
(check-equal? (length via-mcp) (length tools))

;; Keel errors surface as MCP tool errors carrying the same code.
(define bad (request "tools/call" (hasheq 'name "ccs_flash"
                                         'arguments (hasheq 'ccxml "Z:/no/such/t.ccxml" 'image "a.out"))))
(check-true (hash-ref (hash-ref bad 'result) 'isError))
(define bad-body (string->jsexpr (result-text bad)))
(check-not-false (member (hash-ref bad-body 'code) (quote ("err-path-missing" "err-ccs-missing"))))
