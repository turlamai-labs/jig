#lang racket/base
;; MDK v6 adapter against a fake process: the cbuild command, the target
;; list from the solution file, the run description lookup and pyOCD.
;; The executables are named through the environment so no CMSIS-Toolbox
;; installation is needed.

(require rackunit
         racket/file
         "../shared/engine/csolution.rkt"
         "../shared/engine/errors.rkt"
         "../shared/engine/process.rkt")

(define sandbox (make-temporary-directory "jig-csol-~a"))
(current-csolution-data-dir sandbox)
(define fake-exe (build-path sandbox "fake.exe"))
(with-output-to-file fake-exe #:exists 'replace (lambda () (void)))
(putenv "CSOLUTION_EXE" (path->string fake-exe))
(putenv "CBUILD_EXE" (path->string fake-exe))
(putenv "PYOCD_EXE" (path->string fake-exe))

(define solution (build-path sandbox "demo.csolution.yml"))
(with-output-to-file solution #:exists 'replace
  (lambda ()
    (displayln "solution:")
    (displayln "target-types:")
    (displayln "  - type: MyBoard")
    (displayln "    board: B-U585I-IOT02A")
    (displayln "  - type: Other # with a comment")
    (displayln "projects:")
    (displayln "  - project: app.cproject.yml")))

(define calls '())

(define (fake-process cmd [timeout 60])
  (set! calls (append calls (list cmd)))
  (cond
    [(member "load" cmd)
     (hash 'exit 0 'stdout "0000001 : LOAD\nDone\n" 'stderr "" 'seconds 0.3 'timed-out? #f)]
    [else (hash 'exit 0 'stdout "Build complete: app.axf\nwarning: unused variable\n" 'stderr "" 'seconds 0.4 'timed-out? #f)]))

;; ---- targets from the file ---------------------------------------------------------

(check-equal? (csolution-targets (path->string solution)) '("MyBoard" "Other"))
(check-exn exn:fail:jig? (lambda () (csolution-targets (path->string (build-path sandbox "no.csolution.yml")))))

;; ---- status --------------------------------------------------------------------------

(define status (csolution-status))
(check-true (hash-ref status 'headless-build))
(check-true (hash-ref status 'flash))
(check-not-false (hash-ref status 'root))

;; ---- build ------------------------------------------------------------------------------

(set! calls '())
(define built (parameterize ([current-run-process fake-process])
                (csolution-build (path->string solution) "MyBoard")))
(check-true (hash-ref built 'ok?))
(define build-cmd (car calls))
(check-equal? (list-ref build-cmd 1) (path->string (path->complete-path solution)))
(check-not-false (member "--active" build-cmd))
(check-not-false (member "MyBoard" build-cmd))
(check-false (member "--rebuild" build-cmd))
(check-equal? (hash-ref built 'warnings) 1)
(check-equal? (hash-ref built 'errors) 0)
(check-true (file-exists? (string->path (hash-ref built 'log))))

(set! calls '())
(parameterize ([current-run-process fake-process])
  (csolution-build (path->string solution) #f "app.Debug" #t))
(define rebuilt (car calls))
(check-false (member "--active" rebuilt))
(check-not-false (member "--context" rebuilt))
(check-not-false (member "app.Debug" rebuilt))
(check-not-false (member "--rebuild" rebuilt))

;; ---- run description and pyOCD --------------------------------------------------------------

(define out (build-path sandbox "out" "MyBoard"))
(make-directory* out)
(define run-file (build-path out "demo+MyBoard.cbuild-run.yml"))
(with-output-to-file run-file #:exists 'replace (lambda () (void)))
(check-equal? (csolution-run-file (path->string solution) "MyBoard") (path->string run-file))
(check-equal? (csolution-run-file (path->string solution) #f) (path->string run-file))
(check-false (csolution-run-file (path->string solution) "Nope"))

(set! calls '())
(define flashed (parameterize ([current-run-process fake-process])
                  (pyocd-flash (path->string run-file))))
(check-true (hash-ref flashed 'ok?))
(check-equal? (list-tail (car calls) 1) (list "load" "--cbuild-run" (path->string run-file)))
(check-exn exn:fail:jig? (lambda () (pyocd-flash (path->string (build-path sandbox "no.cbuild-run.yml")))))

;; A wrong executable setting is reported, not ignored.
(putenv "PYOCD_EXE" "Z:/no/such/pyocd.exe")
(check-false (hash-ref (csolution-status) 'flash))
(parameterize ([current-run-process fake-process])
  (check-exn (lambda (e) (and (exn:fail:jig? e) (eq? (exn:fail:jig-key e) 'err-tool-missing)))
             (lambda () (pyocd-flash (path->string run-file)))))
