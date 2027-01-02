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
                                                 "plan" "boot to 7 s"
                                                 "acceptance" "the image loads and runs to main")))
  (define sid (hash-ref session "id"))
  (check-true (file-exists? (hash-ref session "path")))
  (check-equal? (hash-ref session "acceptance") "the image loads and runs to main")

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

  ;; A run that declared an acceptance condition cannot be closed silently.
  (check-equal? (error-code "session_close" (hash "session" sid)) "session-decision-unstated")
  (check-equal? (error-code "session_close" (hash "session" sid "decision" "maybe")) "session-decision-unstated")

  ;; Closing stamps the run and releases the board. Met, although an action
  ;; failed: allowed, and the answer says so instead of pretending otherwise.
  (define closed (ok-value "session_close" (hash "session" sid
                                                 "decision" "met"
                                                 "note" "the image was not there; the board answers")))
  (check-true (>= (hash-ref (hash-ref closed "summary") "ok") 1))
  (check-true (>= (hash-ref (hash-ref closed "summary") "fail") 1))
  (check-equal? (hash-ref closed "decision") "met")
  (check-true (hash-ref closed "conflict"))
  (check-equal? (hash-ref (first (hash-ref (ok-value "board_list" (hash)) "boards")) "state") "free")

  ;; Closing a closed run is refused rather than re-stamped.
  (check-equal? (error-code "session_close" (hash "session" sid "decision" "met")) "session-closed")

  ;; An action after close is refused with its own reason.
  (check-equal? (error-code "session_act" (hash "session" sid "op" "tools_list")) "session-closed")

  ;; The archive reads back with no board: the same run, replayed.
  (define replay (ok-value "session_show" (hash "session" sid)))
  (check-equal? (hash-ref (hash-ref replay "session") "status") "closed")
  (check-equal? (hash-ref (hash-ref replay "session") "decision") "met")
  (check-equal? (hash-ref (hash-ref replay "session") "acceptance") "the image loads and runs to main")
  (check-true (hash-ref (hash-ref replay "session") "conflict"))
  (check-equal? (length (hash-ref replay "actions")) 3)
  (check-equal? (hash-ref (list-ref (hash-ref replay "actions") 1) "reason") (hash-ref act2 "reason"))
  (check-equal? (length (hash-ref replay "notes")) 1)

  ;; Two runs of the same board diff action by action: the first line matches,
  ;; the two the second run never reached are named removed.
  (define second-run (ok-value "session_open" (hash "board" "lp-am261-left-bench" "holder" "codex")))
  (define sid2 (hash-ref second-run "id"))
  (ok-value "session_act" (hash "session" sid2 "op" "tools_list"))
  (define diff (ok-value "session_diff" (hash "a" sid "b" sid2)))
  (define rows (hash-ref diff "rows"))
  (check-equal? (length rows) 3)
  (check-equal? (hash-ref (first rows) "status") "same")
  (check-equal? (hash-ref (second rows) "status") "removed")
  (check-equal? (hash-ref (third rows) "status") "removed")
  ;; A run the second one never reached is removed; a run only the second one
  ;; has is added (close the first to free the board between them).
  (ok-value "session_close" (hash "session" sid2))
  (define flip-run (ok-value "session_open" (hash "board" "lp-am261-left-bench" "holder" "codex")))
  (define sid3 (hash-ref flip-run "id"))
  (ok-value "session_act" (hash "session" sid3 "op" "tools_list"))
  (ok-value "session_act" (hash "session" sid3 "op" "ccs_status"))
  (define flip (ok-value "session_diff" (hash "a" sid2 "b" sid3)))
  (check-equal? (length (hash-ref flip "rows")) 2)
  (check-equal? (hash-ref (first (hash-ref flip "rows")) "status") "same")
  (check-equal? (hash-ref (second (hash-ref flip "rows")) "status") "added")
  (ok-value "session_close" (hash "session" sid3 "decision" "undecided"))

  ;; A session with no board is allowed: offline work and replay testing. With
  ;; no acceptance condition it closes without a decision.
  (define loose (ok-value "session_open" (hash "holder" "person")))
  (check-equal? (hash-ref loose "board") "")
  (check-equal? (hash-ref (ok-value "session_close" (hash "session" (hash-ref loose "id"))) "decision") "")

  ;; ---- the focused run takes what the toolchain does ----------------------

  ;; An agent that calls the toolchain directly - ccs_flash, iar_build, no
  ;; session_act in between - still gets an action with a verdict, because the
  ;; environment writes the run it is focused on.
  (define auto-run (ok-value "session_open" (hash "board" "lp-am261-left-bench"
                                                  "holder" "claude-code"
                                                  "acceptance" "the probe answers")))
  (define auto-id (hash-ref auto-run "id"))
  (check-equal? (hash-ref (hash-ref (ok-value "session_show" (hash "session" auto-id)) "session")
                          "focused")
                #t)
  (check-true (hash-ref (first (filter (lambda (s) (equal? (hash-ref s "id") auto-id))
                                       (hash-ref (ok-value "session_list" (hash)) "sessions")))
                        "focused"))

  (define direct (call-operation jig-operations "ccs_flash"
                                 (hash "ccxml" "Z:/no/such.ccxml" "image" "Z:/no/app.out")))
  (check-false (call-result-ok? direct))
  (define archived (hash-ref (app-error-data (call-result-value direct)) "archived"))
  (check-true (hash? archived))
  (check-equal? (hash-ref archived "session") auto-id)
  (check-equal? (hash-ref archived "verdict") "fail")
  (check-true (reason-known? (hash-ref archived "reason")))
  (check-equal? (hash-ref archived "n") 1)

  ;; The row is in the archive, anchored to evidence, without a second call.
  (define auto-show (ok-value "session_show" (hash "session" auto-id)))
  (check-equal? (length (hash-ref auto-show "actions")) 1)
  (check-equal? (hash-ref (first (hash-ref auto-show "actions")) "op") "ccs_flash")
  (check-equal? (hash-ref (first (hash-ref auto-show "actions")) "reason") (hash-ref archived "reason"))
  (check-true (non-empty-string?
               (hash-ref (ok-value "evidence_show"
                                   (hash "id" (car (hash-ref (first (hash-ref auto-show "actions")) "evidence"))))
                         "payload")))

  ;; The explicit path writes one row, not two: the operation is not also
  ;; archived on its way through session_act.
  (ok-value "session_act" (hash "session" auto-id "op" "ccs_flash"
                                "params" "{\"ccxml\":\"Z:/no/such.ccxml\",\"image\":\"Z:/no/app.out\"}"))
  (check-equal? (length (hash-ref (ok-value "session_show" (hash "session" auto-id)) "actions")) 2)

  ;; A different run focused: the next call lands there instead.
  (define other (ok-value "session_open" (hash "holder" "person")))
  (define other-id (hash-ref other "id"))
  (check-equal? (hash-ref (ok-value "session_focus" (hash "session" auto-id)) "focused") auto-id)
  (void (call-operation jig-operations "iar_build" (hash "project" "Z:/no/such.ewp")))
  (check-equal? (length (hash-ref (ok-value "session_show" (hash "session" auto-id)) "actions")) 3)
  (check-equal? (length (hash-ref (ok-value "session_show" (hash "session" other-id)) "actions")) 0)

  ;; Nothing focused: the toolchain call is a call, and no run takes it. The
  ;; answer says which of the three it was, so an agent that forgot to open a
  ;; run learns it before it runs three more steps.
  (check-equal? (hash-ref (ok-value "session_focus" (hash)) "focused") "")
  (define unwatched (call-operation jig-operations "iar_build" (hash "project" "Z:/no/such.ewp")))
  (check-false (call-result-ok? unwatched))
  (check-equal? (hash-ref (app-error-data (call-result-value unwatched)) "archived") #f)
  (check-equal? (length (hash-ref (ok-value "session_show" (hash "session" auto-id)) "actions")) 3)

  ;; Closing the focused run stops the writing: the pointer never outlives it.
  (ok-value "session_close" (hash "session" auto-id "decision" "not-met" "note" "no image"))
  (check-false (file-exists? (build-path (sessions-dir) "_focus")))
  (check-equal? (hash-ref (hash-ref (ok-value "session_show" (hash "session" auto-id)) "session")
                          "focused")
                #f)
  (check-equal? (error-code "session_focus" (hash "session" auto-id)) "session-closed")
  (check-equal? (error-code "session_focus" (hash "session" "s-no-such-run")) "session-unknown")
  (void (call-operation jig-operations "iar_build" (hash "project" "Z:/no/such.ewp")))
  (check-equal? (length (hash-ref (ok-value "session_show" (hash "session" auto-id)) "actions")) 3)
  (ok-value "session_close" (hash "session" other-id))

  ;; ---- a bench morning, not a single step --------------------------------

  ;; Forty actions is the size a morning reaches. The window asks for the tail
  ;; of the list, so the summary is the only count that stays true - and the
  ;; summary is what replay walks by.
  (define long-run (ok-value "session_open" (hash "holder" "agent")))
  (define long-id (hash-ref long-run "id"))
  (for ([i (in-range 40)])
    (ok-value "session_act" (hash "session" long-id "op" "tools_list")))
  (define long-show (ok-value "session_show" (hash "session" long-id "actions" 10)))
  (check-equal? (hash-ref (hash-ref (hash-ref long-show "session") "summary") "actions") 40)
  (check-equal? (length (hash-ref long-show "actions")) 10)
  (check-equal? (hash-ref (first (hash-ref long-show "actions")) "n") 31)
  (check-equal? (hash-ref (last (hash-ref long-show "actions")) "n") 40)
  (ok-value "session_close" (hash "session" long-id "decision" "undecided"))

  ;; An inserted step does not push the later rows into `changed`: the two runs
  ;; are aligned by what the action was, not by where it landed.
  (define align-a (ok-value "session_open" (hash "holder" "person")))
  (define align-b (ok-value "session_open" (hash "holder" "person")))
  (ok-value "session_act" (hash "session" (hash-ref align-a "id") "op" "tools_list"))
  (ok-value "session_act" (hash "session" (hash-ref align-a "id") "op" "ccs_status"))
  (ok-value "session_act" (hash "session" (hash-ref align-b "id") "op" "iar_status"))
  (ok-value "session_act" (hash "session" (hash-ref align-b "id") "op" "tools_list"))
  (ok-value "session_act" (hash "session" (hash-ref align-b "id") "op" "ccs_status"))
  (define aligned (hash-ref (ok-value "session_diff" (hash "a" (hash-ref align-a "id")
                                                          "b" (hash-ref align-b "id")))
                            "rows"))
  (check-equal? (map (lambda (r) (hash-ref r "status")) aligned) '("added" "same" "same"))
  (check-false (hash-ref (first aligned) "a"))
  (check-equal? (hash-ref (hash-ref (first aligned) "b") "op") "iar_status")
  (check-equal? (hash-ref (hash-ref (second aligned) "a") "op") "tools_list")
  (check-equal? (hash-ref (hash-ref (second aligned) "b") "op") "tools_list")
  (ok-value "session_close" (hash "session" (hash-ref align-a "id") "decision" "undecided"))
  (ok-value "session_close" (hash "session" (hash-ref align-b "id") "decision" "undecided"))

  ;; ---- the sign-off freezes the run ---------------------------------------

  (define signed-run (ok-value "session_open" (hash "holder" "claude-code")))
  (define signed-id (hash-ref signed-run "id"))
  (ok-value "session_act" (hash "session" signed-id "op" "tools_list"))
  ;; An open run cannot be signed: the judgement comes first.
  (check-equal? (error-code "session_sign" (hash "session" signed-id "author" "reviewer"))
                "session-open")
  (ok-value "session_close" (hash "session" signed-id "decision" "met" "author" "alice"))
  ;; The person who closed it cannot also sign it off.
  (check-equal? (error-code "session_sign" (hash "session" signed-id "author" "alice"))
                "session-self-signed")
  (check-equal? (error-code "session_sign" (hash "session" signed-id "author" "reviewer"
                                                "answer" "maybe"))
                "err-arg")
  (define signature (ok-value "session_sign" (hash "session" signed-id
                                                   "author" "reviewer"
                                                   "answer" "disputed"
                                                   "note" "the evidence does not carry the claim")))
  (check-equal? (hash-ref signature "signedAnswer") "disputed")
  (check-true (hash-ref signature "sealed"))
  (check-equal? (hash-ref (hash-ref (ok-value "session_show" (hash "session" signed-id)) "session")
                          "signedBy")
                "reviewer")
  ;; A signed run takes nothing more: no action, no note, no second close, no
  ;; second signature.
  (check-equal? (error-code "session_act" (hash "session" signed-id "op" "tools_list")) "session-sealed")
  (check-equal? (error-code "session_note" (hash "session" signed-id "text" "late")) "session-sealed")
  (check-equal? (error-code "session_close" (hash "session" signed-id "decision" "not-met")) "session-sealed")
  (check-equal? (error-code "session_sign" (hash "session" signed-id "author" "someone")) "session-sealed")
  (check-true (hash-ref (hash-ref (ok-value "session_show" (hash "session" signed-id)) "session")
                        "sealed"))

  ;; ---- the run leaves the tool ---------------------------------------------

  ;; A sealed run still exports: the seal stops edits, not copies. The file is
  ;; readable without Jig, which is the point of handing it to someone else.
  (define exported (ok-value "session_export" (hash "session" signed-id)))
  (check-true (file-exists? (string->path (hash-ref exported "path"))))
  (check-equal? (hash-ref exported "sealed") #t)
  (define markdown (file->string (string->path (hash-ref exported "path"))))
  (check-true (string-contains? markdown (format "# Run ~a" signed-id)))
  (check-true (string-contains? markdown "- signed: DISPUTED by reviewer"))
  (check-true (string-contains? markdown "the evidence does not carry the claim"))
  (check-true (string-contains? markdown "- decision: met · by alice"))
  (check-true (string-contains? markdown "| 1 | "))
  (check-true (string-contains? markdown (format "jig session_show session=~a" signed-id)))
  ;; A pipe or a newline in an answer would break the table: both are flattened.
  (define table-run (ok-value "session_open" (hash "holder" "person")))
  (define table-id (hash-ref table-run "id"))
  (ok-value "session_act" (hash "session" table-id "op" "tools_list"))
  (ok-value "session_note" (hash "session" table-id "text" "a | b" "anchors" "1"))
  (define table-path (build-path root "exports" "named.md"))
  (define named (ok-value "session_export" (hash "session" table-id
                                                 "path" (path->string table-path))))
  (check-equal? (hash-ref named "path") (path->string table-path))
  (define table-md (file->string table-path))
  (check-true (string-contains? table-md "a | b"))
  (check-false (string-contains? table-md "| a | b |"))
  ;; Nothing invented for a run that has nothing: the sections still appear.
  (check-true (string-contains? table-md "## Evidence"))
  (check-true (string-contains? table-md "| id | cited by |"))
  ;; The file is UTF-8 whatever the console is: it is read on other machines.
  (check-true (string-contains? table-md "·"))
  (check-equal? (error-code "session_export" (hash "session" "s-no-such-run")) "session-unknown")

  ;; ---- a stray run can be taken back ---------------------------------------

  ;; A run being written into cannot vanish under the agent; a signed run
  ;; cannot vanish at all. What is left - closed and unsigned - can go.
  (define stray (ok-value "session_open" (hash "holder" "person")))
  (define stray-id (hash-ref stray "id"))
  (check-equal? (error-code "session_remove" (hash "session" stray-id)) "session-open")
  (ok-value "session_act" (hash "session" stray-id "op" "tools_list"))
  (ok-value "session_close" (hash "session" stray-id "decision" "undecided"))
  (define stray-path (string->path (hash-ref stray "path")))
  (check-true (file-exists? stray-path))
  (check-equal? (hash-ref (ok-value "session_remove" (hash "session" stray-id)) "removed") #t)
  (check-false (file-exists? stray-path))
  (check-equal? (error-code "session_show" (hash "session" stray-id)) "session-unknown")
  (define listed (hash-ref (ok-value "session_list" (hash)) "sessions"))
  (check-false (for/or ([s (in-list listed)]) (equal? (hash-ref s "id") stray-id)))
  (check-equal? (error-code "session_remove" (hash "session" signed-id)) "session-sealed")
  (check-equal? (error-code "session_remove" (hash "session" "s-no-such-run")) "session-unknown")

  ;; A timeout is unknown, not fail: the deadline ran out, the target did not
  ;; answer the question.
  (check-equal? (verdict-label (verdict-of-error-code "err-ccs-timeout" "waited")) "unknown")
  (check-equal? (verdict-label (verdict-of-error-code "err-ccs-target" "no target")) "fail")
  (check-equal? (verdict-reason (verdict-of-error-code "err-ccs-target")) "target.not-connected"))

(delete-directory/files root #:must-exist? #f)
