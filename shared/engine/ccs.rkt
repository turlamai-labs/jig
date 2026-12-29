#lang racket/base
;; CCS (Code Composer Studio) adapter. Two ways into the tool:
;;
;;   * the headless launchers every CCS install ships (ccs-server-cli for
;;     builds, dslite for flash loading) — no IDE needed;
;;   * the local MCP-over-HTTP service the running IDE exposes for AI
;;     assistants (debug sessions, cores, memory) — the same service the
;;     IDE's own panel and Claude Code use.
;;
;; The second path has a failure mode that shaped this module: when the
;; debug engine dies on start, the service does not report it; it only
;; answers "still running" until its own 240 s limit expires. So every
;; debug operation marks the IDE log first and, on failure, answers with
;; the log lines written since that mark — the cause, not a timeout.

(require json
         net/http-client
         racket/file
         racket/format
         racket/list
         racket/match
         racket/path
         racket/port
         racket/string
         "../i18n/en.rkt"
         "errors.rkt"
         "paths.rkt"
         "process.rkt")

(provide ccs-root
         ccs-server-cli
         ccs-dslite
         ccs-status
         ccs-log-path
         ccs-log-mark
         ccs-log-since
         ccs-diagnose
         uri-style-path
         ccs-call
         ccs-debug-call
         ccs-build
         ccs-flash
         ccs-debug-launch
         ccs-sessions
         ccs-cores
         ccs-connect
         ccs-target-state
         ccs-read-memory
         ccs-disconnect
         ccs-terminate
         ccs-resume
         ccs-pause
         ccs-step
         ccs-restart
         ccs-reset
         ccs-load-program
         ccs-wait-halted
         ccs-breakpoint-set
         ccs-breakpoint-remove
         ccs-breakpoints
         ccs-breakpoints-clear
         ccs-evaluate
         ccs-stack
         ccs-variables
         ccs-output
         ccs-debug-output
         ccs-cpu-name
         current-http-post
         current-ccs-ai-dir
         current-ccs-log-path
         current-data-dir)

;; ---- injection points (tests substitute these) -----------------------------

