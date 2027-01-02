#lang racket/base
;; Files two readers share: the engine writes them, the window and the next
;; agent read them. A write lands whole or not at all.
;;
;; A truncated `boards.sexp` would cost the bench its board list, and a half
;; written session is a run that cannot be read back. So every store write goes
;; to a temporary file beside the target and is renamed over it, which is atomic
;; on one volume; a reader sees the old file or the new one, never a mixture.

(require racket/file
         racket/list
         racket/path
         racket/string)

(provide write-atomically
         read-whole)

;; The temporary is a hidden sibling, so a leftover from a killed process is
;; visible in the directory rather than mixed in with the archives. Renaming
;; over an existing file is retried: on Windows a reader holding the target open
;; makes the rename fail for a moment.
(define (write-atomically path text)
  (define dir (path-only path))
  (make-directory* dir)
  (define tmp (build-path dir (format ".~a.~a.tmp" (file-name-from-path path) (random))))
  (display-to-file text tmp #:exists 'replace)
  (let loop ([tries 6])
    (with-handlers ([exn:fail:filesystem?
                     (lambda (e)
                       (if (> tries 1)
                           (begin (sleep 0.03) (loop (sub1 tries)))
                           (begin (when (file-exists? tmp) (delete-file tmp))
                                  (raise e))))])
      (rename-file-or-directory tmp path #t))))

;; Reading is the other half of the same contract: a file that is not there yet
;; is nothing, not an error, and a file mid-replacement is never seen.
(define (read-whole path)
  (if (file-exists? path) (file->string path) #f))
