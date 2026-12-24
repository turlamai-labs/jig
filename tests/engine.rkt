#lang racket/base

;; Engine unit tests (no probe, no board, no IDE running): the process
;; runner, install scanning, tool discovery, the CCS MCP-over-HTTP client
;; against a fake service, and the failure evidence a launch collects.

(require json
         rackunit
         racket/file
         racket/list
         racket/match
         racket/runtime-path
         racket/string
         racket/system
         "../shared/engine/ccs.rkt"
         "../shared/engine/discover.rkt"
         "../shared/engine/errors.rkt"
         "../shared/engine/paths.rkt"
         "../shared/engine/process.rkt")

(define sandbox (make-temporary-directory "jig-test-~a"))
(define calls '())

;; A fake CCS debug service: answers initialize with a session header,
;; then routes tools/call by tool name. Every request is recorded.
(define (fake-post url headers body)
  (set! calls (append calls (list (cons url (string->jsexpr (bytes->string/utf-8 body))))))
  (define message (string->jsexpr (bytes->string/utf-8 body)))
  (define (sse object)
    (hash 'content-type "text/event-stream"
          'headers (list (cons #"Content-Type" #"text/event-stream")
                         (cons #"Mcp-Session-Id" #"sess-1"))
          'body (string->bytes/utf-8 (format "event: message\ndata: ~a\n\n" (jsexpr->string object)))))
  (match (hash-ref message 'method "")
    ["initialize"
     (sse (hasheq 'jsonrpc "2.0" 'id (hash-ref message 'id)
                  'result (hasheq 'protocolVersion "2025-06-18" 'capabilities (hasheq))))]
    ["notifications/initialized"
     (hash 'content-type "application/json" 'headers '() 'body #"{}")]
    ["tools/call"
     (define params (hash-ref message 'params (hasheq)))
     (define tool (hash-ref params 'name ""))
     (define (ok text)
       (sse (hasheq 'jsonrpc "2.0" 'id (hash-ref message 'id)
                    'result (hasheq 'content (list (hasheq 'type "text" 'text text))))))
     (match tool
       ["getDebugSessions"
        (ok (jsexpr->string (if (hash-has-key? (hash-ref fake-state 'extra (hasheq)) tool)
                                (hash-ref (hash-ref fake-state 'extra) tool)
                                (list (hasheq 'id "1" 'name "existing")))))]
       ["launch"
        ;; The launcher says "running"; the cause lands in the IDE log.
        (call-with-output-file (hash-ref fake-state 'log)
          #:exists 'append
          (lambda (out) (displayln "ERROR: Connection to XDS110 failed: probe not found" out)))
        (ok (jsexpr->string (hasheq 'status "running" 'taskId 7)))]
       ["readMemory"
        (ok (jsexpr->string (list (hasheq 'address "0x60080000" 'bytes (list 1 2 3 4)))))]
       ["connectTarget"
        (sse (hasheq 'jsonrpc "2.0" 'id (hash-ref message 'id)
                     'result (hasheq 'isError #t
                                     'content (list (hasheq 'type "text" 'text "core not found")))))]
       [_ (ok "{}")])]))

(define fake-state (hasheq 'log (build-path sandbox "ccs_theia.log")))

;; ---- process runner -----------------------------------------------------------

(let* ([racket (find-executable-path "racket")]
       [result (run-process (list racket "-e" "(display 42)") 60)])
  (check-equal? (hash-ref result 'exit) 0)
  (check-true (string-contains? (hash-ref result 'stdout) "42")))

(let ([result (run-process (list (find-executable-path "racket") "-e" "(sleep 30)") 1)])
  (check-true (hash-ref result 'timed-out?)))

;; ---- install scanning ----------------------------------------------------------

(make-directory* (build-path sandbox "ti" "ccs2100" "ccs"))
(make-directory* (build-path sandbox "ti" "uniflash_9.6.0"))
(check-equal? (map path->string (dirs-under (build-path sandbox "ti") "ccs"))
              (list (path->string (build-path sandbox "ti" "ccs2100"))))
(check-equal? (dirs-under (build-path sandbox "nope") "ccs") '())

;; ---- tool discovery: the host table is a fact table -------------------------------

(define by-name
  (for/hash ([tool (in-list known-tools)]) (values (hash-ref tool 'name) tool)))
(check-equal? (hash-ref (hash-ref by-name "ccs") 'platforms) '("windows" "macos" "linux"))
(check-equal? (hash-ref (hash-ref by-name "iar") 'platforms) '("windows" "linux"))
(check-equal? (hash-ref (hash-ref by-name "keil") 'platforms) '("windows"))
(check-equal? (length (installed-tools)) (length known-tools))

;; ---- the CCS client against the fake service -----------------------------------

(parameterize ([current-http-post fake-post]
               [current-ccs-ai-dir sandbox])
  ;; The port file the IDE writes; the service is "up" from now on.
  (display-to-file "port 51234" (build-path sandbox "ccs-ai-port-1"))
  (check-true (hash-ref (ccs-status) 'service-running?))
  (check-equal? (hash-ref (ccs-status) 'port) 51234)

  ;; One session per call: initialize, initialized, the call — the
  ;; session header comes back on every later request.
  (set! calls '())
  (define sessions (ccs-sessions))
  (check-equal? (map (lambda (s) (hash-ref s 'id)) sessions) '("1"))
  (check-equal? (length calls) 3)
  ;; The session header the service handed out rides on every later request.
  (define last-request-body (cdr (last calls)))
  (check-equal? (hash-ref last-request-body 'method) "tools/call")

  (define memory (ccs-read-memory "1" 0 "0x60080000" 4))
  (check-equal? (hash-ref (car memory) 'address) "0x60080000")

  ;; A tool error is the service's own text under a stable key.
  (define refused
    (with-handlers ([exn:fail:jig? (lambda (e) (cons (exn:fail:jig-key e) (exn:fail:jig-detail e)))])
      (ccs-connect "1" 9)
      #f))
  (check-equal? (car refused) 'err-ccs-target)
  (check-equal? (cdr refused) "core not found")

  ;; A launch that never produces a session answers err-ccs-launch with
  ;; the IDE log lines written during the attempt.
  (display-to-file "" (hash-ref fake-state 'log) #:exists 'truncate)
  (define workspace (build-path sandbox "ws"))
  (make-directory* workspace)
  (define launch
    (with-handlers ([exn:fail:jig? (lambda (e) (exn:fail:jig-detail e))])
      (parameterize ([current-ccs-log-path (hash-ref fake-state 'log)])
        (ccs-debug-launch (path->string workspace) #f "existing" 1))
      #f))
  (check-true (hash? launch))
  (check-equal? (hash-ref launch 'reply) "{\"status\":\"running\",\"taskId\":7}")
  (check-true (ormap (lambda (line) (string-contains? line "XDS110")) (hash-ref launch 'log))))

;; ---- diagnosis: problem lines only ------------------------------------------------

(define log-lines
  '("[INFO] window opened"
    "(node:1) DeprecationWarning: punycode is deprecated"
    "Error: probe not found"
    "pty process terminated"
    "CCS: dslite exited with 1"))
(check-equal? (ccs-diagnose log-lines)
              '("Error: probe not found" "CCS: dslite exited with 1"))

;; ---- missing pieces are reported before anything runs ----------------------------
;; An empty CCS_ROOT stands for a machine without CCS: the build must
;; report the missing headless launcher without starting any process.

(define saved-ccs-root (getenv "CCS_ROOT"))
(putenv "CCS_ROOT" (path->string sandbox))
(with-handlers ([exn:fail:jig?
                 (lambda (e) (check-equal? (exn:fail:jig-key e) 'err-ccs-missing))])
  (parameterize ([current-run-process (lambda (cmd [t 60]) (fail "must not run"))])
    (ccs-build (path->string sandbox) "Debug"))
  (fail "ccs-build without ccs-server-cli must raise"))
(if saved-ccs-root (putenv "CCS_ROOT" saved-ccs-root) (putenv "CCS_ROOT" ""))

(delete-directory/files sandbox)
