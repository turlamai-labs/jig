#lang racket/base
;; Sessions: one run of one board, open to close, archived to disk.
;;
;; An archive is one readable s-expression file: identity, bindings, and
;; the ordered actions, each with its verdict, reason, evidence ids and
;; duration. It is written after every action, so a crash leaves the run
;; behind instead of a gap. This is the object the product sells: a run
;; that can be reopened, compared and handed to an agent instead of the
;; board (docs/ADE.md).

(require racket/date
         racket/file
         racket/format
         racket/list
         racket/path
         racket/port
         racket/string
         file/sha1
         "board.rkt"
         "ccs.rkt"
         "errors.rkt"
         "verdict.rkt")

(provide sessions-dir
         session-path
         session-open!
         session-read
         session-list
         session-append-action!
         session-note!
         session-close!
         session-sign!
         session-remove!
         session-export!
         session-diff
         session-summary
         session-bindings
         session-required
         session-sealed?
         session-focus!
         session-focus-clear!
         session-focused
         action-of
         evidence-store!)

(define (sessions-dir)
  (build-path (current-data-dir) "sessions"))

(define (session-path id)
  (build-path (sessions-dir) (string-append id ".sexp")))

(define (evidence-dir)
  (build-path (current-data-dir) "evidence"))

;; ---- the focused run -------------------------------------------------------

;; Which run the environment is writing into. An agent that calls a toolchain
;; operation directly - the way it already works - has the action land in this
;; run without a second call to record it. The pointer is a file, not a
;; process: the desktop app, the CLI and the MCP server share it.
(define (focus-path)
  (build-path (sessions-dir) "_focus"))

(define (session-focus! id)
  (define s (session-required (format "~a" id)))
  (when (equal? (hash-ref s 'status "open") "closed")
    (raise-jig-error 'session-closed (format "~a" (hash-ref s 'id))))
  (make-directory* (sessions-dir))
  (display-to-file (hash-ref s 'id) (focus-path) #:exists 'replace)
  (hash-ref s 'id))

(define (session-focus-clear!)
  (when (file-exists? (focus-path)) (delete-file (focus-path)))
  "")

;; #f when nothing is focused, or when the focused run has since closed or
;; been deleted: the pointer never outlives the run it named.
(define (session-focused)
  (and (file-exists? (focus-path))
       (let* ([id (string-trim (with-handlers ([exn:fail? (lambda (_) "")])
                                 (with-input-from-file (focus-path) port->string)))]
              [s (and (non-empty-string? id) (session-read id))])
         (and s (equal? (hash-ref s 'status "open") "open") (hash-ref s 'id)))))

(define (pad n width)
  (~a n #:min-width width #:pad-string "0" #:align 'right))

;; Timestamps are ISO-like and sort correctly as strings; a long localized
;; date does not sort, and the archive is sorted and diffed.
(define (stamp [seconds (current-seconds)])
  (let ([d (seconds->date seconds #f)])
    (format "~a-~a-~a ~a:~a:~a"
            (pad (date-year d) 4) (pad (date-month d) 2) (pad (date-day d) 2)
            (pad (date-hour d) 2) (pad (date-minute d) 2) (pad (date-second d) 2))))

(define (rand-hex n)
  (apply string-append (for/list ([_ (in-range n)]) (format "~x" (random 16)))))

(define (session-id)
  (format "s-~a-~a"
          ;; ':' is legal in an s-expression but not in a Windows filename.
          (regexp-replace* #rx":" (string-join (string-split (stamp) " ") "T") "")
          (rand-hex 4)))

;; ---- storage ---------------------------------------------------------------

(define (pairs->hash form)
  ;; A field with nothing in it prints as `(bindings)`, so a missing second
  ;; element means an empty list, not a malformed form.
  (for/hash ([pair (in-list (cdr form))])
    (values (string->symbol (format "~a" (car pair)))
            (if (null? (cdr pair)) '() (cadr pair)))))

(define (action->form a)
  (list 'action
        (list 'n (hash-ref a 'n 0))
        (list 'at (hash-ref a 'at ""))
        (list 'op (hash-ref a 'op ""))
        (list 'verdict (hash-ref a 'verdict "unknown"))
        (list 'reason (hash-ref a 'reason ""))
        (list 'message (hash-ref a 'message ""))
        (list 'next (hash-ref a 'next ""))
        (list 'seconds (hash-ref a 'seconds 0))
        (list 'evidence (hash-ref a 'evidence '()))
        (cons 'input (for/list ([(k v) (in-hash (hash-ref a 'input (hash)))])
                       (list (format "~a" k) (format "~a" v))))))

(define (form->action form)
  (define f (pairs->hash form))
  (hash 'n (hash-ref f 'n 0)
        'at (hash-ref f 'at "")
        'op (hash-ref f 'op "")
        'verdict (hash-ref f 'verdict "unknown")
        'reason (hash-ref f 'reason "")
        'message (hash-ref f 'message "")
        'next (hash-ref f 'next "")
        'seconds (hash-ref f 'seconds 0)
        'evidence (hash-ref f 'evidence '())
        'input (for/hash ([pair (in-list (form-children form 'input))])
                 (values (car pair) (cadr pair)))))

