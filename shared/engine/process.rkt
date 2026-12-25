#lang racket/base
;; Process runner: one synchronous subprocess with a timeout. Windows
;; batch files (TI's ccs-server-cli.bat, dslite.bat) run through the
;; command interpreter. `current-run-process` is the injection point the
;; tests replace, so no operation ever starts a vendor tool in a unit test.

(require racket/port
         racket/string)

(provide run-process
         current-run-process)

;; (listof string) [real] -> (hash exit stdout stderr seconds timed-out?)
;; `exit` is #f when the process was killed on timeout or could not start.
(define (run-process command [timeout-s 120])
  (define started (current-inexact-milliseconds))
  (define full
    (if (and (eq? (system-type) 'windows) (regexp-match? #rx"\\.(bat|cmd)$" (car command)))
        (list* (or (getenv "ComSpec") "cmd.exe") "/c" command)
        command))
  (define (cannot-start message)
    (hash 'exit #f
          'stdout ""
          'stderr message
          'seconds 0.0
          'timed-out? #f))
  (define-values (ok? process stdout stderr)
    (with-handlers ([exn:fail:filesystem?
                     (lambda (e)
                       (values #f #f #f #f))])
      (define-values (p out _stdin err) (apply subprocess #f #f #f full))
      (close-output-port _stdin)
      (values #t p out err)))
  (if (not ok?)
      (cannot-start (format "cannot start ~a" (car full)))
      (let ()
        (define out-box (box #""))
        (define err-box (box #""))
        (define readers
          (list (thread (lambda () (set-box! out-box (port->bytes stdout))))
                (thread (lambda () (set-box! err-box (port->bytes stderr))))))
        (define finished? (sync/timeout timeout-s process))
        (unless finished?
          (subprocess-kill process #t)
          (subprocess-wait process))
        ;; Both pipes are at eof once the process is gone; give the reader
        ;; threads a moment to finish draining.
        (for ([reader (in-list readers)])
          (sync/timeout 5 reader))
        (define exit (subprocess-status process))
        (define seconds (/ (- (current-inexact-milliseconds) started) 1000.0))
        (hash 'exit (and (exact-integer? exit) exit)
              'stdout (bytes->string/utf-8 (unbox out-box) #\?)
              'stderr (bytes->string/utf-8 (unbox err-box) #\?)
              'seconds (exact->inexact seconds)
              'timed-out? (not finished?)))))

(define current-run-process (make-parameter run-process))
