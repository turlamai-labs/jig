#lang racket/base
;; The three-state answer and the closed reason vocabulary.
;;
;; Every action in Jig answers `verdict` — ok, fail or unknown — with a
;; `reason` key from the table below. The keys are checked in and tested;
;; nothing is parsed out of vendor output at run time, because guessing
;; from text is what makes the tool wrappers unreliable (`docs/ADE.md`).

(require racket/list
         racket/string)

(provide reason-table
         reason-keys
         reason-known?
         reason-label
         reason-next
         reason-of-error-code
         verdict-of-error-code
         ok-verdict
         fail-verdict
         unknown-verdict
         verdict?
         verdict-label
         verdict-reason
         verdict-message
         verdict-next
         verdict-evidence)

;; (reason key, label, the one action that clears it)
(define reason-rows
  '(("ok" "passed" "")
    ("board.unknown" "no such board" "board_list")
    ("board.locked" "board is held" "release it, or wait for the lease to expire")
    ("board.fault" "board marked faulty" "record the repair with board_note, then release")
    ("tool.missing" "toolchain not installed" "tools_list")
    ("probe.busy" "probe already in use" "close the other session, then retry")
    ("probe.not-found" "no probe found" "check the USB cable and the probe driver")
    ("probe.no-target" "probe sees no target" "check target power and the debug ribbon")
    ("license.missing" "license rejected" "check the vendor license, then retry")
    ("ide.not-running" "IDE not running" "open the IDE on that workspace")
    ("ide.workspace-untrusted" "workspace not trusted" "trust the folder once in the IDE")
    ("ide.service-down" "debug service down" "enable the IDE AI service once for that workspace")
    ("ide.launch-failed" "debug session did not start" "read the evidence log lines")
    ("build.errors" "build failed" "open the build log in the evidence")
    ("flash.algo-mismatch" "flash algorithm mismatch" "choose the algorithm that matches the part")
    ("flash.verify-failed" "flash verify failed" "retry, then check the supply and the clock")
    ("flash.image-missing" "no image to flash" "build first")
    ("target.not-connected" "target not connected" "connect the core, then retry")
    ("target.not-halted" "target is running" "pause it, then retry")
    ("memory.unreadable" "memory read failed" "check the address and whether the peripheral is clocked")
    ("breakpoint.not-honored" "breakpoint did not stop" "step instead, or restart and step")
    ("io.stream-absent" "no console stream yet" "the program has not written through it")
    ("deadline.exceeded" "deadline exceeded" "raise timeoutSeconds, or check the probe")
    ("project.settings" "project settings unusable" "open the project once in the IDE")
    ("path.missing" "path does not exist" "check the path")
    ("serial.no-port" "no such serial port" "serial_ports")
    ("serial.open-failed" "serial port would not open" "close whatever holds the port, then retry")
    ("serial.quiet" "nothing arrived on the line" "raise seconds, or check the target's baud")
    ("session.unknown" "no such session" "session_list")
    ("session.closed" "session is closed" "session_open")
    ("session.decision-unstated" "acceptance condition never judged" "close the run with met, not-met or undecided")
    ("session.open" "run is still open" "close the run first")
    ("session.sealed" "run is signed" "open a new run to change the result")
    ("session.self-signed" "signer is the one who closed it" "have someone else review the run")
    ("op.invalid" "bad call" "check the parameters")
    ("op.unsupported" "not supported here" "tools_list")
    ("internal.error" "internal error" "attach the session archive to the report")))

(define reason-table
  (for/hash ([row (in-list reason-rows)])
    (values (first row) (hash 'label (second row) 'next (third row)))))

(define reason-keys (sort (hash-keys reason-table) string<?))

(define (reason-known? key) (and (string? key) (hash-has-key? reason-table key)))

(define (reason-label key)
  (hash-ref (hash-ref reason-table key (hash 'label key)) 'label key))

(define (reason-next key)
  (hash-ref (hash-ref reason-table key (hash 'next "")) 'next ""))

;; The engine's own error codes name a cause the vocabulary already has;
;; this is the only place the two systems meet.
(define error-code->reason
  (hash "err-arg" "op.invalid"
        "err-path-missing" "path.missing"
        "err-ccs-missing" "tool.missing"
        "err-ccs-service" "ide.service-down"
        "err-ccs-timeout" "deadline.exceeded"
        "err-ccs-session" "session.unknown"
        "err-ccs-target" "target.not-connected"
        "err-ccs-launch" "ide.launch-failed"
        "err-iar-missing" "tool.missing"
        "err-iar-settings" "project.settings"
        "err-iar-no-image" "flash.image-missing"
        "err-iar-target" "target.not-connected"
        "err-keil-missing" "tool.missing"
        "err-keil-target" "target.not-connected"
        "err-probe-missing" "probe.not-found"
        "err-probe-target" "probe.no-target"
        "err-serial-no-port" "serial.no-port"
        "err-serial-open-failed" "serial.open-failed"
        "err-serial-quiet" "serial.quiet"
        "err-tool-missing" "tool.missing"
        "board-unknown" "board.unknown"
        "board-locked" "board.locked"
        "board-fault" "board.fault"
        "session-unknown" "session.unknown"
        "session-closed" "session.closed"
        "session-decision-unstated" "session.decision-unstated"
        "session-open" "session.open"
        "session-sealed" "session.sealed"
        "session-self-signed" "session.self-signed"
        "err-internal" "internal.error"))

(define (reason-of-error-code code)
  (hash-ref error-code->reason (format "~a" code) "internal.error"))

;; A call that ran out of time or broke inside Jig never answered the
;; question the action asked, so it is `unknown`, not `fail`: the target may
;; well be fine and the deadline too short (docs/ADE.md).
(define unknown-reasons '("deadline.exceeded" "internal.error" "serial.quiet"))

(define (verdict-of-error-code code [message ""])
  (define reason (reason-of-error-code code))
  (if (member reason unknown-reasons)
      (unknown-verdict reason message)
      (fail-verdict reason message)))

;; ---- the answer ------------------------------------------------------------

(define (make-verdict label reason message next evidence)
  (hash 'verdict label
        'reason reason
        'message (or message "")
        'next (or next "")
        'evidence (or evidence '())))

(define (ok-verdict [message ""] [evidence '()])
  (make-verdict "ok" "ok" message "" evidence))

(define (fail-verdict reason [message ""] [evidence '()])
  (define key (if (reason-known? reason) reason "internal.error"))
  (make-verdict "fail" key message (reason-next key) evidence))

;; `unknown` is a first-class answer, not a failure: the breakpoint that did
;; not stop, the console stream that does not exist yet, a register that
;; came back but whose peripheral was never clocked.
(define (unknown-verdict reason [message ""] [evidence '()])
  (define key (if (reason-known? reason) reason "internal.error"))
  (make-verdict "unknown" key message (reason-next key) evidence))

(define (verdict? v)
  (and (hash? v) (hash-has-key? v 'verdict)))

(define (verdict-label v) (hash-ref v 'verdict "unknown"))
(define (verdict-reason v) (hash-ref v 'reason "internal.error"))
(define (verdict-message v) (hash-ref v 'message ""))
(define (verdict-next v) (hash-ref v 'next ""))
(define (verdict-evidence v) (hash-ref v 'evidence '()))