(define (session->form s)
  (list 'session
        (list 'id (hash-ref s 'id ""))
        (list 'board (hash-ref s 'board ""))
        (list 'toolchain (hash-ref s 'toolchain "ccs"))
        (list 'holder (hash-ref s 'holder "agent"))
        (list 'opened (hash-ref s 'opened ""))
        (list 'closed (hash-ref s 'closed ""))
        (list 'status (hash-ref s 'status "open"))
        (list 'plan (hash-ref s 'plan ""))
        ;; The condition the run is judged against, and the judgement itself
        ;; (met, not-met, undecided). A run that declares one cannot be closed
        ;; without answering it (session-close!).
        (list 'acceptance (hash-ref s 'acceptance ""))
        (list 'decision (hash-ref s 'decision ""))
        (list 'closedBy (hash-ref s 'closedBy ""))
        ;; A second person closes the archive: the answer they give (agreed or
        ;; disputed) freezes it, so a signed run takes no further action.
        (list 'signed (hash-ref s 'signed ""))
        (list 'signedBy (hash-ref s 'signedBy ""))
        (list 'signedAnswer (hash-ref s 'signedAnswer ""))
        (list 'signedNote (hash-ref s 'signedNote ""))
        ;; `bindings` holds pairs and a lone pair reads back like the field
        ;; itself, so its value is always one list of pairs.
        (list 'bindings (for/list ([(k v) (in-hash (hash-ref s 'bindings (hash)))])
                          (list (format "~a" k) (format "~a" v))))
        (cons 'actions (map action->form (hash-ref s 'actions '())))
        (cons 'notes (map (lambda (n)
                            (list 'note
                                  (list 'at (hash-ref n 'at ""))
                                  (list 'author (hash-ref n 'author "person"))
                                  (list 'text (hash-ref n 'text ""))
                                  (list 'anchors (hash-ref n 'anchors '()))))
                          (hash-ref s 'notes '())))))

;; `(actions (action ...) (action ...))` keeps one child per line, so the
;; children are the tail of the field, not its second element.
(define (form-children form tag)
  (define p (assq tag (cdr form)))
  (if p (cdr p) '()))

(define (form->session form)
  (define f (pairs->hash form))
  (hash 'id (hash-ref f 'id "")
        'board (hash-ref f 'board "")
        'toolchain (hash-ref f 'toolchain "ccs")
        'holder (hash-ref f 'holder "agent")
        'opened (hash-ref f 'opened "")
        'closed (hash-ref f 'closed "")
        'status (hash-ref f 'status "open")
        'plan (hash-ref f 'plan "")
        'acceptance (let ([a (hash-ref f 'acceptance "")]) (if (string? a) a ""))
        'decision (let ([d (hash-ref f 'decision "")]) (if (string? d) d ""))
        'closedBy (let ([c (hash-ref f 'closedBy "")]) (if (string? c) c ""))
        'signed (let ([v (hash-ref f 'signed "")]) (if (string? v) v ""))
        'signedBy (let ([v (hash-ref f 'signedBy "")]) (if (string? v) v ""))
        'signedAnswer (let ([v (hash-ref f 'signedAnswer "")]) (if (string? v) v ""))
        'signedNote (let ([v (hash-ref f 'signedNote "")]) (if (string? v) v ""))
        'bindings (for/hash ([pair (in-list (hash-ref f 'bindings '()))])
                     (values (car pair) (cadr pair)))
        'actions (for/list ([a (in-list (form-children form 'actions))]
                            #:when (and (pair? a) (eq? (car a) 'action)))
                    (form->action a))
        'notes (for/list ([n (in-list (form-children form 'notes))]
                          #:when (and (pair? n) (eq? (car n) 'note)))
                  (hash 'at (cadr (assq 'at (cdr n)))
                        'author (cadr (assq 'author (cdr n)))
                        'text (cadr (assq 'text (cdr n)))
                        'anchors (cadr (assq 'anchors (cdr n)))))))

