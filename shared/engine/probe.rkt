#lang racket/base
;; Probe adapters: SEGGER J-Link Commander and OpenOCD, for targets that
;; have no vendor IDE behind them (or whose IDE is not on this machine).
;; Every action is one process run: it connects, does its work and
;; disconnects; nothing stays attached to the probe.
;;
;; J-Link Commander runs a command file (JLink.exe -CommanderScript
;; file); the device must be named on the command line or Commander asks
;; for it interactively. OpenOCD's `program` command downloads, verifies,
;; resets and exits in one run.

(require racket/file
         racket/format
         racket/list
         racket/path
         racket/string
         "discover.rkt"
         "errors.rkt"
         "iar.rkt"
         "process.rkt")

(provide jlink-status
         jlink-flash
         jlink-read-memory
         openocd-status
         openocd-flash
         probe-absent?
         current-probe-data-dir)

(define current-probe-data-dir
  (make-parameter (build-path (or (getenv "LOCALAPPDATA") (find-system-path 'temp-dir)) "jig")))

;; The words a probe tool prints when no probe or no target answers.
(define (probe-absent? text)
  (and (string? text)
       (regexp-match? #px"(?i:probe not found|no probe|cannot connect|could not connect|failed to connect|cannot open connection|did not power up|no device found|no j-link found|no jtag device found|target not connected|error connecting)" text)))

;; The executables: $JLINK_EXE / $OPENOCD_EXE override the discovery, so a
;; machine that keeps the tool outside the usual places can name it.
;; The executable: $JLINK_EXE / $OPENOCD_EXE when set (even when it does
;; not exist, so a wrong setting is reported, not silently ignored), else
;; what discovery finds.
(define (jlink-exe) (or (getenv "JLINK_EXE") (locate "jlink")))
(define (openocd-exe) (or (getenv "OPENOCD_EXE") (locate "openocd")))
(define (usable? exe) (and exe (file-exists? (string->path exe))))

(define (jlink-status)
  (define exe (and (usable? (jlink-exe)) (jlink-exe)))
  (hash 'root (and exe (path->string (path-only exe)))
        'commander (and exe #t)
        'flash (and exe #t)
        'read-memory (and exe #t)))

(define (openocd-status)
  (define exe (and (usable? (openocd-exe)) (openocd-exe)))
  (hash 'root (and exe (path->string (path-only exe)))
        'flash (and exe #t)))

;; ---- J-Link Commander -----------------------------------------------------------

(define (require-jlink)
  (unless (usable? (jlink-exe)) (raise-jig-error 'err-probe-missing (jlink-exe))))

(define (non-empty text) (and (string? text) (not (string=? (string-trim text) ""))))

(define (jtag-interface text)
  (define value (string-upcase (if (non-empty text) text "SWD")))
  (unless (member value '("SWD" "JTAG" "ICSP" "SPDIF" "CJTAG" "SPI" "FINE"))
    (raise-jig-error 'err-arg value))
  value)

;; The Commander options before the script: device, interface, speed and
;; an automatic connect, so the script never waits for input.
(define (jlink-options device interface speed)
  (unless (non-empty device) (raise-jig-error 'err-arg "device"))
  (list "-NoGui" "1" "-ExitOnError" "1"
        "-Device" device
        "-If" (jtag-interface interface)
        "-Speed" (number->string (max 1 speed))
        "-AutoConnect" "1"))

;; Run one Commander script. `lines` are the commands after the connect;
;; the script always closes the connection and exits.
(define (run-jlink device interface speed lines [timeout-s 120])
  (require-jlink)
  (define script (build-path (current-probe-data-dir) "jig-jlink.jlink"))
  (make-directory* (path-only script))
  (with-output-to-file script #:exists 'truncate/replace
    (lambda ()
      (for ([line (in-list (append lines '("qc" "exit")))])
        (displayln line))))
  (define result
    ((current-run-process)
     (append (list (jlink-exe)) (jlink-options device interface speed)
             (list "-CommanderScript" (path->string script)))
     timeout-s))
  (define output (string-append (hash-ref result 'stdout) (hash-ref result 'stderr)))
  (when (probe-absent? output)
    (raise-jig-error 'err-probe-target (hash "exit" (hash-ref result 'exit) "output" (string-trim output))))
  (values result output script))

(define (shown text) (string-trim (if (> (string-length text) 4000) (substring text 0 4000) text)))

;; An address as text (0x08000000 or 08000000) as the tools spell it.
(define (hex-address text)
  (define t (string-trim text))
  (if (string-prefix? (string-downcase t) "0x") t (string-append "0x" t)))

;; Download an image with J-Link's flash loader (ELF, HEX, Motorola S-Record
;; or BIN), then reset and let it run. A .bin needs `address`.
(define (existing-file? image)
  (and (or (string? image) (path? image)) (file-exists? (if (string? image) (string->path image) image))))

(define (jlink-flash image [device ""] [interface "SWD"] [speed 4000] [address #f] [timeout-s 300])
  (unless (existing-file? image) (raise-jig-error 'err-path-missing image))
  (define target (path->complete-path image))
  (unless (non-empty device) (raise-jig-error 'err-arg "device"))
  (define load (format "loadfile \"~a\"~a"
                       (path->string target)
                       (if (non-empty address) (format ", ~a" (hex-address address)) "")))
  (define-values (result output _script) (run-jlink device interface speed (list load "r" "g") timeout-s))
  (define ok? (and (exact-integer? (hash-ref result 'exit #f)) (zero? (hash-ref result 'exit))
                   (not (hash-ref result 'timed-out? #f))
                   (regexp-match? #px"(?i:\\bO\\.K\\.|downloaded|verified)" output)
                   (not (regexp-match? #px"(?i:\\berror\\b|failed)" output))))
  (hash 'ok? ok?
        'exit (hash-ref result 'exit)
        'seconds (hash-ref result 'seconds)
        'device device 'interface (jtag-interface interface)
        'image (path->string target)
        'output (shown output)))

;; Read `bytes` bytes at `address` as 32-bit words. Commander prints
;; `20000000 = 12345678 ...` lines; the words are the second column.
(define (jlink-read-memory address [bytes 64] [device ""] [interface "SWD"] [speed 4000] [timeout-s 60])
  (unless (non-empty device) (raise-jig-error 'err-arg "device"))
  (define start (parse-address address))
  (define words-n (max 1 (quotient (+ bytes 3) 4)))
  (define-values (result output _script)
    (run-jlink device interface speed (list (format "mem32 0x~x, ~a" start words-n)) timeout-s))
  (define words
    (for/list ([line (in-list (string-split output "\n"))]
               #:do [(define m (regexp-match #px"^\\s*([0-9A-Fa-f]{8})\\s*=\\s*([0-9A-Fa-f]{8})" line))]
               #:when m)
      (hash 'address (string-append "0x" (string-downcase (cadr m)))
            'value (string-append "0x" (string-downcase (caddr m))))))
  (unless (pair? words)
    (raise-jig-error 'err-probe-target (hash "exit" (hash-ref result 'exit) "output" (string-trim output))))
  (hash 'address (format "0x~x" start)
        'bytes (* 4 (length words))
        'words words
        'seconds (hash-ref result 'seconds)
        'device device
        'output (shown output)))

;; ---- OpenOCD ----------------------------------------------------------------------

(define (require-openocd)
  (unless (usable? (openocd-exe)) (raise-jig-error 'err-probe-missing (openocd-exe))))

;; `interface` and `target` are OpenOCD config file names or paths
;; (interface/jlink.cfg, target/stm32f4x.cfg); `search-dir` is added with
;; -s when the files are not in OpenOCD's own scripts folder.
(define (openocd-flash image interface target [address #f] [search-dir #f] [transport ""] [timeout-s 300])
  (require-openocd)
  (unless (existing-file? image) (raise-jig-error 'err-path-missing image))
  (unless (and (non-empty interface) (non-empty target))
    (raise-jig-error 'err-arg "interface, target"))
  (define image-path (path->string (path->complete-path image)))
  (define program (string-join
                   (append (list "program" (format "\"~a\"" image-path))
                           (if (non-empty address) (list (hex-address address)) '())
                           '("verify" "reset" "exit"))
                   " "))
  (define result
    ((current-run-process)
     (append (list (openocd-exe))
             (if (non-empty search-dir) (list "-s" search-dir) '())
             (list "-f" interface)
             (if (non-empty transport) (list "-c" (format "transport select ~a" (string-trim transport))) '())
             (list "-f" target "-c" program))
     timeout-s))
  (define output (string-append (hash-ref result 'stdout) (hash-ref result 'stderr)))
  (when (probe-absent? output)
    (raise-jig-error 'err-probe-target (hash "exit" (hash-ref result 'exit) "output" (string-trim output))))
  (define exit (and (exact-integer? (hash-ref result 'exit #f)) (hash-ref result 'exit)))
  (define ok? (and exit (zero? exit) (not (hash-ref result 'timed-out? #f))))
  (hash 'ok? ok?
        'exit (hash-ref result 'exit)
        'seconds (hash-ref result 'seconds)
        'interface interface 'target target
        'image image-path
        'output (shown output)))
