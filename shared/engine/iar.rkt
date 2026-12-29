#lang racket/base
;; IAR Embedded Workbench adapter. Two vendor entry points, no IDE needed:
;;
;;   * iarbuild  — the headless build utility (same build the IDE runs);
;;   * cspybat   — C-SPY in batch mode, driven by the two .xcl files
;;                 `iarbuild -cspybat_cmds` generates from the project's
;;                 debug settings (.ewd). The master file it also writes
;;                 shows the command shape: cspybat -f general.xcl
;;                 [--debug_file=...] --backend -f driver.xcl.
;;
;; Batch mode has no "read memory" command; Jig runs a small C-SPY macro
;; (execUserSetup) that prints the words it reads, and ends the session.

(require racket/file
         racket/format
         racket/string
         racket/format
         racket/list
         racket/path
         racket/port
         racket/string
         "errors.rkt"
         "paths.rkt"
         "process.rkt")

(provide iar-root
         iarbuild
         cspybat
         parse-address
         iar-status
         iar-build
         iar-cspybat-command
         iar-session-configuration
         iar-flash
         iar-run
         iar-read-memory
         current-iar-data-dir)

;; ---- install location ------------------------------------------------------

(define iar-install-bases
  '("C:/iar" "C:/Program Files/IAR Systems" "/opt/iarsystems" "/opt/iar" "/Applications/IAR Systems"))

(define (vendor-exe stem)
  (if (eq? (system-type) 'windows) (string-append stem ".exe") stem))

;; The newest ewarm*/ directory that holds common/bin/iarbuild ($IAR_ROOT wins).
(define (iar-root)
  (define from-env (or (getenv "IAR_ROOT") #f))
  (or (and from-env (directory-exists? from-env) (string->path from-env))
      (newest-by-mtime
       (for*/list ([base (in-list iar-install-bases)]
                   [install (in-list (dirs-under base "ewarm"))]
                   #:when (file-exists? (build-path install "common" "bin" (vendor-exe "iarbuild"))))
         install))))

(define (iarbuild)
  (and (iar-root) (build-path (iar-root) "common" "bin" (vendor-exe "iarbuild"))))

(define (cspybat)
  (and (iar-root) (build-path (iar-root) "common" "bin" (vendor-exe "cspybat"))))

;; Where jig keeps its own files (build logs, generated command files).
(define current-iar-data-dir
  (make-parameter (build-path (or (getenv "LOCALAPPDATA") (find-system-path 'temp-dir)) "jig")))

(define (require-file path what)
  (unless (and path (file-exists? path)) (raise-jig-error 'err-iar-missing what))
  path)

(define (iar-status)
  (define root (iar-root))
  (hash 'root (and root (path->string root))
        'headless-build (and (iarbuild) (file-exists? (iarbuild)))
        'batch-debug (and (cspybat) (file-exists? (cspybat)))))

;; ---- build --------------------------------------------------------------------

;; Incremental (-make) or full (-build) build of a configuration. The output
;; is kept as a log file; the answer lists the diagnostic lines.
(define (iar-build project configuration [mode 'make] [timeout-s 1800])
  (require-file (iarbuild) "iarbuild")
  (unless (file-exists? project) (raise-jig-error 'err-path-missing project))
  (define project-path (path->string (path->complete-path project)))
  (define log-dir (build-path (current-iar-data-dir) "logs"))
  (make-directory* log-dir)
  (define log-path (build-path log-dir (format "iar-build-~a.log" (current-inexact-milliseconds))))
  (define result
    ((current-run-process)
     (list (path->string (iarbuild)) project-path
           (if (eq? mode 'build) "-build" "-make") configuration "-log" "all")
     timeout-s))
  (define output (string-append (hash-ref result 'stdout) (hash-ref result 'stderr)))
  (with-output-to-file log-path #:exists 'truncate/replace (lambda () (display output)))
  (define (total label)
    (define m (regexp-match (pregexp (format "(?im:^Total number of ~a:[ \t]*([0-9]+))" label)) output))
    (and m (string->number (cadr m))))
  (define lines (string-split output "\n"))
  ;; Two kinds of diagnostic lines: the compiler's "file",line  Error[..]
  ;; and the build utility's own statements (unknown variable, expansion
  ;; failed). The expanded command line is noise.
  (define (diagnostic? line)
    (and (not (regexp-match? #px"(?i:Partial command line)" line))
         (or (regexp-match? #px"(?i:^[ \t]*\"[^\"]+\",[0-9]+[ \t]+(?:Fatal Error|Error|Warning)\\[)" line)
             (regexp-match? #px"(?i:\\b(?:fatal error|error|failed|unknown|cannot|not found)\\b)" line))))
  (define problems (map string-trim (filter diagnostic? lines)))
  (define non-empty (filter non-empty-string? (map string-trim lines)))
  (define (short line) (if (> (string-length line) 300) (string-append (substring line 0 300) "…") line))
  (define errors (or (total "errors") 0))
  (define warnings (or (total "warnings") 0))
  (define ok? (and (exact-integer? (hash-ref result 'exit #f)) (zero? (hash-ref result 'exit))
                   (not (hash-ref result 'timed-out? #f)) (zero? errors)))
  (hash 'ok? ok?
        'exit (hash-ref result 'exit)
        'seconds (hash-ref result 'seconds)
        'project project-path
        'configuration configuration
        'mode (symbol->string mode)
        'errors errors
        'warnings warnings
        'problems problems
        ;; When the build failed without a diagnostic line, the last
        ;; lines of the output say why.
        'tail (and (not ok?)
                   (map short (take-right (filter (lambda (l) (not (string-prefix? l "Partial command line"))) non-empty)
                                          (min 8 (length non-empty)))))
        'log (path->string log-path)))

;; ---- debug settings -> cspybat command ----------------------------------------

;; Make cspybat's command files for a project configuration (the IDE does
;; this when a debug session starts; `iarbuild -cspybat_cmds` does it without
;; the IDE) and answer (general . driver), their two paths.
(define (iar-cspybat-files project configuration)
  (require-file (iarbuild) "iarbuild")
  (unless (file-exists? project) (raise-jig-error 'err-path-missing project))
  (define project-path (path->string (path->complete-path project)))
  (define dir (path-only project-path))
  (define stem (path->string (path-replace-extension (file-name-from-path project-path) "")))
  (define kind (if (eq? (system-type) 'windows) "bat" "sh"))
  (define generated
    ((current-run-process)
     (list (path->string (iarbuild)) project-path "-cspybat_cmds" configuration "-output_type" kind)
     120))
  (define general (build-path dir (format "~a.~a.general.xcl" stem configuration)))
  (define driver (build-path dir (format "~a.~a.driver.xcl" stem configuration)))
  (unless (and (file-exists? general) (file-exists? driver))
    (raise-jig-error 'err-iar-settings
                    (hash 'exit (hash-ref generated 'exit) 'output (hash-ref generated 'stderr))))
  (cons general driver))

;; A line of a command file: trimmed, with the outer quotes removed and
;; the \" escapes of a quoted line restored.
(define (xcl-line line)
  (define trimmed (string-trim line))
  (if (and (> (string-length trimmed) 1)
           (string-prefix? trimmed "\"") (string-suffix? trimmed "\""))
      (string-replace (substring trimmed 1 (- (string-length trimmed) 1)) "\\\"" "\"")
      trimmed))

;; The session configuration (as iar-cspy's cspy-session-start takes
;; it) of a project configuration, read from the command files iarbuild
;; writes for cspybat: general.xcl names the processor DLL, the driver
;; DLL, the debug file and the --plugin=, --device_macro= and
;; --flash_loader= entries; driver.xcl holds the driver's options.
;; `image` replaces the project's debug file.
(define (iar-session-configuration project configuration [image #f])
  (define files (iar-cspybat-files project configuration))
  (define general (map xcl-line (file->lines (car files))))
  (define driver-options (filter non-empty-string? (map xcl-line (file->lines (cdr files)))))
  (define entries (filter non-empty-string? general))
  (define prefixed
    (lambda (prefix)
      (for/list ([entry (in-list entries)]
                 #:when (string-prefix? entry prefix))
        (substring entry (string-length prefix)))))
  (define debug-file (if (>= (length entries) 3) (caddr entries) #f))
  (define executable (or image debug-file))
  (unless (and executable (file-exists? executable))
    (raise-jig-error 'err-iar-no-image (or executable "no debug file in general.xcl")))
  (hash 'type "simulator"
        'processor (car entries)
        'driver (cadr entries)
        'options driver-options
        'executable (path->string (path->complete-path executable))
        'toolkit-dir (path->string (build-path (iar-root) "arm"))
        'setup-macros (prefixed "--device_macro=")
        'plugins (prefixed "--plugin=")
        'flash-loader (let ([boards (prefixed "--flash_loader=")])
                        (and (pair? boards) (car boards)))
        'project (path->string (path->complete-path project))
        'config configuration))

;; The command that runs cspybat with the command files of a project
;; configuration. `options` are cspybat options placed before the
;; driver's own arguments.
(define (iar-cspybat-command project configuration [image #f] [options '()])
  (require-file (cspybat) "cspybat")
  (when image (unless (file-exists? image) (raise-jig-error 'err-path-missing image)))
  (define files (iar-cspybat-files project configuration))
  (define general (car files))
  (define driver (cdr files))
  (define project-path (path->string (path->complete-path project)))
  (define image-arg (and image (format "--debug_file=~a" (path->string (path->complete-path image)))))
  ;; The debug file is the project's build output; without an override it
  ;; must exist (build first), or cspybat only says "Failed to find the
  ;; object file".
  (unless image-arg
    (define entries (filter non-empty-string? (map string-trim (file->lines general))))
    (define debug-file (and (>= (length entries) 3) (string-trim (caddr entries))))
    (when (and debug-file (not (string-prefix? debug-file "--")))
      (unless (file-exists? debug-file)
        (raise-jig-error 'err-iar-no-image debug-file))))
  (append (list (path->string (require-file (cspybat) "cspybat"))
                "-f" (path->string general))
          (if image-arg (list image-arg) '())
          options
          (list "--backend" "-f" (path->string driver))))

;; ---- flash -----------------------------------------------------------------------

;; Download the project's image (or `image`) with the project's own debug
;; settings: probe, interface, flash loader. --download_only makes cspybat
;; leave after the download instead of starting a debug session.
(define (iar-flash project configuration [image #f] [timeout-s 300])
  (define result
    ((current-run-process)
     (iar-cspybat-command project configuration image '("--download_only" "--silent"))
     timeout-s))
  (define output (string-append (hash-ref result 'stdout) (hash-ref result 'stderr)))
  (define ok? (and (exact-integer? (hash-ref result 'exit #f)) (zero? (hash-ref result 'exit))
                   (not (hash-ref result 'timed-out? #f))
                   (not (regexp-match? #px"(?im:^.*\\b(?:fatal error|error)\\b)" output))))
  (hash 'ok? ok?
        'exit (hash-ref result 'exit)
        'seconds (hash-ref result 'seconds)
        'output (string-trim (if (> (string-length output) 4000) (substring output 0 4000) output))))

;; ---- memory ----------------------------------------------------------------------

(define (parse-address text)
  (define t (string-trim text))
  (define n (with-handlers ([exn:fail? (lambda (_) #f)])
              (if (string-prefix? (string-downcase t) "0x")
                  (string->number (substring t 2) 16)
                  (string->number t))))
  (unless (exact-integer? n) (raise-jig-error 'err-arg text))
  n)

;; The macro Jig runs in the batch session: print the words, then abort
;; the launch, which would otherwise start the application.
(define (memory-macro address words)
  (with-output-to-string
   (lambda ()
     (printf "// Generated by Jig: print ~a words from 0x~x.\n" words address)
     (printf "execUserSetup()\n{\n  __message \"JIG_MEM_BEGIN\\n\";\n")
     (for ([i (in-range words)])
       (printf "  __message \"0x~x: \", __readMemory32(0x~x, \"\"), \"\\n\";\n"
               (+ address (* 4 i)) (+ address (* 4 i))))
     (printf "  __message \"JIG_MEM_END\\n\";\n  __abortLaunch(\"JIG_MEM_DONE\");\n}\n"))))

;; ---- run to a breakpoint ------------------------------------------------------

;; A C-SPY string literal: the location is the caller's text.
(define (macro-string text) (string-append "\"" (string-replace (string-replace text "\\" "\\\\") "\"" "\\\"") "\""))

;; The macro of a run session. cspybat downloads, runs execUserSetup, then
;; starts the application; execUserExecutionStopped runs when the target
;; stops (a breakpoint, or the --timeout limit) and ends the session.
(define (run-macro at breakpoint)
  (with-output-to-string
   (lambda ()
     (printf "// Generated by Jig: run to a breakpoint, report PC.\n")
     (printf "execUserSetup()\n{\n  __var pc;\n  __evaluate(\"PC\", &pc);\n")
     (printf "  __message \"JIG_START pc=\", pc:%x, \"\\n\";\n")
     (when breakpoint
       (printf "  __var brk;\n  brk = __setCodeBreak(~a, 0, \"1\", \"TRUE\", \"\");\n" (macro-string breakpoint))
       (printf "  __message \"JIG_BREAK id=\", brk, \"\\n\";\n"))
     (printf "}\n")
     (printf "execUserExecutionStopped()\n{\n  __var pc;\n  __evaluate(\"PC\", &pc);\n")
     (printf "  __message \"JIG_STOPPED pc=\", pc:%x, \"\\n\";\n  __abortLaunch(\"JIG_STOPPED\");\n}\n"))))

(define (field-of output marker)
  (define line (for/first ([l (in-list (string-split output "\n"))] #:when (string-contains? l marker)) l))
  (and line (cadr (regexp-match #px"pc=([0-9a-fA-F]+)" line))))

;; Run the image in one batch session until `breakpoint` (a C-SPY
;; location: a function, "{file.c}.line.col", an address) or until the
;; time limit, and answer where the target stopped.
(define (iar-run project configuration [breakpoint #f] [timeout-s 10] [image #f])
  (define limit (max 1 (min 3600 (inexact->exact (floor timeout-s)))))
  (define macro-path (build-path (current-iar-data-dir) "jig-run.mac"))
  (make-directory* (path-only macro-path))
  (define at (and breakpoint (non-empty-string? breakpoint)))
  (with-output-to-file macro-path
    #:exists 'truncate/replace
    (lambda () (display (run-macro at breakpoint))))
  (define result
    ((current-run-process)
     (iar-cspybat-command project configuration image
                          (list "--silent" (format "--timeout=~a" (* 1000 limit))
                                (format "--macro=~a" (path->string macro-path))))
     (+ limit 30)))
  (define output (string-append (hash-ref result 'stdout) (hash-ref result 'stderr)))
  (define timed-out? (or (hash-ref result 'timed-out? #f)
                         (regexp-match? #px"(?i:execution time limit exceeded)" output)))
  (define pc (field-of output "JIG_STOPPED"))
  (unless pc
    (raise-jig-error 'err-iar-target
                     (hash 'exit (hash-ref result 'exit) 'output (string-trim output))))
  (define shown (if (> (string-length output) 4000) (substring output 0 4000) output))
  (hash 'ok? #t
        'state (if timed-out? "timeout" (if breakpoint "breakpoint" "stopped"))
        'pc (string-append "0x" pc)
        'seconds (hash-ref result 'seconds)
        'output (string-trim shown)))

;; ---- memory ----------------------------------------------------------------------
;; Read target memory through a short batch session. cspybat has no
;; command for it, so Jig registers a macro that prints the words during
;; setup and ends the session.
(define (iar-read-memory project configuration address [bytes 64] [image #f] [timeout-s 60])
  (define start (parse-address address))
  (define words (max 1 (quotient (+ bytes 3) 4)))
  (define macro-path (build-path (current-iar-data-dir) "jig-read-mem.mac"))
  (make-directory* (path-only macro-path))
  (with-output-to-file macro-path #:exists 'truncate/replace
    (lambda () (display (memory-macro start words))))
  (define result
    ((current-run-process)
     (iar-cspybat-command project configuration
                          image
                          (list "--silent" (format "--macro=~a" (path->string macro-path))))
     timeout-s))
  (define output (string-append (hash-ref result 'stdout) (hash-ref result 'stderr)))
  (define lines (string-split output "\n"))
  (define between (takef (dropf lines (lambda (l) (not (string-contains? l "JIG_MEM_BEGIN"))))
                        (lambda (l) (not (string-contains? l "JIG_MEM_END")))))
  (define words-read
    (for/list ([line (in-list between)]
               #:when (regexp-match? #px"^0x[0-9a-fA-F]+:" (string-trim line)))
      (define m (regexp-match #px"^0x([0-9a-fA-F]+):[ \t]*(\\S+)" (string-trim line)))
      (hash 'address (string-append "0x" (cadr m)) 'value (caddr m))))
  (unless (pair? words-read)
    (raise-jig-error 'err-iar-target (hash 'exit (hash-ref result 'exit) 'output (string-trim output))))
  (hash 'address (format "0x~x" start)
        'bytes (* 4 (length words-read))
        'words words-read
        'seconds (hash-ref result 'seconds)))
