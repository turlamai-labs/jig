#lang racket/base
;; Tool discovery: which vendor toolchains this machine has, where, and on
;; which hosts each tool exists at all. The host table is a fact table
;; (checked 2026-12 against the vendors' own pages, see
;; docs/TOOLCHAIN-HOSTS.md); `path` is what this machine actually shows.

(require racket/file
         racket/format
         racket/list
         racket/string
         "ccs.rkt"
         "paths.rkt"
         "process.rkt")

(provide installed-tools
         known-tools
         locate)

;; `platforms` is the vendor's host support, not this machine's state.
(define known-tools
  (list (hash 'name "ccs" 'vendor "Texas Instruments" 'kind "ide"
              'platforms '("windows" "macos" "linux")
              'note "Code Composer Studio; its debug bridge needs the IDE running once with AI support enabled")
        (hash 'name "iar" 'vendor "IAR" 'kind "ide"
              'platforms '("windows" "linux")
              'note "IAR Embedded Workbench; the cross-platform IDE and cspybat run on Linux and Windows, not macOS")
        (hash 'name "keil" 'vendor "Arm Keil" 'kind "ide"
              'platforms '("windows")
              'note "µVision is Windows-only; MDK v6 workflows run on all three hosts through csolution and Keil Studio")
        (hash 'name "csolution" 'vendor "Arm Keil" 'kind "toolchain"
              'platforms '("windows" "macos" "linux")
              'note "CMSIS-Toolbox command line of MDK v6; cbuild builds, pyOCD downloads")
        (hash 'name "cbuild" 'vendor "Arm Keil" 'kind "toolchain"
              'platforms '("windows" "macos" "linux")
              'note "Build invocation of CMSIS-Toolbox (comes with csolution)")
        (hash 'name "gcc-arm" 'vendor "Arm GNU Toolchain" 'kind "toolchain"
              'platforms '("windows" "macos" "linux")
              'note "arm-none-eabi-gcc")
        (hash 'name "pyocd" 'vendor "pyOCD" 'kind "probe"
              'platforms '("windows" "macos" "linux")
              'note "CMSIS-DAP debug probe tool; loads the cbuild-run file of a csolution target")
        (hash 'name "jlink" 'vendor "SEGGER" 'kind "probe"
              'platforms '("windows" "macos" "linux")
              'note "J-Link Commander")
        (hash 'name "openocd" 'vendor "OpenOCD" 'kind "probe"
              'platforms '("windows" "macos" "linux")
              'note "Open On-Chip Debugger")))

;; Tools that live on PATH.
(define path-tools
  (hash "csolution" "csolution"
        "cbuild" "cbuild"
        "pyocd" "pyocd"
        "gcc-arm" "arm-none-eabi-gcc"
        "openocd" "openocd"
        "jlink" "JLinkExe"
        "iar" "iarbuild"))

;; Every `<base>/<ewarm*>/common/bin/iarbuild` under the IAR install bases.
(define (iar-candidates)
  (for*/list ([base (in-list '("C:/iar" "/opt/iarsystems" "/Applications/IAR Systems"))]
              [install (in-list (dirs-under base "ewarm"))])
    (list (build-path install "common" "bin" "iarbuild.exe")
          (build-path install "common" "bin" "iarbuild"))))

;; Every `<base>/<JLink*>/JLink` under the SEGGER install bases.
(define (jlink-candidates)
  (for*/list ([base (in-list '("C:/Program Files/SEGGER" "/Applications/SEGGER"))]
              [install (in-list (dirs-under base "jlink"))])
    (list (build-path install "JLink.exe")
          (build-path install "JLink"))))

;; Where a tool keeps its entry point on this machine, or #f.
(define (locate name)
  (define found
    (case (string->symbol name)
      [(ccs) (or (ccs-server-cli) (ccs-dslite))]
      [(iar) (or (first-existing (flatten (iar-candidates)))
                 (find-executable-path "iarbuild.exe")
                 (find-executable-path "iarbuild"))]
      [(keil) (first-existing (list "C:/Keil_v5/UV4/UV4.exe" "C:/Keil_v6/UV4/UV4.exe"))]
      [(jlink) (or (first-existing (flatten (jlink-candidates)))
                   (find-executable-path "JLinkExe"))]
      [else (and (hash-ref path-tools name #f)
                 (find-executable-path (hash-ref path-tools name)))]))
  (and found (path->string (simplify-path (path->complete-path found)))))

;; Version string of a tool: the version in its install directory name
;; (IDEs), else the first line of `<tool> --version`.
(define (tool-version name path)
  (with-handlers ([exn:fail? (lambda (_) #f)])
    (case (string->symbol name)
      [(ccs iar keil)
       (define m (regexp-match #px"\\d+(?:[._]\\d+)*" path))
       (and m (car m))]
      [else
       (define result ((current-run-process) (list path "--version") 20))
       (and (exact-integer? (hash-ref result 'exit #f)) (zero? (hash-ref result 'exit))
            (let ([line (car (filter non-empty-string?
                                     (string-split (string-append (hash-ref result 'stdout "")
                                                                   (hash-ref result 'stderr ""))
                                                  "\n")))])
              (string-trim (if (> (string-length line) 120) (substring line 0 120) line))))])))

;; Answer the tool table as it stands on this machine.
(define (installed-tools)
  (for/list ([tool (in-list known-tools)])
    (define name (hash-ref tool 'name))
    (define found (locate name))
    (hash 'name name
          'vendor (hash-ref tool 'vendor)
          'kind (hash-ref tool 'kind)
          'platforms (hash-ref tool 'platforms)
          'note (hash-ref tool 'note)
          'path found
          'version (and found (tool-version name found)))))
