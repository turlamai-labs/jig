#lang racket/base

;; Engine unit tests (no probe, no board, no IDE running): the process
;; runner, install scanning, tool discovery, the CCS MCP-over-HTTP client
;; against a fake service, and the failure evidence a launch collects.

(require json
         rackunit
         racket/file
         racket/list
         racket/match
         racket/path
         racket/runtime-path
         racket/string
         racket/system
         "../shared/engine/ccs.rkt"
         "../shared/engine/discover.rkt"
         "../shared/engine/errors.rkt"
         "../shared/engine/iar.rkt"
         "../shared/engine/keil.rkt"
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
  ;; The port file the IDE writes: one port per server, and the install
  ;; path in the same file holds a version number that is not a port.
  (display-to-file (string-append
                    "{\"baseDirPath\": \"C:/ti/ccs2100/ccs/theia\", \"servers\": {\n"
                    "\"debug\": {\"serverUrl\": \"http://127.0.0.1:51234/mcp/debug\", \"port\": 51234},\n"
                    "\"sysconfig\": {\"serverUrl\": \"http://127.0.0.1:51240/mcp\", \"port\": 51240}}}\n")
                  (build-path sandbox "ccs-ai-port-1"))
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
;; Nothing new in the log is no diagnosis, not a crash.
(check-equal? (ccs-diagnose '()) '())
(check-equal? (ccs-cpu-name "AM261x/Cortex_R5_0") "Cortex_R5_0")
(check-equal? (ccs-cpu-name "C28xx_CPU1") "C28xx_CPU1")
;; The IDE reads /c:/dir/file; the slash after the drive letter must survive.
(when (eq? (system-path-convention-type) 'windows)
  (check-equal? (uri-style-path "C:\\Users\\me\\p\\t.ccxml") "/c:/Users/me/p/t.ccxml")
  (check-equal? (uri-style-path "D:/x/y.out") "/d:/x/y.out"))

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

;; ---- IAR: iarbuild and cspybat through a fake vendor process -----------------------
;; A sandbox IAR install (just the two executables, empty) stands for the
;; real one; the fake process answers what IAR prints and, for
;; -cspybat_cmds, writes the two .xcl files the way iarbuild does.

(define iar-install (make-temporary-directory "jig-iar-~a"))
(make-directory* (build-path iar-install "common" "bin"))
;; The executables carry the host suffix, as a real install does.
(for ([stem (in-list '("iarbuild" "cspybat"))])
  (with-output-to-file (build-path iar-install "common" "bin"
                                 (if (eq? (system-type) 'windows) (string-append stem ".exe") stem))
    #:exists 'replace (lambda () (void))))
(define saved-iar-root (getenv "IAR_ROOT"))
(putenv "IAR_ROOT" (path->string iar-install))

(define iar-project (build-path sandbox "demo.ewp"))
(with-output-to-file iar-project #:exists 'replace (lambda () (display "<project/>")))

(define (fake-result [out ""] [err ""] [exit 0])
  (hash 'stdout out 'stderr err 'exit exit 'seconds 0.1 'timed-out? #f))

(define iar-calls '())
(define (fake-iar cmd [timeout 60])
  (set! iar-calls (append iar-calls (list cmd)))
  (cond
    [(member "-cspybat_cmds" cmd)
     (define stem (path->string (path-replace-extension (file-name-from-path (list-ref cmd 1)) "")))
     ;; general.xcl names the processor DLL, the driver DLL and the debug file.
     (define image (build-path sandbox "demo.out"))
     (with-output-to-file image #:exists 'replace (lambda () (void)))
     (for ([suffix (in-list '("general" "driver"))])
       (with-output-to-file (build-path sandbox (format "~a.Debug.~a.xcl" stem suffix)) #:exists 'replace
         (lambda ()
           (display (if (string=? suffix "general")
                        (format "armproc.dll\njlink.dll\n~a\n" (path->string image))
                        "--flash_loader\n")))))
     (fake-result (format "Generated ~a.cspy.bat" stem))]
    [(member "--download_only" cmd) (fake-result "" "Downloading file...\nDownload completed\n")]
    [(and (findf (lambda (a) (string-prefix? a "--timeout=")) cmd)
          (findf (lambda (a) (string-prefix? a "--macro=")) cmd))
     (define with-break (not (not (index-of cmd "--timeout=5000"))))
     (fake-result (string-append "JIG_START pc=8003354\n"
                                 (if with-break "JIG_BREAK id=1\n" "")
                                 "JIG_STOPPED pc=80016f0\n")
                  (if with-break "" "Execution time limit exceeded: 30400 (max 3000)\n"))]
    [(findf (lambda (a) (string-prefix? a "--macro=")) cmd)
     (fake-result "JIG_MEM_BEGIN\n0x20000000: 0x12345678\n0x20000004: 0xDEADBEEF\nJIG_MEM_END\n")]
    [else (fake-result (string-append "IAR Command Line Build Utility V9.70.2\n"
                                     "Building configuration: demo - Debug\n"
                                     "\"main.c\",12   Error[Pe020]: identifier \"x\" is undefined\n"
                                     "\"main.c\",40   Warning[Pe177]: variable declared but never referenced\n"
                                     "Total number of errors: 1\nTotal number of warnings: 1\n")
                         "" 1)]))

(parameterize ([current-run-process fake-iar]
               [current-iar-data-dir (build-path sandbox "data")])
  (define built (iar-build (path->string iar-project) "Debug"))
  (check-false (hash-ref built 'ok?))
  (check-equal? (hash-ref built 'errors) 1)
  (check-equal? (hash-ref built 'warnings) 1)
  (check-equal? (length (hash-ref built 'problems)) 2)
  (check-true (file-exists? (string->path (hash-ref built 'log))))
  (check-equal? (list-tail (car iar-calls) 2) (list "-make" "Debug" "-log" "all"))

  (set! iar-calls '())
  (define flashed (iar-flash (path->string iar-project) "Debug"))
  (check-true (hash-ref flashed 'ok?))
  (define download (list-ref iar-calls 1))
  (check-true (< (index-of download "--download_only") (index-of download "--backend")))
  (check-equal? (list-ref download 2) (path->string (build-path sandbox "demo.Debug.general.xcl")))

  ;; The debug file named by general.xcl must exist, or the command says so
  ;; instead of leaving cspybat to fail with "Failed to find the object file".
  (delete-file (build-path sandbox "demo.out"))
  (with-handlers ([exn:fail:jig? (lambda (e) (check-equal? (exn:fail:jig-key e) 'err-iar-no-image))])
    (iar-cspybat-command (path->string iar-project) "Debug"))
  (with-output-to-file (build-path sandbox "demo.out") #:exists 'replace (lambda () (void)))

  ;; A run session: setup, then the stop callback's PC. With a breakpoint
  ;; the state is "breakpoint"; cspybat's own limit makes it "timeout".
  (set! iar-calls '())
  (define ran (iar-run (path->string iar-project) "Debug" "main" 5))
  (check-true (hash-ref ran 'ok?))
  (check-equal? (hash-ref ran 'state) "breakpoint")
  (check-equal? (hash-ref ran 'pc) "0x80016f0")
  (define run-cmd (findf (lambda (c) (findf (lambda (a) (string-prefix? a "--macro=")) c)) iar-calls))
  (check-not-false (member "--timeout=5000" run-cmd))
  (define macro-text (file->string (substring (findf (lambda (a) (string-prefix? a "--macro=")) run-cmd) 8)))
  (check-true (string-contains? macro-text "__setCodeBreak(\"main\", 0, \"1\", \"TRUE\", \"\");"))
  (define timed (iar-run (path->string iar-project) "Debug" #f 3))
  (check-equal? (hash-ref timed 'state) "timeout")

  (define memory (iar-read-memory (path->string iar-project) "Debug" "0x20000000" 8))
  (check-equal? (hash-ref memory 'bytes) 8)
  (check-equal? (map (lambda (w) (hash-ref w 'value)) (hash-ref memory 'words))
                '("0x12345678" "0xDEADBEEF"))
  (check-true (string-contains? (hash-ref (car (hash-ref memory 'words)) 'address) "0x20000000")))

;; ---- Keil: targets from the project file, build exit codes --------------------------

(define keil-install (make-temporary-directory "jig-keil-~a"))
(make-directory* (build-path keil-install "UV4"))
(with-output-to-file (build-path keil-install "UV4" "UV4.exe") #:exists 'replace (lambda () (void)))
(define saved-keil-root (getenv "KEIL_ROOT"))
(putenv "KEIL_ROOT" (path->string keil-install))

(define keil-project (build-path sandbox "blinky.uvprojx"))
(with-output-to-file keil-project #:exists 'replace
  (lambda ()
    (display "<Project><Targets><Target><TargetName>Flash</TargetName></Target><Target><TargetName>RAM</TargetName></Target></Targets></Project>")))
(check-equal? (keil-targets (path->string keil-project)) '("Flash" "RAM"))

(define keil-calls '())
(define (fake-uv4 cmd [timeout 60])
  (set! keil-calls (append keil-calls (list cmd)))
  (define log (list-ref cmd (+ 1 (index-of cmd "-o"))))
  (with-output-to-file (string->path log) #:exists 'replace
    (lambda () (display "Build target 'Flash'\nmain.c(12): error: #20: identifier \"x\" is undefined\n")))
  (fake-result "" "" 2))

(parameterize ([current-run-process fake-uv4]
               [current-keil-data-dir (build-path sandbox "data")])
  (define failed-build (keil-build (path->string keil-project) "Flash"))
  (check-false (hash-ref failed-build 'ok?))
  (check-equal? (hash-ref failed-build 'exit-meaning) "errors")
  (check-equal? (length (hash-ref failed-build 'problems)) 1)
  (check-not-false (member "Flash" (car keil-calls)))
  (check-not-false (member "-j0" (car keil-calls))))

(if saved-iar-root (putenv "IAR_ROOT" saved-iar-root) (putenv "IAR_ROOT" ""))
(if saved-keil-root (putenv "KEIL_ROOT" saved-keil-root) (putenv "KEIL_ROOT" ""))

(delete-directory/files sandbox)
(delete-directory/files iar-install)
(delete-directory/files keil-install)
