#lang racket/base
;; Boards: the scarce resource. A board is a target plus its probe, its
;; serial port and optionally its power channel, with an identity and a
;; holder. Two agents on one board corrupt each other, so a board is held
;; by one session at a time under a lease that expires, so a killed process
;; never leaves a board stuck.

(require racket/date
         racket/file
         racket/format
         racket/list
         racket/path
         racket/string
         "ccs.rkt"
         "errors.rkt"
         "store.rkt")

(provide boards-path
         boards-read
         boards-write!
         board-list
         board-find
         board-add!
         board-remove!
         board-note!
         board-acquire!
         board-release!
         board-touch!
         board-record!
         board-default-lease-minutes)

(define board-default-lease-minutes 45)

(define (boards-path)
  (build-path (current-data-dir) "boards.sexp"))

(define (now) (inexact->exact (floor (current-seconds))))

;; ---- storage ---------------------------------------------------------------

(define (board->form b)
  (list 'board
        (list 'id (hash-ref b 'id ""))
        (list 'label (hash-ref b 'label ""))
        (list 'toolchain (hash-ref b 'toolchain "ccs"))
        (list 'part (hash-ref b 'part ""))
        (list 'probe (hash-ref b 'probe ""))
        (list 'serial (hash-ref b 'serial ""))
        (list 'power (hash-ref b 'power ""))
        (list 'workspace (hash-ref b 'workspace ""))
        (list 'ccxml (hash-ref b 'ccxml ""))
        (list 'project (hash-ref b 'project ""))
        (list 'note (hash-ref b 'note ""))
        (list 'added (hash-ref b 'added ""))
        (list 'state (hash-ref b 'state "free"))
        (list 'holder (hash-ref b 'holder ""))
        (list 'holderKind (hash-ref b 'holderKind ""))
        (list 'holderSession (hash-ref b 'holderSession ""))
        (list 'since (hash-ref b 'since 0))
        (list 'until (hash-ref b 'until 0))
        (list 'lastSession (hash-ref b 'lastSession ""))
        (list 'lastVerdict (hash-ref b 'lastVerdict ""))
        (list 'lastAt (hash-ref b 'lastAt ""))
        (list 'lastSummary (hash-ref b 'lastSummary ""))))

(define (form->board form)
  (define fields (for/hash ([pair (in-list (cdr form))])
                   (values (car pair) (cadr pair))))
  (for/hash ([key (in-list '(id label toolchain part probe serial power workspace
                             ccxml project note added state holder holderKind
                             holderSession since until lastSession lastVerdict
                             lastAt lastSummary))])
    (values key (hash-ref fields key ""))))

