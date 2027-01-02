#lang racket/base
;; The serial line, read as evidence.
;;
;; Two sources, one answer shape: a live port, read through the platform's own
;; reader (Racket has no serial-port API), and a capture file that a terminal
;; program is already writing -- the case a bench usually has, and the case a
;; machine without a target can be tested on.
;;
;; What comes back is what the target actually said, with the byte offset that
;; lets the next call continue where this one stopped. A capture that found
;; nothing is not a failure: the port opened and the line stayed quiet, which
;; is a fact about the target (`serial.quiet`, `unknown`), not about Jig.

(require file/glob
         racket/date
         racket/file
         racket/format
         racket/list
         racket/port
         racket/string
         "errors.rkt"
         "process.rkt")

(provide serial-ports
         current-port-list
         port-command
         serial-capture
         serial-summary)

;; ---- which reader this computer has --------------------------------------------

;; A bare name is not enough: Racket's subprocess does not search PATH here, so
;; the reader is found once by its absolute path and every call uses that.
(define (reader-for os)
  (find-executable-path (if (eq? os 'windows) "powershell.exe" "sh")))

(define (reader-program)
  (reader-for (system-type)))

;; ---- which ports this computer has ------------------------------------------

(define (clean-names text)
  (for/list ([line (in-list (string-split text "\r\n"))]
             #:when (non-empty-string? (string-trim line)))
    (string-trim line)))

;; Windows answers from .NET, everything else from the device nodes the kernel
;; makes. A laptop with no adapter answers nothing, which is not a failure.
(define (serial-ports)
  (define names
    (case (system-type)
      [(windows)
       (define sh (reader-program))
       (define r (and sh ((current-run-process)
                          (list (path->string sh) "-NoProfile" "-NonInteractive" "-Command"
                                "[System.IO.Ports.SerialPort]::GetPortNames()")
                          20)))
       (if (and r (equal? (hash-ref r 'exit) 0)) (clean-names (hash-ref r 'stdout)) '())]
      [else
       (for*/list ([pattern (in-list (list "/dev/ttyUSB[0-9]*"
                                           "/dev/ttyACM[0-9]*"
                                           "/dev/ttyS[0-9]*"))]
                   [p (in-list (glob pattern))]
                   #:when (file-exists? p))
         (path->string p))]))
  (sort (remove-duplicates names) string<?))

;; Which ports exist is the platform's answer; the tests and tools replace it,
;; the same way they replace the process runner, so a machine with no target can
;; still exercise the port path without pretending a port is there.
(define current-port-list (make-parameter serial-ports))

;; ---- reading a live port ------------------------------------------------------

;; A port is read by a child process, so a wedged driver can always be killed:
;; the Windows script drains whatever arrived and prints it; on Unix `stty`
;; sets the line parameters and `cat` reads until the read timeout goes quiet.
(define (port-command port baud seconds [os (system-type)])
  (define sh (reader-for os))
  (unless sh (raise-jig-error 'err-serial-open-failed "no serial reader on this computer"))
  (case os
    [(windows)
     (list (path->string sh) "-NoProfile" "-NonInteractive" "-Command"
           (format (string-append "$ErrorActionPreference='Stop';"
                                  "$p=New-Object System.IO.Ports.SerialPort('~a',~a,'None',8,'One');"
                                  "try{$p.Open();"
                                  "$end=[DateTime]::UtcNow.AddSeconds(~a);"
                                  "$sb=New-Object System.Text.StringBuilder;"
                                  "while([DateTime]::UtcNow -lt $end){"
                                  "$c=$p.ReadExisting();if($c){[void]$sb.Append($c)};"
                                  "Start-Sleep -Milliseconds 40};"
                                  "[Console]::Out.Write($sb.ToString())}"
                                  "finally{if($p.IsOpen){$p.Close()}}")
                   port baud seconds))]
    [else
     (list (path->string sh) "-c"
           (format "stty -F ~a ~a raw -echo min 0 time ~a 2>/dev/null; cat ~a"
                   port baud (min 250 (max 1 (* 10 seconds))) port))]))

(define (read-port port baud seconds)
  (unless (member port ((current-port-list)))
    (raise-jig-error 'err-serial-no-port port))
  (define r ((current-run-process) (port-command port baud seconds) (+ seconds 10)))
  (define text (hash-ref r 'stdout))
  (define err (string-trim (hash-ref r 'stderr)))
  ;; A reader that printed nothing and complained did not open the port; which
  ;; complaint it was is in the detail, not parsed into a separate reason.
  (when (and (equal? text "") (non-empty-string? err))
    (raise-jig-error 'err-serial-open-failed
                     (if (> (string-length err) 400) (substring err 0 400) err)))
  text)

;; ---- reading a capture file ---------------------------------------------------

(define (read-file-since path since)
  (define all (file->bytes path))
  (define start (if (and (exact-integer? since) (<= 0 since (bytes-length all))) since 0))
  (values (subbytes all start (bytes-length all)) start (bytes-length all)))

;; ---- the one answer ------------------------------------------------------------

(define (pad2 n) (if (< n 10) (format "0~a" n) (format "~a" n)))

(define (stamp-from-seconds seconds)
  (define d (seconds->date seconds #f))
  (format "~a-~a-~a ~a:~a:~a"
          (date-year d) (pad2 (date-month d)) (pad2 (date-day d))
          (pad2 (date-hour d)) (pad2 (date-minute d)) (pad2 (date-second d))))

(define (split-lines text [keep 40])
  ;; A capture file may start with a byte-order mark; it is not a character the
  ;; target sent, so it never reaches the timeline.
  (define clean (if (string-prefix? text "\uFEFF") (substring text 1) text))
  (define all (for/list ([line (in-list (string-split clean "\n"))])
                (string-trim line #:left? #f #:right? #t #:repeat? #t)))
  (define kept (if (and keep (> (length all) keep)) (take-right all keep) all))
  (values kept (- (length all) (length kept))))

;; A capture answers: what arrived, from where, and where to continue from.
(define (serial-capture #:port [port #f] #:path [path #f] #:baud [baud 115200]
                        #:seconds [seconds 2] #:since [since 0] #:lines [lines 40])
  (define (answer source text [at #f] [next #f] [over #f])
    (define-values (kept dropped) (split-lines text lines))
    (hash 'kind "serial"
          'source source
          'baud (if port baud 0)
          'bytes (bytes-length (string->bytes/utf-8 text))
          'since (if path (or over 0) 0)
          'next (if path (or next 0) 0)
          'dropped dropped
          'lines (for/list ([line (in-list kept)])
                   (if at (hash 'at at 'text line) (hash 'text line)))
          'text text))
  (cond
    [(and port path) (raise-jig-error 'err-arg "give port or path, not both")]
    [port
     (define text (read-port port baud seconds))
     (when (equal? text "")
       (raise-jig-error 'err-serial-quiet (format "~a stayed quiet for ~a s" port seconds)))
     (answer port text)]
    [path
     (unless (file-exists? path) (raise-jig-error 'err-path-missing path))
     (define-values (fresh start end) (read-file-since path since))
     (when (zero? (bytes-length fresh))
       (raise-jig-error 'err-serial-quiet
                        (format "~a has nothing after byte ~a" path start)))
     (answer path (bytes->string/utf-8 fresh #\?)
             (stamp-from-seconds (file-or-directory-modify-seconds path)) end start)]
    [else (raise-jig-error 'err-arg "give port or path")]))

;; The timeline's one line for a capture: how much came back and where it ended.
;; The port or file is in the row's call when the row is opened; what a reader
;; scanning the run needs is the count and the last thing the target said.
(define (clip text width)
  (if (> (string-length text) width)
      (string-append (substring text 0 width) "...")
      text))

(define (serial-summary value)
  (and (hash? value)
       (equal? (hash-ref value "kind" #f) "serial")
       (let* ([lines (hash-ref value "lines" '())]
              [last-text (and (pair? lines) (hash-ref (last lines) "text" ""))])
         (format "~a line(s), ~a bytes~a"
                 (length lines)
                 (hash-ref value "bytes" 0)
                 (if (and last-text (non-empty-string? last-text))
                     (format ": ~a" (clip last-text 52))
                     "")))))
