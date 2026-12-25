#lang racket/base
;; Run history: what was run on this computer, how it ended and where the
;; evidence is. Agents have no memory between calls and the IDE's own
;; history lives in logs nobody reads; this is one small file the CLI,
;; the MCP server and the desktop all read.
;;
;; One JSON object per line in <data dir>/history.jsonl, newest last,
;; bounded to `history-limit` records.

(require json
         keel/error
         racket/date
         racket/file
         racket/format
         racket/list
         racket/path
         racket/string
         "ccs.rkt")

(provide history-limit
         current-history-path
         history-append!
         history-list
         record-of)

(define history-limit 300)

(define current-history-path
  (make-parameter #f))

(define (history-file)
  (or (current-history-path)
      (build-path (current-data-dir) "history.jsonl")))

(define (read-records)
  (define path (history-file))
  (with-handlers ([exn:fail? (lambda (_) '())])
    (if (file-exists? path)
        (for/list ([line (in-list (file->lines path))]
                   #:when (non-empty-string? (string-trim line)))
          (with-handlers ([exn:fail? (lambda (_) (hasheq))]) (string->jsexpr line)))
        '())))

;; The record of one run: time, operation, the project it ran on, the
;; verdict, one sentence, and the log that holds the full output. A run
;; that failed answers an app-error (code, message, data).
(define (record-of name input result)
  (define error? (app-error? result))
  (define value (and (not error?) (hash? result) result))
  (define project (or (hash-ref input "project" #f)
                      (hash-ref input "ccxml" #f)
                      (hash-ref input "workspace" #f)
                      ""))
  (define log (and value (or (hash-ref value "log" #f) (hash-ref value "output-file" #f))))
  (hash 'time (date->string (seconds->date (current-seconds) #f) #t)
        'op (symbol->string name)
        'project (if (path? project) (path->string project) project)
        'ok? (not error?)
        'code (and error? (app-error-code result))
        'summary (if error?
                     (summarize-error (app-error-message result) (app-error-data result))
                     (summarize name value))
        'log (and log (if (path? log) (path->string log) log))))

;; One line that says how a run ended, in the vendor's words when it has
;; them, else the stable message.
(define (summarize-error message detail)
  ;; The failure's data wraps the vendor's output in "detail".
  (define inner (and (hash? detail) (or (hash-ref detail 'detail #f) (hash-ref detail "detail" #f) detail)))
  (define output (and (hash? inner)
                      (or (hash-ref inner 'output #f) (hash-ref inner "output" #f)
                          (hash-ref inner 'cause #f) (hash-ref inner "cause" #f))))
  (define first-line (and (string? output)
                          (for/first ([line (in-list (string-split output "\n"))]
                                      #:when (non-empty-string? (string-trim line)))
                            (string-trim line))))
  (short (or first-line message "")))

(define (summarize name value)
  (define (has key) (and value (hash-has-key? value key)))
  (define (get key [default #f]) (hash-ref value key default))
  (cond
    [(has "errors")
     (format "~a error(s), ~a warning(s), ~as" (get "errors") (get "warnings" 0)
             (~r (get "seconds" 0) #:precision '(= 1)))]
    [(has "bytes") (format "~a byte(s)" (get "bytes"))]
    [(and (has "output") (non-empty-string? (get "output" ""))) (short (get "output"))]
    [(has "pc") (format "~a at ~a" (get "state") (get "pc"))]
    [(has "state") (format "target ~a" (get "state"))]
    [(has "sessions") (format "~a session(s)" (length (get "sessions")))]
    [else ""]))

(define (short text) (if (> (string-length text) 200) (string-append (substring text 0 200) "…") text))

;; Append one record; the file is rewritten once it outgrows the limit.
(define (history-append! record)
  (define path (history-file))
  (make-directory* (path-only path))
  (define records (read-records))
  (define kept (if (> (length records) history-limit)
                   (take-right records (sub1 history-limit))
                   records))
  (with-output-to-file path #:exists 'truncate/replace
    (lambda ()
      (for ([r (in-list (append kept (list record)))])
        (displayln (jsexpr->string r))))))

;; The newest `limit` records, newest first; `tool` keeps one vendor's
;; operations (a prefix such as "ccs").
(define (history-list [limit 50] [tool #f])
  (define wanted (and tool (string-append tool "_")))
  (define records (reverse (read-records)))
  (define matching
    (if wanted
        (filter (lambda (r) (string-prefix? (format "~a" (hash-ref r 'op "")) wanted)) records)
        records))
  (take matching (min limit (length matching))))