(define (boards-read)
  (define path (boards-path))
  (with-handlers ([exn:fail? (lambda (_) '())])
    (if (file-exists? path)
        (let* ([text (file->string path)]
               [forms (with-handlers ([exn:fail? (lambda (_) '())])
                        (let ([in (open-input-string text)])
                          (let loop ([acc '()])
                            (define form (read in))
                            (if (eof-object? form) (reverse acc) (loop (cons form acc))))))])
          (append-map (lambda (form)
                        (if (and (pair? form) (eq? (car form) 'boards))
                            (map form->board (cdr form))
                            '()))
                      forms))
        '())))

(define (boards-write! boards)
  (define path (boards-path))
  (make-directory* (path-only path))
  (define lines
    (append
     (list "(boards")
     (for/list ([b (in-list (sort boards string<? #:key (lambda (b) (hash-ref b 'id ""))))])
       (format "  ~a" (form->line (board->form b))))
     (list ")")))
  (write-atomically path (string-join lines "\n" #:after-last "\n")))

;; One form per line: readable, diffable, and `read` gives it back.
(define (form->line form)
  (let ([out (open-output-string)])
    (write form out)
    (get-output-string out)))

;; ---- normalisation ---------------------------------------------------------

;; A held board whose lease ran out is free again; the caller learns it
;; expired so the surface can say so instead of pretending it was released.
(define (normalise b)
  (cond
    [(and (equal? (hash-ref b 'state "free") "held")
          (< (hash-ref b 'until 0) (now)))
     (hash-set* b 'state "free" 'holder "" 'holderKind "" 'holderSession ""
                'since 0 'until 0 'leaseExpired #t)]
    [else (hash-set b 'leaseExpired #f)]))

(define (public-board b)
  (define until (hash-ref b 'until 0))
  (hash-set* b
             'leaseRemaining (if (equal? (hash-ref b 'state) "held") (max 0 (- until (now))) 0)))

(define (board-list)
  (define raw (map normalise (boards-read)))
  (when (ormap (lambda (b) (hash-ref b 'leaseExpired #f)) raw)
    (boards-write! raw))
  (map public-board (sort raw string<? #:key (lambda (b) (hash-ref b 'id "")))))

(define (board-find id)
  (findf (lambda (b) (equal? (hash-ref b 'id "") id)) (board-list)))

(define (require-board id)
  (or (board-find id)
      (raise-jig-error 'board-unknown id)))

;; ---- writes ----------------------------------------------------------------

(define (slug text)
  (define cleaned
    (string-trim
     (regexp-replace* #px"[^A-Za-z0-9]+" (string-downcase (format "~a" text)) "-")
     "-"))
  (if (non-empty-string? cleaned) cleaned "board"))

(define (board-add! fields)
  (define label (hash-ref fields 'label ""))
  (when (equal? label "")
    (raise-jig-error 'err-arg "label is required"))
  (define id (let ([given (hash-ref fields 'id "")])
               (if (non-empty-string? given) (slug given) (slug label))))
  (define boards (boards-read))
  (when (findf (lambda (b) (equal? (hash-ref b 'id "") id)) boards)
    (raise-jig-error 'err-arg (format "board already exists: ~a" id)))
  (define board
    (hash 'id id
          'label label
          'toolchain (hash-ref fields 'toolchain "ccs")
          'part (hash-ref fields 'part "")
          'probe (hash-ref fields 'probe "")
          'serial (hash-ref fields 'serial "")
          'power (hash-ref fields 'power "")
          'workspace (hash-ref fields 'workspace "")
          'ccxml (hash-ref fields 'ccxml "")
          'project (hash-ref fields 'project "")
          'note (hash-ref fields 'note "")
          'added (date->string (seconds->date (current-seconds) #f) #t)
          'state "free" 'holder "" 'holderKind "" 'holderSession ""
          'since 0 'until 0
          'lastSession "" 'lastVerdict "" 'lastAt "" 'lastSummary ""))
  (boards-write! (cons board boards))
  (public-board (normalise board)))

(define (board-remove! id)
  (define boards (boards-read))
  (when (equal? (findf (lambda (b) (equal? (hash-ref b 'id "") id)) boards) #f)
    (raise-jig-error 'board-unknown id))
  (when (equal? (hash-ref (require-board id) 'state) "held")
    (raise-jig-error 'board-locked id))
  (boards-write! (filter (lambda (b) (not (equal? (hash-ref b 'id "") id))) boards))
  (hash 'removed id))

(define (board-note! id text)
  (define b (require-board id))
  (define notes
    (filter non-empty-string?
            (append (string-split (hash-ref b 'note "") "\n") (list text))))
  (define updated (hash-set b 'note (string-join notes "\n")))
  (boards-write! (map (lambda (x) (if (equal? (hash-ref x 'id "") id) (hash-set x 'note (hash-ref updated 'note)) x))
                      (boards-read)))
  (public-board (normalise updated)))

(define (board-acquire! id holder [minutes board-default-lease-minutes] [session ""] [kind "agent"])
  (define b (require-board id))
  (when (equal? (hash-ref b 'state) "held")
    (raise-jig-error 'board-locked
                     (format "~a holds ~a for another ~a minute(s)"
                             (hash-ref b 'holder "someone") id
                             (max 1 (quotient (- (hash-ref b 'until 0) (now)) 60)))))
  (define until (+ (now) (* 60 (max 1 minutes))))
  (define updated (hash-set* b 'state "held" 'holder holder 'holderKind kind
                             'holderSession session 'since (now) 'until until))
  (boards-write! (map (lambda (x) (if (equal? (hash-ref x 'id "") id) updated x)) (boards-read)))
  (public-board (normalise updated)))

(define (board-release! id [session ""])
  (define b (require-board id))
  (define held (hash-ref b 'holderSession ""))
  (when (and (equal? (hash-ref b 'state) "held")
             (non-empty-string? session)
             (non-empty-string? held)
             (not (equal? held session)))
    (raise-jig-error 'board-locked (format "~a is held by session ~a" id held)))
  (define updated (hash-set* b 'state "free" 'holder "" 'holderKind ""
                             'holderSession "" 'since 0 'until 0))
  (boards-write! (map (lambda (x) (if (equal? (hash-ref x 'id "") id) updated x)) (boards-read)))
  (public-board (normalise updated)))

(define (board-touch! id session)
  (define b (require-board id))
  (when (equal? (hash-ref b 'state) "held")
    (define until (+ (now) (* 60 board-default-lease-minutes)))
    (boards-write! (map (lambda (x) (if (equal? (hash-ref x 'id "") id) (hash-set x 'until until) x))
                        (boards-read))))
  (void))

(define (board-record! id session verdict at summary)
  (define b (board-find id))
  (when b
    (boards-write! (map (lambda (x)
                          (if (equal? (hash-ref x 'id "") id)
                              (hash-set* x 'lastSession session 'lastVerdict verdict
                                        'lastAt at 'lastSummary summary)
                              x))
                        (boards-read))))
  (void))