(define (session-write! s)
  (define path (session-path (hash-ref s 'id)))
  (make-directory* (sessions-dir))
  (display-to-file (string-join (session->lines s) "\n" #:after-last "\n")
                   path
                   #:exists 'replace))

;; One action per line: the archive stays readable and a diff between two
;; sessions shows exactly which step changed. `bindings` stays on one line so
;; a lone pair is never confused with the field itself.
(define (session->lines s)
  (define body (cdr (session->form s)))
  (define chunks
    (for/list ([el (in-list body)])
      (define tag (and (pair? el) (car el)))
      (define children (and (memq tag '(actions notes)) (cdr el)))
      (if (and (pair? children))
          (append (list (format "  (~a" tag))
                        (for/list ([item (in-list children)]) (format "    ~a" (form->line item)))
                        (list "  )"))
          (list (format "  ~a" (form->line el))))))
  (append (list "(session") (append* chunks) (list ")")))

(define (form->line form)
  (let ([out (open-output-string)])
    (write form out)
    (get-output-string out)))

;; A missing file means "no such session"; a file that cannot be read is a
;; fault and must not be reported as an absent session (silence is an error).
(define (session-read id)
  (define path (session-path (format "~a" id)))
  (and (file-exists? path)
       (with-handlers ([exn:fail:filesystem? (lambda (_) #f)])
         (form->session (with-input-from-file path read)))))

(define (session-required id)
  (or (session-read (format "~a" id)) (raise-jig-error 'session-unknown (format "~a" id))))

;; A signed run is final: it takes no action, no note and no second judgement.
(define (session-sealed? s)
  (non-empty-string? (hash-ref s 'signed "")))

(define (refuse-sealed s)
  (when (session-sealed? s)
    (raise-jig-error 'session-sealed (hash-ref s 'id))))

(define (session-list [limit 20])
  (define files
    (with-handlers ([exn:fail? (lambda (_) '())])
      (for/list ([f (in-list (directory-list (sessions-dir)))]
                 #:when (equal? (path-get-extension f) #".sexp"))
        f)))
  (define found
    (filter values
            (for/list ([f (in-list files)])
              (session-read (path->string (path-replace-extension f #""))))))
  (take (sort found string>? #:key (lambda (s) (hash-ref s 'opened "")))
        (min limit (length found))))

;; ---- lifecycle -------------------------------------------------------------

(define (clean-bindings h)
  (for/hash ([(k v) (in-hash h)] #:when (and (string? v) (non-empty-string? v)))
    (values (format "~a" k) v)))

(define (session-open! board-id toolchain holder bindings [plan ""] [acceptance ""])
  (define id (session-id))
  (when (non-empty-string? board-id)
    (board-acquire! board-id holder board-default-lease-minutes id (if (equal? holder "agent") "agent" "person")))
  (define s (hash 'id id
                  'board board-id
                  'toolchain toolchain
                  'holder holder
                  'opened (stamp)
                  'closed ""
                  'status "open"
                  'plan plan
                  'acceptance (or acceptance "")
                  'decision ""
                  'closedBy ""
                  'signed ""
                  'signedBy ""
                  'signedAnswer ""
                  'signedNote ""
                  'bindings (clean-bindings (or bindings (hash)))
                  'actions '()
                  'notes '()))
  (session-write! s)
  ;; A fresh run is the one being worked on: what the toolchain does next
  ;; belongs to it (session-focused).
  (session-focus! id)
  (hash-set s 'path (path->string (session-path id))))

;; One action appended to the archive. `result-summary` is what the
;; timeline shows; the full answer is stored as evidence.
(define (action-of op input verdict seconds evidence-id payload)
  (define id (or evidence-id (evidence-store! "result" payload)))
  (hash 'n 0
        'at (stamp)
        'op op
        'verdict (verdict-label verdict)
        'reason (verdict-reason verdict)
        'message (verdict-message verdict)
        'next (verdict-next verdict)
        'seconds seconds
        'evidence (list id)
        'input input))

(define (hex-string b)
  (apply string-append (for/list ([x (in-bytes b)]) (format "~2,'0x" x))))

;; `file/sha1` hands back a hex string on some versions and bytes on others.
(define (digest b)
  (define d (sha1 b))
  (if (string? d) d (hex-string d)))

(define (evidence-store! kind payload)
  (define text (format "~a" payload))
  (define id (substring (digest (string->bytes/utf-8 text)) 0 12))
  (define path (build-path (evidence-dir) (format "~a.json" id)))
  (make-directory* (evidence-dir))
  (unless (file-exists? path)
    (display-to-file text path #:exists 'replace))
  id)

(define (session-append-action! id action)
  (define s (session-required id))
  (refuse-sealed s)
  (define actions (hash-ref s 'actions '()))
  (define numbered (hash-set action 'n (add1 (length actions))))
  (define updated (hash-set s 'actions (append actions (list numbered))))
  (session-write! updated)
  (when (non-empty-string? (hash-ref s 'board ""))
    (board-touch! (hash-ref s 'board) (hash-ref s 'id))
    (board-record! (hash-ref s 'board) (hash-ref s 'id)
                   (hash-ref numbered 'verdict) (hash-ref numbered 'at)
                   (hash-ref numbered 'message)))
  numbered)

(define (session-note! id text author [anchors '()])
  (define s (session-required id))
  (refuse-sealed s)
  (define note (hash 'at (stamp) 'author author 'text text 'anchors anchors))
  (session-write! (hash-set s 'notes (append (hash-ref s 'notes '()) (list note))))
  note)

(define (session-summary s)
  (define actions (hash-ref s 'actions '()))
  (hash 'id (hash-ref s 'id)
        'actions (length actions)
        'ok (count (lambda (a) (equal? (hash-ref a 'verdict) "ok")) actions)
        'fail (count (lambda (a) (equal? (hash-ref a 'verdict) "fail")) actions)
        'unknown (count (lambda (a) (equal? (hash-ref a 'verdict) "unknown")) actions)
        'seconds (foldl + 0 (map (lambda (a) (hash-ref a 'seconds 0)) actions))))

(define decisions '("met" "not-met" "undecided"))

;; Closing a run is a judgement, not a bookmark. When the run declared an
;; acceptance condition, the close must answer it with met, not-met or
;; undecided; a run that quietly ends leaves the next person guessing.
(define (session-close! id note [decision ""] [author "person"])
  (define s (session-required id))
  (refuse-sealed s)
  (when (equal? (hash-ref s 'status "open") "closed")
    (raise-jig-error 'session-closed id))
  (define acceptance (hash-ref s 'acceptance ""))
  (define wanted (or decision ""))
  (when (and (non-empty-string? acceptance)
             (not (member wanted decisions)))
    (raise-jig-error 'session-decision-unstated
                     (format "~a: close it met, not-met or undecided" acceptance)))
  (define summary (session-summary s))
  ;; Read before the status changes: the pointer is about to name a closed run.
  (define was-focused (equal? (session-focused) (hash-ref s 'id)))
  ;; A run can legitimately be called met while an action failed (the image
  ;; was not there, the goal was elsewhere), so this is recorded rather than
  ;; refused - and the surface says it out loud.
  (define conflict
    (and (equal? wanted "met") (> (+ (hash-ref summary 'fail 0) (hash-ref summary 'unknown 0)) 0)))
  (define closed (hash-set* s 'status "closed"
                            'closed (stamp)
                            'closedNote note
                            'decision wanted
                            'closedBy author))
  (session-write! closed)
  (when was-focused
    (session-focus-clear!))
  (when (non-empty-string? (hash-ref s 'board ""))
    (board-release! (hash-ref s 'board) (hash-ref s 'id)))
  (hash 'session (hash-ref s 'id) 'summary summary 'path (path->string (session-path id))
        'acceptance acceptance 'decision wanted 'conflict conflict))

;; ---- sign-off --------------------------------------------------------------

;; Closing a run is the runner's judgement; the sign-off is the second person's.
;; It answers agreed or disputed, and either way the archive stops changing:
;; a signed run is the thing that gets handed to someone else.
(define signatures '("agreed" "disputed"))

(define (session-sign! id author note [answer "agreed"])
  (define s (session-required id))
  (refuse-sealed s)
  (when (equal? (hash-ref s 'status "open") "open")
    (raise-jig-error 'session-open id))
  (when (not (member answer signatures))
    (raise-jig-error 'err-arg (format "~a: sign it agreed or disputed" answer)))
  (when (equal? author (hash-ref s 'closedBy ""))
    (raise-jig-error 'session-self-signed
                     (format "~a closed it as ~a" id (hash-ref s 'closedBy ""))))
  (define signed (hash-set* s 'signed (stamp)
                                'signedBy author
                                'signedAnswer answer
                                'signedNote note))
  (session-write! signed)
  (hash 'session id
        'signed (hash-ref signed 'signed)
        'signedBy author
        'signedAnswer answer
        'sealed #t
        'decision (hash-ref s 'decision "")
        'path (path->string (session-path id))))

;; ---- export ----------------------------------------------------------------
;; ---- removing ---------------------------------------------------------------

;; A stray run - opened on the wrong board, closed a minute later - stays in
;; the picker forever, because an archive is a file. Removing it follows the
;; same two rules the rest of the archive has: a run being worked on cannot
;; vanish under the agent writing into it, and a signed run cannot vanish at
;; all - it may only leave the machine as an export.
(define (session-remove! id)
  (define s (session-required id))
  (when (session-sealed? s)
    (raise-jig-error 'session-sealed id))
  (when (equal? (hash-ref s 'status "open") "open")
    (raise-jig-error 'session-open id))
  (define path (session-path id))
  (when (file-exists? path) (delete-file path))
  (when (equal? (session-focused) id) (session-focus-clear!))
  (hash 'session id 'removed #t 'path (path->string path)))

;; ---- export ----------------------------------------------------------------

;; The archive as one file you can attach to a ticket, paste into a review or
;; mail to someone who does not run Jig. Markdown, because it survives all
;; three. This is the point of the seal: a signed run leaves the tool.
(define (exports-dir)
  (build-path (current-data-dir) "exports"))

;; A table cell must not carry a pipe or a newline: the evidence message is a
;; toolchain answer and may hold either.
(define (cell v)
  (regexp-replace* #rx"[|\r\n]+" (format "~a" (or v "")) " "))

(define (or-dash v)
  (if (non-empty-string? (format "~a" (or v ""))) v "-"))

(define (session->markdown s)
  (define board (and (non-empty-string? (hash-ref s 'board ""))
                     (with-handlers ([exn:fail? (lambda (_) #f)])
                       (board-find (hash-ref s 'board)))))
  (define actions (hash-ref s 'actions '()))
  (define notes (hash-ref s 'notes '()))
  (define summary (session-summary s))
  (define (line fmt . args) (apply format fmt args))
  (define board-line
    (if board
        (line "- target: ~a · probe ~a · serial ~a"
              (or-dash (hash-ref board 'part ""))
              (or-dash (hash-ref board 'probe ""))
              (or-dash (hash-ref board 'serial "")))
        "- target: (board no longer registered)"))
  (define sign-line
    (if (non-empty-string? (hash-ref s 'signed ""))
        (line "- signed: ~a by ~a at ~a~a"
              (string-upcase (hash-ref s 'signedAnswer ""))
              (hash-ref s 'signedBy "")
              (hash-ref s 'signed "")
              (let ([n (hash-ref s 'signedNote "")])
                (if (non-empty-string? n) (line " · \"~a\"" n) "")))
        "- signed: not signed off"))
  (define decision-line
    (line "- decision: ~a~a"
          (let ([d (hash-ref s 'decision "")])
            (if (non-empty-string? d) d "not judged"))
          (let ([by (hash-ref s 'closedBy "")])
            (if (non-empty-string? by) (line " · by ~a" by) ""))))
  (define evidence-cites
    (let loop ([as actions] [acc '()])
      (cond [(null? as) (reverse acc)]
            [else
             (define a (car as))
             (loop (cdr as)
                   (foldl (lambda (id acc)
                            (define prior (assoc id acc))
                            (if prior
                                (cons (cons id (cons (hash-ref a 'n 0) (cdr prior))) (remove prior acc))
                                (cons (list id (hash-ref a 'n 0)) acc)))
                          acc
                          (hash-ref a 'evidence '())))])))
  (append
   (list (line "# Run ~a" (hash-ref s 'id))
         ""
         (line "- board: ~a" (or-dash (hash-ref s 'board "")))
         board-line
         (line "- toolchain: ~a · holder: ~a"
               (hash-ref s 'toolchain "ccs") (or-dash (hash-ref s 'holder "")))
         (line "- opened: ~a" (hash-ref s 'opened ""))
         (line "- closed: ~a · status: ~a"
               (or-dash (hash-ref s 'closed ""))
               (hash-ref s 'status "open"))
         decision-line
         sign-line
         (line "- actions: ~a (~a ok, ~a fail, ~a unknown) · ~a s in total"
               (hash-ref summary 'actions 0) (hash-ref summary 'ok 0)
               (hash-ref summary 'fail 0) (hash-ref summary 'unknown 0)
               (~r (hash-ref summary 'seconds 0) #:precision 1))
         ""
         "## Plan"
         ""
         (let ([plan (hash-ref s 'plan "")])
           (if (non-empty-string? plan) plan "(not written)"))
         ""
         "## Acceptance condition"
         ""
         (let ([a (hash-ref s 'acceptance "")])
           (if (non-empty-string? a) a "(none declared)"))
         ""
         "## Actions"
         ""
         "| # | at | action | verdict | reason | seconds | evidence | result |"
         "| --- | --- | --- | --- | --- | --- | --- | --- |")
   (for/list ([a (in-list actions)])
     (line "| ~a | ~a | ~a | ~a | ~a | ~a | ~a | ~a |"
           (hash-ref a 'n 0)
           (cell (hash-ref a 'at ""))
           (cell (hash-ref a 'op ""))
           (cell (hash-ref a 'verdict ""))
           (cell (or-dash (hash-ref a 'reason "")))
           (~r (hash-ref a 'seconds 0) #:precision 2)
           (cell (string-join (map (lambda (x) (format "~a" x))
                                   (hash-ref a 'evidence '()))
                              ", "))
           (cell (hash-ref a 'message ""))))
   (list ""
         "## Conclusions"
         "")
   (if (null? notes)
       (list "(none recorded)")
       (for/list ([n (in-list notes)])
         (line "- ~a · ~a · \"~a\" · anchors ~a"
               (hash-ref n 'at "") (or-dash (hash-ref n 'author ""))
               (hash-ref n 'text "")
               (let ([a (hash-ref n 'anchors '())])
                 (if (null? a) "none"
                     (string-join (map (lambda (x) (format "~a" x)) a) ", "))))))
   (append
    (list ""
          "## Evidence"
          ""
          "Each id is a file under the evidence directory of the data root: one"
          "JSON document per action answer, verbatim."
          "")
    (if (null? evidence-cites)
        (list "(none)")
        (append
         (list "| id | cited by |"
               "| --- | --- |")
         (for/list ([row (in-list evidence-cites)])
           (line "| ~a | ~a |" (car row)
                 (string-join (map (lambda (n) (format "~a" n)) (cdr row)) ", ")))))
    (list ""
          "## Replay"
          ""
          "Read the archive back, or compare it with another run:"
          ""
          "```"
          (line "jig session_show session=~a" (hash-ref s 'id))
          (line "jig session_diff a=~a b=<another run>" (hash-ref s 'id))
          "```"))))

(define (session-export! id [target-path ""])
  (define s (session-required id))
  (define target
    (if (non-empty-string? target-path)
        (string->path target-path)
        (build-path (exports-dir) (string-append id ".md"))))
  (define-values (dir _base _must-exist?) (split-path target))
  (when (path? dir) (make-directory* dir))
  ;; Bytes, not `display-to-file`: an export is read on other machines, so it
  ;; is UTF-8 whatever the console of the day happens to be.
  (define out (open-output-file target #:exists 'replace))
  (write-bytes (string->bytes/utf-8
                (string-join (session->markdown s) "\n" #:after-last "\n"))
               out)
  (close-output-port out)
  (hash 'session id
        'path (path->string target)
        'bytes (file-size target)
        'actions (length (hash-ref s 'actions '()))
        'sealed (session-sealed? s)))
;; Two runs of the same board compared action by action. They are aligned by
;; what the action *was*, not by where it landed: one inserted step must not
;; push every later row into `changed`. The pairing is a longest common
;; subsequence over the operation names; what is left over is `added` (only in
;; b) or `removed` (only in a), and a paired row whose verdict, reason or
;; message differs is `changed`.
(define (action-op a) (hash-ref a 'op ""))

(define (align-pairs as bs)
  (define m (length as))
  (define n (length bs))
  (define av (list->vector as))
  (define bv (list->vector bs))
  (define (op-at v i) (action-op (vector-ref v i)))
  ;; lengths of the longest common suffix, filled from the bottom right
  (define dp (for/vector ([_ (in-range (add1 m))]) (make-vector (add1 n) 0)))
  (for ([i (in-range (sub1 m) -1 -1)])
    (for ([j (in-range (sub1 n) -1 -1)])
      (vector-set! (vector-ref dp i) j
                   (if (equal? (op-at av i) (op-at bv j))
                       (add1 (vector-ref (vector-ref dp (add1 i)) (add1 j)))
                       (max (vector-ref (vector-ref dp (add1 i)) j)
                            (vector-ref (vector-ref dp i) (add1 j)))))))
  (let loop ([i 0] [j 0] [acc '()])
    (cond
      [(or (= i m) (= j n)) (reverse acc)]
      [(equal? (op-at av i) (op-at bv j)) (loop (add1 i) (add1 j) (cons (cons i j) acc))]
      [(>= (vector-ref (vector-ref dp (add1 i)) j)
           (vector-ref (vector-ref dp i) (add1 j)))
       (loop (add1 i) j acc)]
      [else (loop i (add1 j) acc)])))

(define (session-diff a-id b-id)
  (define a (session-required a-id))
  (define b (session-required b-id))
  (define as (hash-ref a 'actions '()))
  (define bs (hash-ref b 'actions '()))
  (define (face v)
    (and v (hash 'n (hash-ref v 'n 0)
                 'op (hash-ref v 'op "")
                 'verdict (hash-ref v 'verdict "unknown")
                 'reason (hash-ref v 'reason "")
                 'message (hash-ref v 'message "")
                 'at (hash-ref v 'at "")
                 'seconds (hash-ref v 'seconds 0)
                 'evidence (hash-ref v 'evidence '()))))
  (define (same-face? x y)
    (and (equal? (hash-ref x 'op) (hash-ref y 'op))
         (equal? (hash-ref x 'verdict) (hash-ref y 'verdict))
         (equal? (hash-ref x 'reason) (hash-ref y 'reason))
         (equal? (hash-ref x 'message) (hash-ref y 'message))))
  (define pairs (align-pairs as bs))
  (let loop ([i 0] [j 0] [pairs pairs] [rows '()])
    (define (row a-face b-face status)
      (hash 'n (add1 (length rows)) 'a a-face 'b b-face 'status status))
    (cond
      [(>= i (length as))
       (reverse (append (reverse (for/list ([k (in-range j (length bs))])
                                   (row #f (face (list-ref bs k)) "added")))
                        rows))]
      [(>= j (length bs))
       (reverse (append (reverse (for/list ([k (in-range i (length as))])
                                   (row (face (list-ref as k)) #f "removed")))
                        rows))]
      [(and (pair? pairs) (= i (caar pairs)) (= j (cdar pairs)))
       (define x (face (list-ref as i)))
       (define y (face (list-ref bs j)))
       (loop (add1 i) (add1 j) (cdr pairs)
             (cons (row x y (if (same-face? x y) "same" "changed")) rows))]
      ;; Nothing pairs here: an action of b that a's next paired action does
      ;; not follow is added; a's is removed, and a later pair still lines up.
      ;; Once no pair is left, the run that had those actions is emptied first.
      [(or (and (pair? pairs) (> (caar pairs) i))
           (and (null? pairs) (< i (length as))))
       (loop (add1 i) j pairs (cons (row (face (list-ref as i)) #f "removed") rows))]
      [else
       (loop i (add1 j) pairs (cons (row #f (face (list-ref bs j)) "added") rows))])))

(define (session-bindings s) (hash-ref s 'bindings (hash)))
