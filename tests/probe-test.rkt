#lang racket/base
;; Probe adapters against a fake process: the command the tool receives,
;; the script it runs and how the output is read back.

(require keel/operation
         keel/value
         rackunit
         racket/file
         racket/list
         racket/string
         "../shared/engine/probe.rkt"
         "../shared/engine/process.rkt"
         "../shared/engine/errors.rkt")

(define sandbox (make-temporary-directory "jig-probe-~a"))
(define fake-exe (build-path sandbox "fake.exe"))
(with-output-to-file fake-exe #:exists 'replace (lambda () (void)))

(define saved-jlink (getenv "JLINK_EXE"))
(define saved-openocd (getenv "OPENOCD_EXE"))
(putenv "JLINK_EXE" (path->string fake-exe))
(putenv "OPENOCD_EXE" (path->string fake-exe))
(current-probe-data-dir sandbox)

(define image (build-path sandbox "demo.hex"))
(with-output-to-file image #:exists 'replace (lambda () (displayln ":020000040800F2")))

(define calls '())

;; The fake J-Link Commander answers by the script it was given: a
;; loadfile gets the download lines, mem32 the word lines.
(define (fake-process cmd [timeout 60])
  (set! calls (append calls (list cmd)))
  (define script (and (member "-CommanderScript" cmd)
                      (list-ref cmd (+ 1 (index-of cmd "-CommanderScript")))))
  (cond
    [(and script (string-contains? (file->string (string->path script)) "loadfile"))
     (hash 'exit 0 'stdout "Downloading file...\nO.K.\nVerified O.K.\n" 'stderr "" 'seconds 0.2 'timed-out? #f)]
    [(and script (string-contains? (file->string (string->path script)) "mem32"))
     (hash 'exit 0 'stdout "20000000 = 12345678\n20000008 = DEADBEEF\n" 'stderr "" 'seconds 0.1 'timed-out? #f)]
    [(member "-f" cmd)
     (hash 'exit 0 'stdout "** Programming Started **\n** Verified OK **\n** Programming Finished **\n" 'stderr "" 'seconds 0.5 'timed-out? #f)]
    [else (hash 'exit 1 'stdout "" 'stderr "JLink: Cannot connect to J-Link via USB\n" 'seconds 0.1 'timed-out? #f)]))

(define (fake-absent cmd [timeout 60])
  (hash 'exit 0 'stdout "" 'stderr "Could not connect to target.\n" 'seconds 0.1 'timed-out? #f))

;; ---- status ----------------------------------------------------------------------

(check-true (hash-ref (jlink-status) 'commander))
(check-true (hash-ref (openocd-status) 'flash))

;; ---- J-Link download ---------------------------------------------------------------

(set! calls '())
(define flashed
  (parameterize ([current-run-process fake-process])
    (jlink-flash (path->string image) "STM32F103ZE" "SWD" 4000)))
(check-true (hash-ref flashed 'ok?))
(define flash-cmd (car calls))
(for ([option (in-list '("-Device" "STM32F103ZE" "-If" "SWD" "-AutoConnect" "1" "-ExitOnError" "1"))])
  (check-not-false (member option flash-cmd) option))
(define script-text (file->string (string->path (list-ref flash-cmd (+ 1 (index-of flash-cmd "-CommanderScript"))))))
(check-true (string-contains? script-text "loadfile \""))
(check-true (string-contains? script-text "loadfile \""))
(check-true (string-contains? script-text "\nr\ng\nqc\nexit"))
;; A BIN download names the address the image goes to.
(set! calls '())
(parameterize ([current-run-process fake-process])
  (jlink-flash (path->string image) "STM32F103ZE" "jtag" 1000 "0x08000000"))
(define bin-script (file->string (string->path (list-ref (car calls) (+ 1 (index-of (car calls) "-CommanderScript"))))))
(check-true (string-contains? bin-script ", 0x08000000"))
(check-not-false (member "JTAG" (car calls)))
(check-not-false (member "1000" (car calls)))
;; Without a device Commander would ask for one; Jig refuses before that.
(check-exn exn:fail:jig? (lambda () (jlink-flash (path->string image) "")))
(check-exn exn:fail:jig? (lambda () (jlink-flash (path->string image) "STM32F103ZE" "USB")))
(check-exn exn:fail:jig? (lambda () (jlink-flash (path->string (build-path sandbox "no.hex")) "STM32F103ZE")))
;; No probe: the tool's own words come back.
(check-exn (lambda (e) (and (exn:fail:jig? e) (eq? (exn:fail:jig-key e) 'err-probe-target)))
          (lambda () (parameterize ([current-run-process fake-absent])
                       (jlink-flash (path->string image) "STM32F103ZE"))))

;; ---- J-Link memory read --------------------------------------------------------------

(define memory
  (parameterize ([current-run-process fake-process])
    (jlink-read-memory "0x20000000" 8 "STM32F103ZE")))
(check-equal? (hash-ref memory 'bytes) 8)
(check-equal? (map (lambda (w) (hash-ref w 'value)) (hash-ref memory 'words))
              '("0x12345678" "0xdeadbeef"))
(check-equal? (hash-ref (second (hash-ref memory 'words)) 'address) "0x20000008")
(define mem-script (file->string (string->path (list-ref (last calls) (+ 1 (index-of (last calls) "-CommanderScript"))))))
(check-true (string-contains? mem-script "mem32 0x20000000, 2"))
(check-exn exn:fail:jig? (lambda () (jlink-read-memory "0x20000000" 8 "")))
(check-exn exn:fail:jig? (lambda () (jlink-read-memory "nowhere" 8 "STM32F103ZE")))

;; ---- OpenOCD download ------------------------------------------------------------------

(set! calls '())
(define programmed
  (parameterize ([current-run-process fake-process])
    (openocd-flash (path->string image) "interface/jlink.cfg" "target/stm32f4x.cfg" #f "D:/openocd/scripts" "swd")))
(check-true (hash-ref programmed 'ok?))
(define ocd (car calls))
(check-not-false (member "-s" ocd))
(check-not-false (member "D:/openocd/scripts" ocd))
(check-not-false (member "-f" ocd))
(check-not-false (member "interface/jlink.cfg" ocd))
(check-not-false (member "target/stm32f4x.cfg" ocd))
(check-not-false (member "transport select swd" ocd))
(define program (last ocd))
(check-true (string-contains? program "program \""))
(check-true (string-contains? program " verify reset exit"))
;; A BIN download names its address; no transport line when none is asked.
(set! calls '())
(parameterize ([current-run-process fake-process])
  (openocd-flash (path->string image) "interface/stlink.cfg" "target/stm32f4x.cfg" "0x08000000"))
(define plain (car calls))
(check-true (string-contains? (last plain) " 0x08000000 "))
(check-false (member "transport select" plain))
(check-false (member "-s" plain))
(check-exn exn:fail:jig? (lambda () (openocd-flash (path->string image) "" "target/x.cfg")))
(check-exn exn:fail:jig? (lambda () (openocd-flash (path->string image) "interface/a.cfg" "")))
(check-exn (lambda (e) (and (exn:fail:jig? e) (eq? (exn:fail:jig-key e) 'err-probe-target)))
          (lambda () (parameterize ([current-run-process fake-absent])
                       (openocd-flash (path->string image) "interface/a.cfg" "target/x.cfg"))))

;; A failed download is reported, not raised: the output says why.
(parameterize ([current-run-process (lambda (cmd [timeout 60])
                                      (hash 'exit 1 'stdout "" 'stderr "** Programming Failed **\nError: target voltage may be too low\n" 'seconds 0.3 'timed-out? #f))])
  (define failed (openocd-flash (path->string image) "interface/a.cfg" "target/x.cfg"))
  (check-false (hash-ref failed 'ok?))
  (check-true (string-contains? (hash-ref failed 'output) "target voltage")))

;; ---- the tools themselves may be missing -------------------------------------------------

(if saved-jlink (putenv "JLINK_EXE" saved-jlink) (putenv "JLINK_EXE" "Z:/no/such/JLink.exe"))
(if saved-openocd (putenv "OPENOCD_EXE" saved-openocd) (putenv "OPENOCD_EXE" "Z:/no/such/openocd.exe"))
(parameterize ([current-run-process fake-process])
  (check-false (hash-ref (jlink-status) 'commander))
  (check-exn (lambda (e) (and (exn:fail:jig? e) (eq? (exn:fail:jig-key e) 'err-probe-missing)))
             (lambda () (jlink-flash (path->string image) "STM32F103ZE")))
  (check-exn (lambda (e) (and (exn:fail:jig? e) (eq? (exn:fail:jig-key e) 'err-probe-missing)))
             (lambda () (openocd-flash (path->string image) "interface/a.cfg" "target/x.cfg"))))