;; (url headers body-bytes) -> (hash content-type body-bytes)
;; (url headers body-bytes) -> (hash content-type body-bytes headers)
;; Racket 9's http-sendrecv takes the host, the path and the port as a
;; keyword, and headers as one "Name: value" byte string per line.
(define (http-post url headers body)
  (define parts (url-parts url))
  (define-values (status response-headers in)
    (http-sendrecv (string->bytes/utf-8 (hash-ref parts 'host))
                   (string->bytes/utf-8 (hash-ref parts 'path))
                   #:port (hash-ref parts 'port)
                   #:method #"POST"
                   #:headers (for/list ([h (in-list headers)])
                               (string->bytes/utf-8 (format "~a: ~a" (car h) (cdr h))))
                   #:data body
                   #:content-decode '()))
  (define body-bytes (port->bytes in))
  ;; Each answer header is one "Name: value" line; pairs keep the rest of
  ;; the client unchanged.
  (define header-pairs
    (for/list ([line (in-list response-headers)])
      (define text (bytes->string/utf-8 line))
      (define m (regexp-match #px"^([^:]+):\\s*(.*)$" text))
      (if m (cons (string-trim (cadr m)) (caddr m)) (cons text ""))))
  (define content-type
    (or (for/first ([h (in-list header-pairs)]
                    #:when (string-ci=? (car h) "Content-Type"))
          (cdr h))
        "application/json"))
  (hash 'content-type content-type 'body body-bytes 'headers header-pairs))

(define current-http-post (make-parameter http-post))

;; Where jig keeps its own files (build logs, workspace keys).
(define current-data-dir
  (make-parameter (build-path (find-system-path 'cache-dir) "jig")))

;; ---- install locations -----------------------------------------------------

;; CCS root (…/ccs): $CCS_ROOT, else the newest ccs*/ccs under the vendor's
;; install bases (C:\ti, /opt/ti, /Applications/ti).
(define ccs-install-bases '("C:/ti" "/opt/ti" "/Applications/ti"))

(define (ccs-root)
  (define from-env (getenv "CCS_ROOT"))
  (or (and from-env (directory-exists? from-env) (string->path from-env))
      (for*/first ([base (in-list ccs-install-bases)]
                   [install (in-list (dirs-under base "ccs"))]
                   #:when (directory-exists? (build-path install "ccs")))
        (build-path install "ccs"))))

(define (ccs-server-cli)
  (and (ccs-root)
       (first-existing (list (build-path (ccs-root) "eclipse" "ccs-server-cli.bat")
                             (build-path (ccs-root) "eclipse" "ccs-server-cli")))))

;; The standalone flash loader ships with UniFlash (dslite.bat) and inside
;; CCS (DSLite.exe); UniFlash's is preferred when both exist.
(define (ccs-dslite)
  (or (for*/first ([base (in-list ccs-install-bases)]
                   [uniflash (in-list (dirs-under base "uniflash"))]
                   [candidate (in-list (list (build-path uniflash "dslite.bat")
                                             (build-path uniflash "dslite")))]
                   #:when (file-exists? candidate))
        candidate)
      (and (ccs-root)
           (first-existing (list (build-path (ccs-root) "ccs_base" "DebugServer" "bin" "DSLite.exe"))))))

;; ---- the running IDE's service ---------------------------------------------

;; Where the IDE writes its port files; tests point this at a temp
;; directory instead of the real IDE's.
(define current-ccs-ai-dir
  (make-parameter #f))

(define (ccs-ai-dir)
  (or (current-ccs-ai-dir)
      (build-path (or (getenv "TEMP") (find-system-path 'temp-dir)) "ccs-ai")))

;; The IDE writes one port file per running instance: ccs-ai-port-<id>,
;; holding the loopback port of its service.
(define (ccs-port-file)
  (define files
    (with-handlers ([exn:fail:filesystem? (lambda (_) '())])
      (for/list ([entry (in-list (directory-list (ccs-ai-dir)))]
                 #:when (string-prefix? (path->string entry) "ccs-ai-port-"))
        (build-path (ccs-ai-dir) entry))))
  (newest-by-mtime files))

;; The port file is JSON: each server (debug, project, serial, ...) names
;; its own port, and the base directory path in the same file holds a
;; version number — so the debug server's entry is what is read, never the
;; first number in the file.
(define (ccs-port)
  (and (ccs-port-file)
       (let* ([text (string-trim (file->string (ccs-port-file)))]
              [m (or (regexp-match #px"\"debug\"\\s*:\\s*\\{[^}]*\"port\"\\s*:\\s*(\\d+)" text)
                     (regexp-match #px"\"port\"\\s*:\\s*(\\d+)" text)
                     (regexp-match #px"(?i:port)\\D+(\\d+)" text)
                     (regexp-match #px"^\\s*(\\d+)\\s*$" text))])
         (and m (string->number (cadr m))))))

;; The IDE log: the newest ccs_theia.log across CCS versions/profiles,
;; unless a test points at a specific file.
(define current-ccs-log-path (make-parameter #f))

(define (ccs-log-path)
  (or (current-ccs-log-path)
      (real-ccs-log-path)))

(define (real-ccs-log-path)
  (define base (build-path (or (getenv "LOCALAPPDATA") (find-system-path 'temp-dir)) "Texas Instruments" "CCS"))
  (define files
    (with-handlers ([exn:fail:filesystem? (lambda (_) '())])
      (for*/list ([version (in-list (directory-list base))]
                  [profile (in-list (with-handlers ([exn:fail:filesystem? (lambda (_) '())])
                                      (directory-list (build-path base version))))]
                  [candidate (in-list (list (build-path base version profile "theia" "ccs_theia.log")))]
                  #:when (file-exists? candidate))
        candidate)))
  (newest-by-mtime files))

;; Number of lines the log has right now; `ccs-log-since` returns what was
;; appended after that mark.
(define (ccs-log-mark)
  (define path (ccs-log-path))
  (and path (length (file->lines path))))

(define (ccs-log-since mark)
  (define path (ccs-log-path))
  (if (and path mark)
      (let ([lines (file->lines path)])
        (if (> (length lines) mark) (drop lines mark) '()))
      '()))

;; The lines that explain a failure. IDE logs carry permanent noise
;; (deprecation warnings, terminal start-up) that says nothing about the
;; operation, so only lines that state a problem are kept.
(define noise #px"(?i:deprecat|punycode|DEP0|react|pty process|terminal|Electron Security)")
(define problem #px"(?i:error|fail|cannot|not found|refused|exit|crash|dsLite)")

(define (ccs-diagnose lines [limit 12])
  (define hits
    (for/list ([line (in-list lines)]
               #:when (and (regexp-match? problem line) (not (regexp-match? noise line))))
      (string-trim (if (> (string-length line) 300) (string-append (substring line 0 300) "…") line))))
  (if (null? hits) '() (take-right hits (min limit (length hits)))))

;; Status of the IDE service: what is installed, whether the service is up
;; and on which port, and where the log is.
(define (ccs-status)
  (define port (ccs-port))
  (hash 'root (and (ccs-root) (path->string (ccs-root)))
        'headless-build (and (ccs-server-cli) (file-exists? (ccs-server-cli)))
        'flash (and (ccs-dslite) (file-exists? (ccs-dslite)))
        'service-running? (and port #t)
        'port port
        'port-file (and (ccs-port-file) (path->string (ccs-port-file)))
        'log (let ([p (ccs-log-path)]) (and p (path->string p)))))

;; ---- MCP over HTTP ---------------------------------------------------------

;; JSON-RPC bodies are built with string keys (the tool argument names the
;; service documents); the JSON encoder wants symbol keys.
(define (symbol-keyed v)
  (cond
    [(hash? v) (for/hasheq ([(k x) (in-hash v)]) (values (if (symbol? k) k (string->symbol k))
                                                         (symbol-keyed x)))]
    [(list? v) (map symbol-keyed v)]
    [else v]))

(define (rpc-json object)
  (jsexpr->string (symbol-keyed object)))

(define (url-parts url)
  (match-let ([(list _ host port path) (regexp-match #px"^http://([^:/]+):(\\d+)(/.*)$" url)])
    (hash 'host host 'port (string->number port) 'path path)))

;; The service answers either plain JSON or an SSE stream whose last data
;; line is the JSON-RPC message.
(define (parse-rpc content-type body)
  (define text (bytes->string/utf-8 body))
  (define payloads
    (if (or (string-contains? content-type "event-stream") (string-prefix? (string-trim text) "data:"))
        (for/list ([line (in-list (string-split text "\n"))]
                   #:when (string-prefix? (string-trim line) "data:"))
          (string->jsexpr (string-trim (substring line 5))))
        (list (with-handlers ([exn:fail? (lambda (_) (hasheq 'raw text))]) (string->jsexpr text)))))
  (last payloads))

(define (header-of headers name)
  (and headers
       (for/first ([h (in-list headers)]
                   #:when (and (pair? h)
                               (string-ci=? (if (bytes? (car h)) (bytes->string/utf-8 (car h)) (car h))
                                            name)))
         (if (bytes? (cdr h)) (bytes->string/utf-8 (cdr h)) (cdr h)))))

;; One session with one server: initialize, then one call. Sessions are
;; cheap at this call rate and the port changes whenever the IDE restarts.
(define (ccs-call server method params [timeout-s 290])
  (define port (ccs-port))
  (unless port
    (raise-jig-error 'err-ccs-service (hash "hint" (hash-ref strings 'err-ccs-service-hint))))
  (define url (format "http://127.0.0.1:~a/mcp/~a" port server))
  (define (post headers object)
    (define reply (let ()
      (define worker-custodian (make-custodian))
      (define outcome-box (box #f))
      (define worker
        (parameterize ([current-custodian worker-custodian])
          (thread (lambda ()
                     (with-handlers ([exn:fail? (lambda (e) (set-box! outcome-box (list 'error (exn-message e))))])
                       (set-box! outcome-box (list 'ok ((current-http-post) url headers
                                               (string->bytes/utf-8 (rpc-json object))))))))))
      (sync/timeout timeout-s worker)
      (custodian-shutdown-all worker-custodian)
      (or (unbox outcome-box) (cons 'timeout "timeout"))))
    (match reply
      [(list 'ok response)
       (values (parse-rpc (hash-ref response 'content-type) (hash-ref response 'body))
               (hash-ref response 'headers))]
      [(list 'error message) (raise-jig-error 'err-ccs-service message)]
      [(list _ _) (raise-jig-error 'err-ccs-timeout (format "~a ~a" server method))]))
  ;; The Streamable HTTP transport insists on both headers on every request.
  (define accept '("Content-Type" . "application/json"))
  (define json+sse '("Accept" . "application/json, text/event-stream"))
  (define-values (init-response init-headers)
    (with-handlers ([exn:fail:jig? (lambda (e)
                                     ;; The cause travels with the hint: a refused
                                     ;; port and a rejected handshake read the same
                                     ;; from the outside, and need different fixes.
                                     (raise-jig-error 'err-ccs-service
                                                      (hash "hint" (hash-ref strings 'err-ccs-service-hint)
                                                            "cause" (format "~a" (exn:fail:jig-detail e)))))])
      (post (list accept json+sse)
            (hasheq 'jsonrpc "2.0" 'id 1 'method "initialize"
                    'params (hasheq 'protocolVersion "2025-06-18" 'capabilities (hasheq)
                                    'clientInfo (hasheq 'name "jig" 'version "0"))))))
  (define session (header-of init-headers "Mcp-Session-Id"))
  (define base-headers
    (append (list accept json+sse '("MCP-Protocol-Version" . "2025-06-18"))
            (if session (list (cons "Mcp-Session-Id" session)) '())))
  (post base-headers (hasheq 'jsonrpc "2.0" 'method "notifications/initialized" 'params (hasheq)))
  (define-values (message _headers)
    (post base-headers (hasheq 'jsonrpc "2.0" 'id 2 'method method 'params params)))
  message)

;; Call one tool of the debug server. Answers (ok? text value): the text
;; as sent and its JSON value when the text is JSON.
(define (ccs-debug-call tool arguments [timeout-s 290])
  (define message (ccs-call "debug" "tools/call" (hasheq 'name tool 'arguments arguments) timeout-s))
  (define result (and (hash? message) (hash-ref message 'result #f)))
  (define text
    (cond
      [(not (hash? result)) (format "~a" (hash-ref message 'error (hash-ref message 'result 'unknown)))]
      [(and (list? (hash-ref result 'content #f)) (pair? (hash-ref result 'content)))
       (hash-ref (car (hash-ref result 'content)) 'text "")]
      [else (format "~a" result)]))
  (define value (with-handlers ([exn:fail? (lambda (_) #f)]) (string->jsexpr text)))
  (hash 'ok? (not (and (hash? result) (hash-ref result 'isError #f)))
        'text text
        'value value))

;; ---- headless: build and flash ---------------------------------------------

;; Managed build of a project directory through TI's headless launcher
;; (the build the IDE performs: makefiles regenerated from .cproject and
;; the current source list). The full output is kept as a log file.
(define (ccs-build project-dir configuration [timeout-s 1800])
  (define cli (ccs-server-cli))
  (unless (and cli (file-exists? cli)) (raise-jig-error 'err-ccs-missing "ccs-server-cli"))
  (define project (path->string (path->complete-path project-dir)))
  (unless (directory-exists? project) (raise-jig-error 'err-path-missing project))
  (define log-dir (build-path (current-data-dir) "logs"))
  (make-directory* log-dir)
  (define log-path (build-path log-dir (format "ccs-build-~a.log" (current-seconds))))
  (define result
    ((current-run-process)
     (list (path->string cli)
           "-data" (path->string (build-path (current-data-dir) "ccs-workspace"))
           "-application" "com.ti.ccs.apps.buildProject"
           "-ccs.locations" project
           "-ccs.autoImport"
           "-ccs.configuration" configuration
           "-ccs.listProblems")
     timeout-s))
  (define output (string-append (hash-ref result 'stdout) (hash-ref result 'stderr)))
  (with-output-to-file log-path #:exists 'truncate/replace (lambda () (display output)))
  (define problems (for/list ([line (in-list (string-split output "\n"))]
                              #:when (regexp-match? #px"(?im:(?:error|warning) in file|error #\\d+)" line))
                     (string-trim line)))
  (define ok? (and (zero? (hash-ref result 'exit 1)) (not (hash-ref result 'timed-out? #f))
                   (not (for/or ([line (in-list problems)]) (regexp-match? #px"(?i:error)" line)))))
  (hash 'ok? ok?
        'exit (hash-ref result 'exit)
        'seconds (hash-ref result 'seconds)
        'project project
        'configuration configuration
        'problems problems
        'log (path->string log-path)))

;; Load an image with the standalone debug engine (no IDE needed).
(define (ccs-flash ccxml image [timeout-s 300])
  (define dslite (ccs-dslite))
  (unless (and dslite (file-exists? dslite)) (raise-jig-error 'err-ccs-missing "dslite"))
  (unless (file-exists? ccxml) (raise-jig-error 'err-path-missing ccxml))
  (unless (file-exists? image) (raise-jig-error 'err-path-missing image))
  (define result
    ((current-run-process)
     (list (path->string dslite) "--mode" "flash" "-ccxml" (path->string (path->complete-path ccxml))
           "-f" (path->string (path->complete-path image)))
     timeout-s))
  (define output (string-append (hash-ref result 'stdout) (hash-ref result 'stderr)))
  (define ok? (and (zero? (hash-ref result 'exit 1)) (not (hash-ref result 'timed-out? #f))
                   (not (regexp-match? #px"(?im:.*\\bERROR\\b)" output))))
  (hash 'ok? ok?
        'exit (hash-ref result 'exit)
        'seconds (hash-ref result 'seconds)
        'output (string-trim (if (> (string-length output) 4000) (substring output 0 4000) output))))

;; ---- debug sessions through the running IDE --------------------------------

;; Start a debug session. Two ways:
;;   * `ccxml` (a target configuration file): jig writes a launch entry
;;     named "jig-attach" into the workspace's .theia/launch.json (keeping
;;     the entries already there) and launches it — the IDE does not take a
;;     bare file path through the launch tool;
;;   * `configuration-name`: an entry the workspace already has.
;; Success is a new debug session appearing, not the launcher's own reply.
(define (ccs-debug-launch workspace
                         [ccxml #f]
                         [configuration-name #f]
                         [timeout-s 260])
  (unless (directory-exists? workspace) (raise-jig-error 'err-path-missing workspace))
  (define name
    (cond
      [ccxml
       (begin
         (unless (file-exists? ccxml) (raise-jig-error 'err-path-missing ccxml))
         (write-attach-configuration! workspace (uri-style-path ccxml))
         "jig-attach")]
      [(and configuration-name (non-empty-string? configuration-name)) configuration-name]
      [else (raise-jig-error 'err-arg "ccxml or configuration-name")]))
  (define before (length (ccs-sessions)))
  (define mark (ccs-log-mark))
  (define reply (ccs-debug-call "launch"
                                (hash "configurationName" name
                                      "workspaceFolderPath" (path->string (path->complete-path workspace)))
                                (+ timeout-s 40)))
  (define deadline (+ (current-seconds) timeout-s))
  (let loop ()
    (define sessions (ccs-sessions))
    (cond
      [(> (length sessions) before)
       (hash 'ok? #t 'session-id (hash-ref (last sessions) 'id) 'sessions sessions 'reply reply)]
      [(< (current-seconds) deadline) (sleep 1) (loop)]
      [else
       (raise-jig-error 'err-ccs-launch
                        (hash 'reply (hash-ref reply 'text)
                              'log (ccs-diagnose (ccs-log-since mark))))])))

;; The IDE spells Windows paths as /c:/dir/file in its configuration files
;; and reads them back itself; a plain C:\dir\file loses its escapes.
(define (uri-style-path p)
  (define s (string-replace (path->string (path->complete-path p)) "\\" "/"))
  (define m (regexp-match #px"^([A-Za-z]):(.*)" s))
  (if m
      (string-append "/" (string-downcase (cadr m)) ":" (caddr m))
      s))

(define (write-attach-configuration! workspace target)
  (define dir (build-path workspace ".theia"))
  (define path (build-path dir "launch.json"))
  (make-directory* dir)
  (define doc
    (with-handlers ([exn:fail? (lambda (_) (hasheq))])
      (if (file-exists? path) (with-input-from-file path read-json) (hasheq))))
  (define existing (if (hash-has-key? doc 'configurations) (hash-ref doc 'configurations) '()))
  (define kept (filter (lambda (c) (not (equal? (hash-ref c 'name #f) "jig-attach"))) existing))
  (define next (hash-set doc 'configurations
                         (append kept
                                 (list (hasheq 'name "jig-attach" 'type "ccs-debug" 'request "launch"
                                               'targetConfig target)))))
  (with-output-to-file path #:exists 'truncate/replace
    (lambda () (write-json next) (newline))))

(define (session-argument session-id)
  (unless session-id (raise-jig-error 'err-ccs-session))
  (hash "sessionId" session-id))

;; Debug sessions as plain data: id, name, whether a target is attached.
(define (ccs-sessions)
  (define reply (ccs-debug-call "getDebugSessions" (hash)))
  (define value (hash-ref reply 'value))
  (unless (list? value)
    (raise-jig-error 'err-ccs-session (hash-ref reply 'text)))
  (for/list ([s (in-list value)] #:when (hash? s))
    (hash 'id (hash-ref s 'id) 'name (hash-ref s 'name))))

(define (ccs-cores session-id)
  (define reply (ccs-debug-call "listCores" (session-argument session-id)))
  (unless (hash-ref reply 'ok?) (raise-jig-error 'err-ccs-session (hash-ref reply 'text)))
  (hash-ref reply 'value))

(define (require-session-result reply)
  (unless (hash-ref reply 'ok?) (raise-jig-error 'err-ccs-target (hash-ref reply 'text)))
  (hash-ref reply 'value))

(define (ccs-connect session-id core-id)
  (require-session-result (ccs-debug-call "connectTarget"
                                          (hash "sessionId" session-id "coreId" core-id))))

(define (ccs-target-state session-id)
  (require-session-result (ccs-debug-call "getTargetState" (target-arguments session-id #f))))

(define (ccs-read-memory session-id core-id address bytes)
  (require-session-result (ccs-debug-call "readMemory"
                                           (hash "sessionId" session-id "coreId" core-id
                                                 "location" address "numberOfBytes" bytes))))

(define (ccs-disconnect session-id core-id)
  (require-session-result (ccs-debug-call "disconnectTarget"
                                          (hash "sessionId" session-id "coreId" core-id))))

(define (ccs-terminate session-id)
  (require-session-result (ccs-debug-call "terminate" (session-argument session-id))))

;; ---- run control, breakpoints, inspection ---------------------------------

;; Arguments of a core in a session; the IDE runs one session, so both
;; may be left out and the server uses the active ones.
(define (target-arguments session-id core-id)
  (define arguments (make-hash (if session-id (list (cons "sessionId" session-id)) '())))
  (when core-id (hash-set! arguments "coreId" core-id))
  arguments)

;; Run control. The server answers when the command is accepted, not
;; when the target halts again; ccs-wait-halted does that.
(define (ccs-resume session-id)
  (require-session-result (ccs-debug-call "continue" (target-arguments session-id #f))))
(define (ccs-pause session-id)
  (require-session-result (ccs-debug-call "pause" (target-arguments session-id #f))))
(define (ccs-step session-id kind)
  (define tool (case kind [(over) "stepOver"] [(into) "stepIn"] [(out) "stepOut"]
                  [else (raise-jig-error 'err-arg (format "unknown step: ~a" kind))]))
  (require-session-result (ccs-debug-call tool (target-arguments session-id #f))))
(define (ccs-restart session-id)
  (require-session-result (ccs-debug-call "restart" (target-arguments session-id #f))))
(define (ccs-reset session-id)
  (require-session-result (ccs-debug-call "reset" (target-arguments session-id #f))))

;; Load a program into the connected core; the IDE runs to main. The
;; server answers with the plain word "Success", so the answer is
;; whether the call succeeded.
(define (ccs-load-program program [session-id #f] [core-id #f])
  (unless (file-exists? program) (raise-jig-error 'err-path-missing program))
  (define arguments (target-arguments session-id core-id))
  (hash-set! arguments "programUri" (uri-style-path (path->complete-path program)))
  (define reply (ccs-debug-call "loadProgram" arguments))
  (unless (hash-ref reply 'ok?) (raise-jig-error 'err-ccs-target (hash-ref reply 'text)))
  (or (hash-ref reply 'value) 'loaded))

;; Wait until the target is no longer running (a step, a resume up to a
;; breakpoint, or a pause) or the time limit passes; answers the state.
;; The server reports "Halted" for a moment after accepting a resume,
;; so a halt only counts once the target has been seen running, or
;; after a short grace period for a target that halts immediately.
(define (ccs-wait-halted [session-id #f] [timeout-s 10.0])
  (define now (current-inexact-milliseconds))
  (define deadline (+ now (* 1000 timeout-s)))
  (define grace (+ now 2000))
  (define seen-running #f)
  (define (running? state)
    (and (hash? state) (string-ci=? (format "~a" (hash-ref state 'state "")) "RUNNING")))
  (let loop ()
    (define state (ccs-target-state session-id))
    (cond
      [(running? state) (set! seen-running #t) (sleep 0.1) (loop)]
      [(or seen-running (> (current-inexact-milliseconds) grace) (> (current-inexact-milliseconds) deadline)) state]
      [else (sleep 0.1) (loop)])))

;; Breakpoints. A source breakpoint takes the full path of the file and
;; the line; the server answers the breakpoint with its id. Every call
;; names its session when one is given, the active one otherwise. The
;; source path goes in the IDE's /c:/... spelling, the one the stack
;; frames carry, so the IDE resolves the file.
(define (ccs-breakpoint-set source line [session-id #f])
  (unless (file-exists? source) (raise-jig-error 'err-path-missing source))
  (define arguments (target-arguments session-id #f))
  (hash-set! arguments "sourcePath" (uri-style-path source))
  (hash-set! arguments "line" line)
  (require-session-result (ccs-debug-call "setSourceBreakpoint" arguments)))
(define (ccs-breakpoint-remove breakpoint-id [session-id #f])
  (define arguments (target-arguments session-id #f))
  (hash-set! arguments "breakpointId" breakpoint-id)
  (require-session-result (ccs-debug-call "removeBreakpoint" arguments)))
;; The IDE lists breakpoints under "_id"; callers get "id" like the
;; answer of setting one, with the file and the 1-based line.
(define (ccs-breakpoints [session-id #f])
  (define listed (require-session-result (ccs-debug-call "getBreakpoints" (target-arguments session-id #f))))
  (for/list ([bp (in-list (if (list? listed) listed '()))] #:when (hash? bp))
    (define location (hash-ref bp 'location (hasheq)))
    (define range (hash-ref location 'range '()))
    (hash 'id (hash-ref bp '_id (hash-ref bp 'id #f))
          'enabled? (hash-ref bp 'enabled #f)
          'file (hash-ref (hash-ref location 'uri (hasheq)) 'path #f)
          'line (if (pair? range) (add1 (hash-ref (car range) 'line 0)) #f))))
(define (ccs-breakpoints-clear [session-id #f])
  (require-session-result (ccs-debug-call "clearBreakpoints" (target-arguments session-id #f))))

;; Inspection: an expression or register in a frame, the stack, the
;; locals of the top frame (and, given a reference, a nested variable).
(define (ccs-evaluate expression [session-id #f] [core-id #f] [frame-id #f])
  (define arguments (target-arguments session-id core-id))
  (hash-set! arguments "expression" expression)
  (when frame-id (hash-set! arguments "frameId" frame-id))
  (require-session-result (ccs-debug-call "evaluate" arguments)))
(define (ccs-stack [session-id #f])
  (require-session-result (ccs-debug-call "getStackFrames" (target-arguments session-id #f))))
(define (ccs-variables core-id [session-id #f] [reference #f])
  (define arguments (target-arguments session-id core-id))
  (hash-set! arguments "coreId" core-id)
  (when reference (hash-set! arguments "variablesReference" reference))
  (require-session-result (ccs-debug-call "getVariables" arguments)))

;; What the program wrote through the C IO console (printf and friends)
;; and the target's own debug output, since the last read.
(define (ccs-output cpu-name [max-chars 4000])
  (require-session-result (ccs-debug-call "readFromCioConsole" (hash "cpuName" cpu-name "maxChars" max-chars))))
(define (ccs-debug-output cpu-name [max-chars 4000])
  (require-session-result (ccs-debug-call "readFromDebugOutput" (hash "cpuName" cpu-name "maxChars" max-chars))))
;; The CPU name the console tools take: the last segment of a core name.
(define (ccs-cpu-name core-name)
  (define parts (string-split (format "~a" core-name) "/"))
  (if (pair? parts) (last parts) (format "~a" core-name)))
