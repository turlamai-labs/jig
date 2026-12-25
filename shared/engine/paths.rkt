#lang racket/base
;; Install-directory scanning. file/glob returns nothing for a wildcard in
;; a parent segment of a Windows path (C:/ti/ccs*/ccs), so vendor install
;; roots are enumerated with directory-list instead.

(require racket/list
         racket/string)

(provide dirs-under
         first-existing
         newest-by-mtime)

;; Directories directly under `parent` whose name starts with `prefix`
;; (case-insensitive), highest name first.
(define (dirs-under parent prefix)
  (with-handlers ([exn:fail:filesystem? (lambda (_) '())])
    (define hits
      (for/list ([entry (in-list (directory-list parent))]
                 #:when (and (directory-exists? (build-path parent entry))
                             (string-prefix? (string-downcase (path->string entry))
                                             (string-downcase prefix))))
        (build-path parent entry)))
    (sort hits string>? #:key path->string)))

;; The first candidate that is an existing file, else #f.
(define (first-existing candidates)
  (for/first ([candidate (in-list candidates)] #:when (file-exists? candidate))
    candidate))

;; The candidate file with the latest modification time.
(define (newest-by-mtime candidates)
  (and (pair? candidates)
       (argmax file-or-directory-modify-seconds candidates)))
