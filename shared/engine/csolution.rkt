#lang racket/base
;; MDK v6 projects (csolution, CMSIS-Toolbox) on every host: `cbuild`
;; builds a solution's target, pyOCD downloads the image the build
;; described in its *.cbuild-run.yml file. Both are plain processes;
;; the solution file is read only to list the target types.

(require racket/file
         racket/format
         racket/path
         racket/string
         "discover.rkt"
         "errors.rkt"
         "process.rkt")

(provide csolution-status
         csolution-targets
         csolution-build
         csolution-run-file
         pyocd-flash
         current-csolution-data-dir)

(define current-csolution-data-dir
  (make-parameter (build-path (or (getenv "LOCALAPPDATA") (find-system-path 'temp-dir)) "jig")))

;; The executables: $CSOLUTION_EXE / $CBUILD_EXE / $PYOCD_EXE when set
;; (even when the file does not exist, so a wrong setting is reported),
;; else what discovery finds.
(define (exe env-name tool) (or (getenv env-name) (locate tool)))
(define (csolution-exe) (exe "CSOLUTION_EXE" "csolution"))
(define (cbuild-exe) (exe "CBUILD_EXE" "cbuild"))
(define (pyocd-exe) (exe "PYOCD_EXE" "pyocd"))

(define (usable? p) (and p (file-exists? (string->path p))))

(define (csolution-status)
  (define sol (and (usable? (csolution-exe)) (csolution-exe)))
  (hash 'root (and sol (path->string (path-only sol)))
        'headless-build (and (usable? (cbuild-exe)) #t)
        'flash (and (usable? (pyocd-exe)) #t)))

(define (require-solution solution)
  (unless (and (or (string? solution) (path? solution))
               (file-exists? (if (string? solution) (string->path solution) solution)))
    (raise-jig-error 'err-path-missing solution)))

;; Target types of the solution file: the `- type: <name>` entries under
;; `target-types:` (csolution's own list command needs the packs; the
;; file is enough to name the targets).
(define (csolution-targets solution)
  (require-solution solution)
  (define text (file->string (if (string? solution) (string->path solution) solution)))
  (define block
    (let ([m (regexp-match #px"(?m:^target-types:[ \t]*\n((?:[ \t]+.*\n?)+))" text)])
      (if m (cadr m) "")))
  (for/list ([hit (in-list (regexp-match* #px"(?m:^[ \t]*-[ \t]*type:[ \t]*[^ \t#]+)" block))])
    (cadr (regexp-match #px"type:[ \t]*(.+)$" (string-trim hit)))))

;; Build one target with cbuild: `--active <target-type>[@<set>]`, a
;; project context (.Debug) when only one project is wanted, `--rebuild`
;; for a clean build. The full output is kept as a log.
(define (csolution-build solution [target #f] [context #f] [rebuild? #f] [timeout-s 1800])
  (require-solution solution)
  (unless (usable? (cbuild-exe)) (raise-jig-error 'err-tool-missing "cbuild"))
  (define solution-path (path->string (path->complete-path solution)))
  (define log-dir (build-path (current-csolution-data-dir) "logs"))
  (make-directory* log-dir)
  (define log-path (build-path log-dir (format "csolution-~a.log" (current-inexact-milliseconds))))
  (define result
    ((current-run-process)
     (append (list (cbuild-exe) solution-path)
             (if (and target (non-empty-string? target)) (list "--active" target) '())
             (if (and context (non-empty-string? context)) (list "--context" context) '())
             (if rebuild? '("--rebuild") '()))
     timeout-s))
  (define output (string-append (hash-ref result 'stdout) (hash-ref result 'stderr)))
  (with-output-to-file log-path #:exists 'truncate/replace (lambda () (display output)))
  (define problems
    (for/list ([line (in-list (string-split output "\n"))]
               #:when (regexp-match? #px"(?i:\\b(?:error|warning|fatal error)\\b)" line))
      (string-trim line)))
  (define exit (and (exact-integer? (hash-ref result 'exit #f)) (hash-ref result 'exit)))
  (hash 'ok? (and exit (zero? exit) (not (hash-ref result 'timed-out? #f)))
        'exit (hash-ref result 'exit)
        'seconds (hash-ref result 'seconds)
        'solution solution-path
        'target target
        'errors (length (filter (lambda (l) (regexp-match? #px"(?i:\\berror\\b)" l)) problems))
        'warnings (length (filter (lambda (l) (regexp-match? #px"(?i:\\bwarning\\b)" l)) problems))
        'problems problems
        'log (path->string log-path)))

;; The run description cbuild wrote for a target: `<out>/<solution>+<target>.cbuild-run.yml`,
;; searched under the solution's directory (out/<target-type>/ by default).
(define (csolution-run-file solution [target #f])
  (require-solution solution)
  (define dir (path-only (path->complete-path solution)))
  (define wanted (and (and target (non-empty-string? target)) (format "+~a." target)))
  (define candidates
    (find-files (lambda (p) (string-suffix? (path->string p) ".cbuild-run.yml")) dir))
  (for/first ([p (in-list candidates)]
              #:when (or (not wanted) (string-contains? (path->string p) wanted)))
    (path->string p)))

;; Download with pyOCD from the build's run description (probe, device,
;; image, reset) and leave the target running.
(define (pyocd-flash run-file [timeout-s 300])
  (unless (and (string? run-file) (file-exists? (string->path run-file)))
    (raise-jig-error 'err-path-missing run-file))
  (unless (usable? (pyocd-exe)) (raise-jig-error 'err-tool-missing "pyocd"))
  (define result
    ((current-run-process) (list (pyocd-exe) "load" "--cbuild-run" (path->string (path->complete-path run-file))) timeout-s))
  (define output (string-append (hash-ref result 'stdout) (hash-ref result 'stderr)))
  (define exit (and (exact-integer? (hash-ref result 'exit #f)) (hash-ref result 'exit)))
  (hash 'ok? (and exit (zero? exit) (not (hash-ref result 'timed-out? #f)))
        'exit (hash-ref result 'exit)
        'seconds (hash-ref result 'seconds)
        'run-file (path->string (path->complete-path run-file))
        'output (string-trim (if (> (string-length output) 4000) (substring output 0 4000) output))))
