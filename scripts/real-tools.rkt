#lang racket/base
;; Real-tool acceptance: runs Jig's operations against the vendor tools
;; installed on this computer. CI has no IAR, no CCS and no probe, so the
;; unit tests speak to fakes and this script is the evidence from a real
;; install. Every check prints PASS, FAIL or SKIP (with the reason), and
;; the exit code is non-zero when a check fails.
;;
;;   racket scripts/real-tools.rkt [project.ewp] [--ccxml=f.ccxml] [--image=f.out]
;;
;; An .ewp given on the command line is built incrementally and, when a
;; probe is attached, downloaded; ccxml/image pair flash through CCS.

(require racket/cmdline
         racket/file
         racket/format
         racket/list
         racket/path
         racket/string
         "../shared/engine/ccs.rkt"
         "../shared/engine/errors.rkt"
         "../shared/engine/iar.rkt"
         "../shared/engine/discover.rkt")

(define failures 0)

(define (report state what [detail ""])
  (when (equal? state "FAIL") (set! failures (add1 failures)))
  (printf "[~a] ~a~a~n" state what (if (non-empty-string? detail) (format " — ~a" detail) "")))

;; Run `thunk`; a Jig error is a FAIL with the stable key and the vendor's
;; own output, any other exception a FAIL with its message.
(define (attempt what thunk)
  (with-handlers ([exn:fail:jig?
                   (lambda (e)
                     (define d (exn:fail:jig-detail e))
                     (report "FAIL" what (format "~a ~a" (exn:fail:jig-key e)
                                                (if (hash? d) (format "~a" (hash-ref d 'output d)) (format "~a" d)))))]
                  [exn:fail? (lambda (e) (report "FAIL" what (exn-message e)))])
    (thunk)))

(define (first-configuration project)
  (define text (file->string project))
  (define m (regexp-match #px"(?s:<configuration>\\s*<name>([^<]+)</name>)" text))
  (and m (string-trim (cadr m))))

;; What cspybat says when there is nothing to talk to: no probe on USB, or
;; a probe without a powered target.
(define (probe-absent? detail)
  (and (string? detail)
       (regexp-match? #px"(?i:probe not found|no probe|did not power up|could not connect|cannot open connection|failed connecting|emulator)" detail)))

(define-values (iar-project ccxml image)
  (command-line
   #:args args
   (define opts (filter (lambda (a) (string-prefix? a "--")) args))
   (define (opt prefix)
     (define hit (for/first ([o (in-list opts)] #:when (string-prefix? o prefix)) o))
     (and hit (substring hit (string-length prefix))))
   (values (for/first ([a (in-list args)] #:when (string-suffix? a ".ewp")) a)
           (opt "--ccxml=")
           (opt "--image="))))

;; ---- what is installed --------------------------------------------------------

(printf "Jig real-tool acceptance on ~a~n~n" (symbol->string (system-type)))
(for ([tool (in-list (installed-tools))])
  (printf "  ~a\t~a\t~a~n" (hash-ref tool 'name) (or (hash-ref tool 'version) "-") (or (hash-ref tool 'path) "-")))

;; ---- CCS ----------------------------------------------------------------------

(newline)
(define ccs (ccs-status))
(if (hash-ref ccs 'root)
    (report "PASS" "CCS installed" (format "~a, headless build ~a, flash ~a"
                                          (hash-ref ccs 'root) (hash-ref ccs 'headless-build) (hash-ref ccs 'flash)))
    (report "SKIP" "CCS installed" "not on this computer"))

(cond
  [(not (hash-ref ccs 'root)) (report "SKIP" "CCS debug service" "no CCS")]
  [(not (hash-ref ccs 'service-running?))
   (report "SKIP" "CCS debug service" "the IDE is not running; open it with AI support enabled and rerun")]
  [else
   (attempt "CCS debug service"
            (lambda ()
              (define sessions (ccs-sessions))
              (report "PASS" "CCS debug service" (format "port ~a, ~a session(s)" (hash-ref ccs 'port) (length sessions)))))
   (if (and ccxml image (file-exists? ccxml) (file-exists? image))
       (attempt "CCS flash"
                (lambda ()
                  (define r (ccs-flash ccxml image))
                  (if (hash-ref r 'ok?)
                      (report "PASS" "CCS flash" (format "~a" (hash-ref r 'output)))
                      (report "FAIL" "CCS flash" (format "exit ~a: ~a" (hash-ref r 'exit) (hash-ref r 'output))))))
       (report "SKIP" "CCS flash" "pass --ccxml= and --image=, with a probe attached"))])

;; ---- IAR ----------------------------------------------------------------------

(newline)
(define iar (iar-status))
(if (hash-ref iar 'root)
    (report "PASS" "IAR installed" (format "~a, headless build ~a, batch debug ~a"
                                           (hash-ref iar 'root) (hash-ref iar 'headless-build) (hash-ref iar 'batch-debug)))
    (report "SKIP" "IAR installed" "not on this computer"))

(when (hash-ref iar 'headless-build)
  (cond
    [(not iar-project) (report "SKIP" "IAR build" "pass a project.ewp on the command line")]
    [else
     (define configuration (or (first-configuration iar-project) "Debug"))
     (attempt "IAR build"
              (lambda ()
                (define r (iar-build iar-project configuration))
                (if (hash-ref r 'ok?)
                    (report "PASS" "IAR build" (format "~a [~a] in ~as, ~a warning(s), log ~a"
                                                      (file-name-from-path iar-project) configuration
                                                      (~r (hash-ref r 'seconds) #:precision '(= 1)) (hash-ref r 'warnings) (hash-ref r 'log)))
                    (report "FAIL" "IAR build" (format "~a error(s): ~a" (hash-ref r 'errors)
                                                        (string-join (take (hash-ref r 'problems) (min 3 (length (hash-ref r 'problems)))) " | "))))))
     (when (hash-ref iar 'batch-debug)
       (with-handlers ([exn:fail:jig?
                        (lambda (e)
                          (define d (exn:fail:jig-detail e))
                          (if (probe-absent? (format "~a" (hash-ref d 'output d)))
                              (report "SKIP" "IAR download" "no probe attached")
                              (report "FAIL" "IAR download" (format "~a" (hash-ref d 'output d)))))]
                       [exn:fail? (lambda (e) (report "FAIL" "IAR download" (exn-message e)))])
         (define r (iar-flash iar-project configuration))
         (define gone (and (not (hash-ref r 'ok?)) (probe-absent? (format "~a" (hash-ref r 'output)))))
         (when gone (report "SKIP" "IAR download" (format "no probe or target attached: ~a" (string-trim (hash-ref r 'output)))))
         (unless gone
           (report (if (hash-ref r 'ok?) "PASS" "FAIL") "IAR download"
                   (format "exit ~a: ~a" (hash-ref r 'exit) (hash-ref r 'output)))))
       (with-handlers ([exn:fail:jig?
                        (lambda (e)
                          (define d (exn:fail:jig-detail e))
                          (if (probe-absent? (format "~a" (hash-ref d 'output d)))
                              (report "SKIP" "IAR run" "no probe attached")
                              (report "FAIL" "IAR run" (format "~a" (hash-ref d 'output d)))))]
                       [exn:fail? (lambda (e) (report "FAIL" "IAR run" (exn-message e)))])
         (define r (iar-run iar-project configuration "main" 10))
         (report "PASS" "IAR run"
                 (format "~a at ~a in ~a s"
                         (hash-ref r 'state) (hash-ref r 'pc) (hash-ref r 'seconds)))))
]))

(newline)
(printf "~a~n" (if (zero? failures) "ALL PASS" (format "~a FAILED" failures)))
(exit (if (zero? failures) 0 1))
