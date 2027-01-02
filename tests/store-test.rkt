#lang racket/base

;; The store: two readers share these files -- the engine writes them, the
;; window and the next agent read them. A write lands whole or not at all, so a
;; reader never meets half a board list or half a run.

(require rackunit
         racket/file
         racket/list
         racket/string
         "../shared/engine/store.rkt")

(define dir (make-temporary-directory "jig-store-~a"))

;; A write replaces an existing file, and the temporary that carried it is not
;; left behind for the next reader to trip over.
(define path (build-path dir "one.sexp"))
(write-atomically path "first")
(check-equal? (file->string path) "first")
(write-atomically path "second")
(check-equal? (file->string path) "second")
(check-equal? (filter (lambda (p) (regexp-match? #rx"\\.tmp$" (path->string p)))
                      (directory-list dir))
              '())

;; Rewriting the same content is not an error: an action archived twice with
;; equal evidence keeps one file.
(write-atomically path "second")
(check-equal? (file->string path) "second")

;; A file that is not there yet reads as nothing, which is what a first run on a
;; new computer sees.
(check-false (read-whole (build-path dir "missing.sexp")))
(check-equal? (read-whole path) "second")

;; The store makes its own directory: a first write into a fresh data directory
;; must not need a caller to know about it.
(define nested (build-path dir "a" "b" "board.sexp"))
(write-atomically nested "(boards)")
(check-equal? (file->string nested) "(boards)")

;; Text with non-ASCII survives the round trip: a run's plan is written in the
;; language its author used.
(define unicode (build-path dir "unicode.sexp"))
(write-atomically unicode "plan: 看门狗复位")
(check-equal? (file->string unicode) "plan: 看门狗复位")
