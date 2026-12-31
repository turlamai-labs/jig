#lang racket/base

;; The bench contract: a board is held by one session, a session is an
;; archive, an action carries a verdict, and a run can be read back with
;; no board attached. No probe and no vendor tool is touched here.

(require keel/error
         keel/operation
         rackunit
         racket/file
         racket/list
         racket/string
         "../shared/engine/board.rkt"
         "../shared/engine/ccs.rkt"
         "../shared/engine/ops.rkt"
         "../shared/engine/session.rkt"
         "../shared/engine/verdict.rkt")

(define (ok-value name input)
  (define result (call-operation jig-operations name input))
  (unless (call-result-ok? result)
    (fail (format "~a failed: ~a" name (call-result-value result))))
  (call-result-value result))

(define (error-code name input)
  (define result (call-operation jig-operations name input))
  (check-false (call-result-ok? result) (format "~a unexpectedly succeeded" name))
  (app-error-code (call-result-value result)))

;; ---- vocabulary ------------------------------------------------------------

(check-true (> (length reason-keys) 20))
(check-equal? (length reason-keys) (length (remove-duplicates reason-keys)))
(for ([key (in-list reason-keys)])
  (check-true (non-empty-string? (reason-label key)) key))

;; The engine's error codes all land on a reason the vocabulary knows.
(for ([code (in-list '("err-arg" "err-path-missing" "err-ccs-missing" "err-ccs-service"
                       "err-ccs-timeout" "err-ccs-session" "err-ccs-target" "err-iar-target"
                       "err-probe-missing" "err-internal"))])
  (check-true (reason-known? (reason-of-error-code code)) code))

(check-equal? (verdict-label (ok-verdict "fine")) "ok")
(check-equal? (verdict-label (fail-verdict "probe.busy" "held")) "fail")
(check-equal? (verdict-label (unknown-verdict "breakpoint.not-honored" "ran past")) "unknown")
(check-true (non-empty-string? (verdict-next (fail-verdict "probe.busy"))))

;; ---- boards and sessions ---------------------------------------------------

(define root (make-temporary-file "jig-bench-~a" 'directory))

(parameterize ([current-data-dir root])
  (define board (ok-value "board_add" (hash "label" "LP-AM261 left bench"
                                            "part" "AM2612"
                                            "probe" "XDS110"
                                            "workspace" "C:/work/am261x")))

  (check-equal? (hash-ref board "id") "lp-am261-left-bench")
  (check-equal? (hash-ref board "state") "free")

  ;; A second board with the same id is refused.
  (check-equal? (error-code "board_add" (hash "label" "LP-AM261 left bench")) "err-arg")

  ;; One holder at a time.
  (define held (ok-value "board_acquire" (hash "id" "lp-am261-left-bench"
                                               "holder" "claude-code"
                                               "session" "s-x")))
  (check-equal? (hash-ref held "state") "held")
  (check-true (> (hash-ref held "leaseRemaining") 0))
  (check-equal? (error-code "board_acquire" (hash "id" "lp-am261-left-bench"
                                                  "holder" "codex"))
                "board-locked")

  ;; Released, then a session holds it.
  (ok-value "board_release" (hash "id" "lp-am261-left-bench" "session" "s-x"))

  (define session (ok-value "session_open" (hash "board" "lp-am261-left-bench"
                                                 "toolchain" "ccs"
                                                 "holder" "claude-code"
                                                 "params" "{\"coreId\":\"0\"}"
                                                 "plan" "boot to 7 s")))
  (define sid (hash-ref session "id"))
  (check-true (file-exists? (hash-ref session "path")))

  ;; A passing action.
  (define act1 (ok-value "session_act" (hash "session" sid "op" "tools_list")))
  (check-equal? (hash-ref act1 "verdict") "ok")
  (check-equal? (hash-ref (hash-ref act1 "action") "n") 1)

  ;; A failing action is recorded as a verdict, not raised as a call error.
  (define act2 (ok-value "session_act"
                         (hash "session" sid
                               "op" "ccs_flash"
                               "params" "{\"ccxml\":\"Z:/no/such.ccxml\",\"image\":\"Z:/no/app.out\"}")))
  (check-equal? (hash-ref act2 "verdict") "fail")
  (check-true (and (member (hash-ref act2 "reason") '("path.missing" "tool.missing" "ccs.missing")) #t))

  ;; Bindings fill in what the agent did not repeat.
  (define act3 (ok-value "session_act" (hash "session" sid "op" "ccs_read_memory"
                                             "params" "{\"address\":\"0x60080000\",\"bytes\":\"64\"}")))
  (check-equal? (hash-ref (hash-ref act3 "action") "n") 3)
  (check-equal? (format "~a" (hash-ref (hash-ref (hash-ref act3 "action") "input") "coreId")) "0")

  ;; Evidence behind an action is readable by id.
  (define evidence-id (car (hash-ref (hash-ref act1 "action") "evidence")))
  (check-true (non-empty-string? (hash-ref (ok-value "evidence_show" (hash "id" evidence-id)) "payload")))

  ;; A conclusion is stored.
  (ok-value "session_note" (hash "session" sid "text" "DMA never started" "anchors" "2"))

  ;; Closing stamps the run and releases the board.
  (define closed (ok-value "session_close" (hash "session" sid)))
  (check-true (>= (hash-ref (hash-ref closed "summary") "ok") 1))
  (check-true (>= (hash-ref (hash-ref closed "summary") "fail") 1))
  (check-equal? (hash-ref (first (hash-ref (ok-value "board_list" (hash)) "boards")) "state") "free")

  ;; An action after close is refused with its own reason.
  (check-equal? (error-code "session_act" (hash "session" sid "op" "tools_list")) "session-closed")

  ;; The archive reads back with no board: the same run, replayed.
  (define replay (ok-value "session_show" (hash "session" sid)))
  (check-equal? (hash-ref (hash-ref replay "session") "status") "closed")
  (check-equal? (length (hash-ref replay "actions")) 3)
  (check-equal? (hash-ref (list-ref (hash-ref replay "actions") 1) "reason") (hash-ref act2 "reason"))
  (check-equal? (length (hash-ref replay "notes")) 1)

  ;; Two runs of the same board diff action by action.
  (define second-run (ok-value "session_open" (hash "board" "lp-am261-left-bench" "holder" "codex")))
  (define sid2 (hash-ref second-run "id"))
  (ok-value "session_act" (hash "session" sid2 "op" "tools_list"))
  (define diff (ok-value "session_diff" (hash "a" sid "b" sid2)))
  (check-equal? (length (hash-ref diff "rows")) 3)
  (check-true (hash-ref (second (hash-ref diff "rows")) "changed?"))

  ;; A session with no board is allowed: offline work and replay testing.
  (define loose (ok-value "session_open" (hash "holder" "person")))
  (check-equal? (hash-ref loose "board") "")
  (ok-value "session_close" (hash "session" (hash-ref loose "id")))
  (ok-value "session_close" (hash "session" sid2)))

(delete-directory/files root #:must-exist? #f)
