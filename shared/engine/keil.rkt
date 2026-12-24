#lang racket/base
;; Keil µVision adapter. µVision has no headless tool besides its own
;; executable: UV4.exe -b (build) / -r (rebuild) / -f (download to flash)
;; run the project's target and exit; -j0 keeps the window hidden, -o names
;; the build log. Exit codes: 0 clean, 1 warnings, 2 errors, 3 fatal
;; errors, anything else is a project/tool failure (11 cannot open the
;; project, 12 unknown device, 13 cannot write the project, 15/20 import or
;; conversion error). µVision exists on Windows only; MDK v6 projects are
;; built with csolution on every host (a later slice).

(require racket/file
         racket/format
         racket/path
         racket/string
         "errors.rkt"
         "paths.rkt"
         "process.rkt")

(provide keil-uv4
         keil-status
         keil-targets
         keil-build
         keil-flash
         current-keil-data-dir)

(define keil-install-bases '("C:/Keil_v5" "C:/Keil_v6" "C:/Keil"))

;; UV4.exe: $KEIL_ROOT (the install directory), else the first install
;; base that has UV4/UV4.exe.
(define (keil-uv4)
  (define from-env (or (getenv "KEIL_ROOT") #f))
  (or (and from-env (file-exists? (build-path from-env "UV4" "UV4.exe"))
           (build-path from-env "UV4" "UV4.exe"))
      (for/first ([base (in-list keil-install-bases)]
                  #:when (file-exists? (build-path base "UV4" "UV4.exe")))
        (build-path base "UV4" "UV4.exe"))))

(define current-keil-data-dir
  (make-parameter (build-path (or (getenv "LOCALAPPDATA") (find-system-path 'temp-dir)) "jig")))

(define (keil-status)
  (define uv4 (keil-uv4))
  (hash 'root (and uv4 (path->string (path-only (path-only uv4))))
        'headless-build (and uv4 #t)
        'flash (and uv4 #t)))

;; Target names of a .uvprojx/.uvproj file, in project order.
(define (keil-targets project)
  (unless (file-exists? project) (raise-jig-error 'err-path-missing project))
  (define text (file->string project))
  (define hits (regexp-match* #px"<TargetName>[^<]*</TargetName>" text))
  (for/list ([hit (in-list hits)])
    (substring hit (string-length "<TargetName>") (- (string-length hit) (string-length "</TargetName>")))))

;; Exit code meaning as the µVision guide states it.
(define exit-meaning
  '#hash((0 . "no errors or warnings")
         (1 . "warnings only")
         (2 . "errors")
         (3 . "fatal errors")
         (11 . "cannot open the project file for writing")
         (12 . "device not found in database")
         (13 . "error writing the project file")
         (15 . "error reading the import XML file")
         (20 . "project conversion error")))

(define (run-uv4 flag project target timeout-s)
  (unless (keil-uv4) (raise-jig-error 'err-keil-missing "UV4.exe"))
  (unless (file-exists? project) (raise-jig-error 'err-path-missing project))
  (define project-path (path->string (path->complete-path project)))
  (define log-dir (build-path (current-keil-data-dir) "logs"))
  (make-directory* log-dir)
  (define log-path (build-path log-dir (format "keil-~a-~a.log" flag (current-inexact-milliseconds))))
  ;; -o takes a path relative to the project folder, or an absolute one.
  (define result
    ((current-run-process)
     (append (list (path->string (keil-uv4)) flag project-path "-j0"
                   "-o" (path->string log-path))
             (if (and target (non-empty-string? target)) (list "-t" target) '()))
     timeout-s))
  (define log-text (with-handlers ([exn:fail:filesystem? (lambda (_) "")])
                     (if (file-exists? log-path) (file->string log-path) "")))
  (define output (string-append log-text (hash-ref result 'stdout) (hash-ref result 'stderr)))
  (define problems
    (for/list ([line (in-list (string-split output "\n"))]
               #:when (regexp-match? #px"(?i:\\b(?:error|warning|fatal error)\\b)" line))
      (string-trim line)))
  (values result output problems log-path project-path))

(define (exit-atom exit)
  (and (exact-integer? exit) exit))

;; Build (-b) or rebuild (-r) one target (the project's current target by default).
(define (keil-build project [target #f] [mode 'build] [timeout-s 1800])
  (define-values (result output problems log-path project-path)
    (run-uv4 (if (eq? mode 'rebuild) "-r" "-b") project target timeout-s))
  (define exit (exit-atom (hash-ref result 'exit #f)))
  (hash 'ok? (and exit (<= exit 1) (not (hash-ref result 'timed-out? #f)))
        'exit exit
        'exit-meaning (and exit (hash-ref exit-meaning exit "unknown exit code"))
        'seconds (hash-ref result 'seconds)
        'project project-path
        'target target
        'problems problems
        'log (path->string log-path)))

;; Download the target's image to flash with the project's debug settings.
(define (keil-flash project [target #f] [timeout-s 300])
  (define-values (result output problems log-path project-path)
    (run-uv4 "-f" project target timeout-s))
  (define exit (exit-atom (hash-ref result 'exit #f)))
  (hash 'ok? (and exit (zero? exit) (not (hash-ref result 'timed-out? #f)))
        'exit exit
        'exit-meaning (and exit (hash-ref exit-meaning exit "unknown exit code"))
        'seconds (hash-ref result 'seconds)
        'project project-path
        'target target
        'output (string-trim (if (> (string-length output) 4000) (substring output 0 4000) output))
        'log (path->string log-path)))
