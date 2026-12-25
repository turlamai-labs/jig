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

;; Gate 0: every key exists in both languages — the UI never shows a raw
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

             ;; Gate 4: the IDE log tail reads when a log exists.
             (define log-path (hash-ref st 'log #f))
             (set! log-tail-ok?
                   (and (string? log-path)
                        (let ([tail (op-result "ccs_log_tail" (hash "lines" 5))])
                          (and (hash-has-key? tail 'lines) (list? (hash-ref tail 'lines))))))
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

             ;; Steady state so the capture shows the loaded page; a tall
             ;; window brings the history panel at the end into the picture.
             (webview-set-size! wv 1440 1700)
             (sleep 1.5)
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
