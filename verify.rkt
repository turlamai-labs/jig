#lang racket/base

;; Non-interactive native-UI acceptance check for Jig.
;;
;; Beyond the family scaffold gate (page boots, title and URL commit,
;; window captures), this runs the operation face the page itself uses:
;; tools are discovered on this machine, the CCS state answers, the IDE
;; log tail reads, an unknown operation answers err-arg, and a flash call
;; with paths that do not exist answers err-path-missing instead of
;; touching a target. No probe or board is needed. Captures are the
;; visual evidence; engine prints feed the measurement record in
;; design/DESIGN.md.

(require glaze
         racket/file
         racket/format
         racket/set
         racket/string
         "main.rkt"
         "shared/engine/main.rkt"
         (prefix-in en: "shared/i18n/en.rkt")
         (prefix-in zh: "shared/i18n/zh.rkt"))

(define verdicts '())

(define (trace fmt . args)
  (apply printf fmt args)
  (newline)
  (flush-output))

(define (shot-ok? path)
  (and path (file-exists? path) (> (file-size path) 0)))

(define (deadline-for ms)
  (+ (current-inexact-milliseconds) ms))

(define (wait-until ok? ms)
  (let loop ()
    (cond
      [(ok?) #t]
      [(>= (current-inexact-milliseconds) (deadline-for ms)) #f]
      [else (sleep 0.2) (loop)])))

;; Gate 0: every key exists in both languages, so the UI never shows a raw
;; key because a translation is missing.
(define i18n-aligned?
  (equal? (list->set (hash-keys en:strings))
          (list->set (hash-keys zh:strings))))

;; The operation face, exactly as api/op runs it.
(define (op-result name params)
  (hash-ref (run-operation name params) 'result))

(define (op-error-code name params)
  (hash-ref (run-operation name params) 'code))

(define tools-ok? #f)
(define ccs-ok? #f)
(define log-ok? #f)
(define arg-ok? #f)
(define path-ok? #f)
(define log-tail-ok? #f)

(define-values (_kind stop)
  (run-app #:public-dir public
           #:api api
           #:title "Jig"
           #:width 1440
           #:height 900
           #:app-id jig-app-id
           #:window-state #f
           #:on-ready
           (lambda (wv url)
             (trace "[verify] on-ready url=~a" url)
             ;; Gate 1: the shell commits in the real WebView.
             (define loaded? (wait-until
                               (lambda () (equal? (webview-title wv) "Jig"))
                               15000))
             (trace "[verify] gate1 loaded=~a" loaded?)
             (define boot-url-ok? (and loaded? (equal? (webview-url wv) url)))

             ;; Gate 2: the operations the page boots with answer through
             ;; the same route the page calls. Tools include the vendors
             ;; Jig knows; every tool names its host platforms.
             (define tools (op-result "tools_list" (hash)))
             (set! tools-ok?
                   (and (pair? tools)
                        (for/and ([tool (in-list tools)])
                          (and (hash-has-key? tool 'name) (pair? (hash-ref tool 'platforms))))))
             (trace "[verify] gate2 tools=~a" tools-ok?)

             ;; Gate 3: CCS state answers with the three facts the UI shows.
             (define st (op-result "ccs_status" (hash)))
             (set! ccs-ok?
                   (and (hash-has-key? st 'headless-build)
                        (hash-has-key? st 'flash)
                        (hash-has-key? st 'service-running?)))
             (trace "[verify] gate3 ccs-status=~a (service=~a)" ccs-ok? (hash-ref st 'service-running?))

             ;; Gate 4: the IDE log tail reads when a log exists. A machine
             ;; where CCS has never run has no log; the gate then says so
             ;; instead of failing for the absence of a file.
             (define log-path (hash-ref st 'log #f))
             (set! log-tail-ok?
                   (cond
                     [(not (string? log-path))
                      (trace "[verify] gate4 no IDE log on this machine; skipped")
                      #t]
                     [else
                      (let ([tail (op-result "ccs_log_tail" (hash "lines" 5))])
                        (and (hash-has-key? tail 'lines) (list? (hash-ref tail 'lines))))]))
             (trace "[verify] gate4 log-tail=~a (log=~a)" log-tail-ok? log-path)

             ;; Gate 6: the IAR and Keil states answer the facts the
             ;; toolchain panel shows (installed parts, independent of
             ;; whether the tool is on this machine).
             (define iar-ok?
               (let ([st (op-result "iar_status" (hash))])
                 (and (hash-has-key? st 'headless-build) (hash-has-key? st 'batch-debug))))
             (define keil-ok?
               (let ([st (op-result "keil_status" (hash))])
                 (and (hash-has-key? st 'headless-build) (hash-has-key? st 'flash))))
             (trace "[verify] gate6 iar-status=~a keil-status=~a" iar-ok? keil-ok?)

             ;; Gate 5: a bad call answers a stable error code and never
             ;; reaches the vendor tool (no flash with missing files).
             (set! arg-ok? (equal? (op-error-code "no_such_op" (hash)) "err-arg"))
             (set! path-ok?
                   (and (member (op-error-code "ccs_flash"
                                                (hash "ccxml" "Z:/no/such/target.ccxml"
                                                      "image" "Z:/no/such/app.out"))
                                '("err-path-missing" "err-ccs-missing" "err-ccs-target"))
                        #t))
             (trace "[verify] gate5 err-arg=~a err-path=~a" arg-ok? path-ok?)

             ;; Gate 7: the flash attempt above is kept in the run history
             ;; with its verdict; the page lists it.
             (define history-ok?
               (let ([r (op-result "history_list" (hash "limit" 5))])
                 (and (list? (hash-ref r 'records #f))
                      (pair? (hash-ref r 'records '()))
                      (equal? (hash-ref (car (hash-ref r 'records)) 'op) "ccs_flash"))))
             (trace "[verify] gate7 history=~a" history-ok?)

             ;; Gate 8: the bench. A board is added, a run is opened on it with
             ;; an acceptance condition, three actions land with their verdicts
             ;; (one ok, one fail through session_act, one fail made straight at
             ;; the operation while the run is focused), a conclusion is
             ;; anchored to them, the run refuses to close without a judgement,
             ;; is closed met (with the failure it carries), and the archive
             ;; still reads with no board attached. A second run of the same
             ;; board is then diffed against the first.
             (define bench-ok?
               (with-handlers ([exn:fail?
                                (lambda (e)
                                  (trace "[verify] gate8 error: ~a" (exn-message e))
                                  #f)])
                 (let* (;; A previous run that stopped half way leaves the board
                        ;; behind; the gate removes it before it adds its own.
                        [_ (with-handlers ([exn:fail? (lambda (_) (void))])
                             (op-result "board_remove" (hash "id" "verify-bench")))]
                        [board (op-result "board_add"
                                          (hash "label" "verify bench"
                                                "part" "AM2612"
                                                "probe" "XDS110"
                                                "toolchain" "ccs"))]
                        [bid (hash-ref board 'id)]
                        [run (op-result "session_open"
                                        (hash "board" bid
                                              "toolchain" "ccs"
                                              "holder" "verify"
                                              "plan" "verify plan"
                                              "acceptance" "the board answers status and the flash is refused"))]
                        [sid (hash-ref run 'id)]
                        [ok-act (op-result "session_act"
                                           (hash "session" sid "op" "ccs_status" "params" "{}"))]
                        [fail-act (op-result "session_act"
                                             (hash "session" sid
                                                   "op" "ccs_flash"
                                                   "params" "{\"ccxml\":\"Z:/no/such/t.ccxml\",\"image\":\"Z:/no/such/a.out\"}"))]
                        [_note (op-result "session_note"
                                          (hash "session" sid
                                                "text" "the board answers status, the flash never reached it"
                                                "author" "verify"
                                                "anchors" "1,2"))]
                        ;; A toolchain call made straight at the operations -
                        ;; the way an agent already works - is archived as an
                        ;; action of the focused run, with no session_act.
                        [direct-code (op-error-code "iar_build"
                                                    (hash "project" "Z:/no/such/project.ewp"))]
                        [shown (op-result "session_show" (hash "session" sid))]
                        ;; A run that declared an acceptance condition cannot
                        ;; be closed silently: the close answers its own code.
                        [silent-close
                         (with-handlers ([exn:fail? (lambda (e) (exn-message e))])
                           (op-error-code "session_close" (hash "session" sid)))]
                        [closed (op-result "session_close"
                                           (hash "session" sid
                                                 "decision" "met"
                                                 "author" "verify"
                                                 "note" "status answered, flash refused before the target"))]
                        ;; A second person makes it final, and the run stops
                        ;; taking anything: this is the review step.
                        [_sign (op-result "session_sign"
                                          (hash "session" sid
                                                "author" "reviewer"
                                                "answer" "agreed"
                                                "note" "the evidence carries the claim"))]
                        [sealed-note (op-error-code "session_note" (hash "session" sid "text" "late"))]
                        ;; No run is focused any more, so the same call is a
                        ;; call and nothing else: the answer says so.
                        [lost (run-operation "iar_build" (hash "project" "Z:/no/such/project.ewp"))]
                        [lost-archived (hash-ref (hash-ref lost 'detail) 'archived)]
                        [replay (op-result "session_show" (hash "session" sid))]
                        [evidence (op-result "evidence_show"
                                             (hash "id" (car (hash-ref (hash-ref fail-act 'action)
                                                                       'evidence))))]
                        ;; A second run of the same board, one action shorter,
                        ;; closed undecided: the pair the diff compares.
                        [run2 (op-result "session_open"
                                         (hash "board" bid
                                               "toolchain" "ccs"
                                               "holder" "verify"
                                               "acceptance" "the flash loads a known image"))]
                        [sid2 (hash-ref run2 'id)]
                        [_act (op-result "session_act" (hash "session" sid2 "op" "ccs_status" "params" "{}"))]
                        [closed2 (op-result "session_close" (hash "session" sid2 "decision" "undecided"))]
                        ;; The person who closed the run cannot also sign it.
                        [self-sign (op-error-code "session_sign" (hash "session" sid2 "author" "person"))]
                        [diff (op-result "session_diff" (hash "a" sid "b" sid2))]
                        ;; The sealed run leaves the tool as one Markdown file:
                        ;; the seal stops edits, not copies.
                        [export (op-result "session_export"
                                           (hash "session" sid
                                                 "path" (path->string
                                                         (build-path (find-system-path 'temp-dir)
                                                                     "verify-bench-export.md"))))]
                        [md (file->string (string->path (hash-ref export 'path)))]
                        ;; A stray run: it cannot be removed while open, and once
                        ;; closed it leaves the picker. A signed run never does.
                        [stray (op-result "session_open" (hash "holder" "verify"))]
                        [stray-id (hash-ref stray 'id)]
                        [stray-file (hash-ref stray 'path)]
                        [stray-open (op-error-code "session_remove" (hash "session" stray-id))]
                        [_stray-act (op-result "session_act"
                                               (hash "session" stray-id "op" "tools_list"))]
                        [_stray-close (op-result "session_close"
                                                 (hash "session" stray-id "decision" "undecided"))]
                        [stray-removed (op-result "session_remove" (hash "session" stray-id))]
                        [stray-gone (op-error-code "session_show" (hash "session" stray-id))]
                        [sealed-remove (op-error-code "session_remove" (hash "session" sid))]
                        [boards (op-result "board_list" (hash))]
                        [rows (hash-ref closed 'summary)]
                        [drows (hash-ref diff 'rows)]
                        [freed? (let ([b (findf (lambda (x) (equal? (hash-ref x 'id) bid))
                                                (hash-ref boards 'boards))])
                                  (or (not b) (equal? (hash-ref b 'state) "free")))])
                   (void (op-result "board_remove" (hash "id" bid)))
                   (trace "[verify] gate8 run=~a ok=~a fail=~a decision=~a rows=~a"
                          sid
                          (hash-ref ok-act 'verdict)
                          (hash-ref fail-act 'verdict)
                          (hash-ref closed 'decision)
                          drows)
                   (and (equal? (hash-ref ok-act 'verdict) "ok")
                        (equal? (hash-ref fail-act 'verdict) "fail")
                        (let ([r (hash-ref fail-act 'reason)])
                          (and (string? r) (> (string-length r) 0)))
                        (= 3 (length (hash-ref shown 'actions)))
                        (= 1 (length (hash-ref shown 'notes)))
                        (equal? "iar_build" (hash-ref (list-ref (hash-ref shown 'actions) 2) 'op))
                        ;; The run is focused: what the toolchain does next
                        ;; lands in it without a recording call.
                        (eq? #t (hash-ref (hash-ref shown 'session) 'focused))
                        (string? direct-code)
                        (equal? "verify plan" (hash-ref (hash-ref shown 'session) 'plan))
                        ;; The silent close was refused by the engine.
                        (equal? "session-decision-unstated" silent-close)
                        (equal? "met" (hash-ref closed 'decision))
                        (eq? #t (hash-ref closed 'conflict))
                        (equal? "closed" (hash-ref (hash-ref replay 'session) 'status))
                        (equal? "met" (hash-ref (hash-ref replay 'session) 'decision))
                        ;; Signed off by a second person; the archive then
                        ;; refuses a late note, and a closer cannot sign.
                        (equal? "reviewer" (hash-ref (hash-ref replay 'session) 'signedBy))
                        (eq? #t (hash-ref (hash-ref replay 'session) 'sealed))
                        (equal? "session-sealed" sealed-note)
                        (equal? "session-self-signed" self-sign)
                        (= 3 (hash-ref rows 'actions))
                        (>= (hash-ref rows 'fail) 2)
                        (let ([p (hash-ref evidence 'payload)])
                          (and (string? p) (> (string-length p) 0)))
                        (= 3 (length drows))
                        (equal? "same" (hash-ref (car drows) 'status))
                        (equal? "removed" (hash-ref (cadr drows) 'status))
                        (equal? "removed" (hash-ref (caddr drows) 'status))
                        (equal? "undecided" (hash-ref closed2 'decision))
                        ;; Exported: the file a reviewer gets, with the plan,
                        ;; the sign-off and the commands to replay it.
                        (eq? #t (hash-ref export 'sealed))
                        (string-contains? md (format "# Run ~a" sid))
                        (string-contains? md "verify plan")
                        (string-contains? md "- signed: AGREED by reviewer")
                        (string-contains? md "the evidence carries the claim")
                        (string-contains? md (format "jig session_show session=~a" sid))
                        (equal? "session-open" stray-open)
                        (eq? #t (hash-ref stray-removed 'removed))
                        (not (file-exists? (string->path stray-file)))
                        (equal? "session-unknown" stray-gone)
                        (equal? "session-sealed" sealed-remove)
                        (eq? #f lost-archived)
                        freed?))))
             (trace "[verify] gate8 bench=~a" bench-ok?)

             ;; Gate 9: the serial line. A capture file stands in for the UART
             ;; on a desk with no target: the first call reads what is there,
             ;; the second continues from the byte offset the first returned,
             ;; and a line with nothing more is `unknown` (serial.quiet)
             ;; instead of a failure. The port reader is exercised only when
             ;; this machine has a port to name.
             (define serial-ok?
               (with-handlers ([exn:fail?
                                (lambda (e)
                                  (trace "[verify] gate9 error: ~a" (exn-message e))
                                  #f)])
                 (define dir (make-temporary-directory "jig-verify-serial-~a"))
                 (define file (build-path dir "console.log"))
                 (display-to-file "jig: boot ok\r\njig: phase 3\r\n" file #:exists 'replace)
                 (define cap (op-result "serial_tail" (hash "path" (path->string file))))
                 (define lines (hash-ref cap 'lines '()))
                 (define first-ok?
                   (and (equal? (length lines) 2)
                        (equal? (hash-ref (car lines) 'text) "jig: boot ok")
                        (equal? (hash-ref cap 'next) (hash-ref cap 'bytes))))
                 (define quiet
                   (op-error-code "serial_tail"
                                  (hash "path" (path->string file) "since" (hash-ref cap 'next))))
                 (define ports (hash-ref (op-result "serial_ports" (hash)) 'ports '()))
                 (define port-ok?
                   (cond
                     [(null? ports)
                      (trace "[verify] gate9 no serial port on this machine; skipped")
                      #t]
                     [else
                      ;; An opened port that says nothing is `unknown`, or a
                      ;; reader that cannot open it is a named failure; either
                      ;; way the call answers instead of hanging.
                      (define code (op-error-code "serial_tail" (hash "port" (car ports) "seconds" 1)))
                      (and (member code '("err-serial-quiet" "err-serial-open-failed" "err-serial-no-port")) #t)]))
                 (trace "[verify] gate9 serial=~a quiet=~a ports=~a" first-ok? quiet ports)
                 (and first-ok? (equal? quiet "err-serial-quiet") port-ok?)))
             (trace "[verify] gate9 serial=~a" serial-ok?)

             ;; Steady state so the capture shows the loaded page; reload with
             ;; a fresh query so the window picks up the run this gate just
             ;; wrote (a same-URL navigate is a no-op) and the three columns
             ;; are filled with one.
             (webview-navigate wv (string-append url "?bench=" (number->string (current-seconds))))
             (sleep 3.0)
             (trace "[verify] capture url=~a" (webview-url wv))
             (webview-set-size! wv 1440 900)
             (sleep 1.0)
             (define shot (webview-capture! wv))
             (trace "[verify] capture=~a" shot)
             (when shot (printf "[verify] screenshot = ~a\n" shot))

             (set! verdicts
                   (list (cons 'page-loaded loaded?)
                         (cons 'url boot-url-ok?)
                         (cons 'tools-discovered tools-ok?)
                         (cons 'ccs-status ccs-ok?)
                         (cons 'log-tail log-tail-ok?)
                         (cons 'iar-status iar-ok?)
                         (cons 'keil-status keil-ok?)
                         (cons 'err-arg arg-ok?)
                         (cons 'err-path path-ok?)
                         (cons 'history history-ok?)
                         (cons 'bench bench-ok?)
                         (cons 'serial serial-ok?)
                         (cons 'capture (shot-ok? shot))
                         (cons 'i18n-aligned i18n-aligned?)))
             (trace "[verify] closing window")
             (webview-close wv)
             (trace "[verify] window closed"))))

(void (stop))
(trace "[verify] app stopped")

(for ([verdict (in-list verdicts)])
  (printf "[verify] ~a = ~a\n" (car verdict) (cdr verdict)))

(unless (and (pair? verdicts) (andmap cdr verdicts))
  (eprintf "[verify] native UI verification failed\n")
  (exit 1))

(displayln "[verify] ALL PASS")
