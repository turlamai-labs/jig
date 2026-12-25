#lang racket/base
;; Engine errors: one exception type with a stable key (localized by the
;; UI, reported verbatim by the agent faces) and a structured detail.

(require racket/format
         racket/string)

(provide raise-jig-error
         (struct-out exn:fail:jig))

(struct exn:fail:jig exn:fail (key detail)
  #:transparent)

;; Raise `exn:fail:jig`. `key` is a stable error identifier; `detail` is a
;; string or a JSON-ready value the agent can act on (paths, log lines).
(define (raise-jig-error key [detail #f])
  (define message (format "jig: ~a~a"
                          key
                          (if (and (string? detail) (non-empty-string? detail))
                              (format ": ~a" detail)
                              "")))
  (raise (exn:fail:jig message (current-continuation-marks) key detail)))
