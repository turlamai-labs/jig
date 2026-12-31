#lang racket/base
;; English strings. Keys are stable identifiers shared by the UI, the
;; engine errors and the agent faces. Mirror every key in zh.rkt.

(provide strings)

(define strings
  (hasheq
   ;; ---- app ----
   'app-name "Jig"
   'tagline "The bench for a live target — one archive per run, one verdict per action"
   ;; ---- online update (phrases for api/app/update-* states) ----
   'update-idle "Updates are checked when you open the About panel."
   'update-checking "Checking for updates…"
   'update-available "Jig ~a is available. Download it to install."
   'update-up-to-date "You are on the latest version."
   'update-downloading "Downloading Jig ~a…"
   'update-downloaded "Jig ~a is downloaded. Run the installer to upgrade; your settings are untouched."
   'update-cancelled "The update download was cancelled."
   'update-error "Updates cannot be verified right now. Check your connection and try again later; nothing was installed."
   'action-about "About Jig…"
   'label-version "Version ~a"
   'action-check-updates "Check for updates"
   'action-download-update "Download update"
   'action-close "Close"
   'label-installer "Installer: ~a"
   'action-refresh "Refresh"
   'status-working "Working…"

   ;; ---- verdicts: three states, no fourth ----
   'verdict-ok "ok"
   'verdict-fail "fail"
   'verdict-unknown "unknown"
   'verdict-next "What would settle it"

   ;; ---- boards ----
   'bench-boards "Boards"
   'bench-boards-count "~a of ~a held"
   'bench-boards-empty "No board yet. Add the one on your desk: the label is enough to start, the part and the probe are what make the archive useful a week later."
   'bench-board-label "Label"
   'bench-board-part "Target part"
   'bench-board-probe "Probe"
   'bench-board-serial "Serial port"
   'bench-board-toolchain "Toolchain"
   'bench-board-workspace "Project folder"
   'bench-board-add "Add board"
   'bench-board-free "free"
   'bench-board-held "held by ~a"
   'bench-board-lease "~a min of lease left"
   'bench-board-last "last run ~a"
   'bench-board-release "Release"
   'bench-board-remove "Remove"

   ;; ---- the timeline of one run ----
   'bench-timeline "Timeline"
   'bench-session-open "Open session"
   'bench-session-close "Close session"
   'bench-session-none "No session"
   'bench-session-held "open — board held"
   'bench-session-closed "closed — replay"
   'bench-timeline-empty "No session yet. Open one on a board: every action run here is archived with its verdict, its reason and its evidence, and reads back with no board attached."
   'bench-op "Operation"
   'bench-params "Parameters (JSON)"
   'bench-act "Run action"
   'bench-no-session "Open a session first: an action belongs to a run, not to the window."
   'bench-evidence "Evidence"
   'bench-evidence-title "Evidence ~a"
   'bench-command "Same call from a shell"

   ;; ---- target strip ----
   'bench-target "Target"
   'bench-strip-empty "No live target: nothing is attached to ~a. The archive still reads."
   'bench-strip-toolchain "toolchain ~a"

   ;; ---- the agent column ----
   'bench-agent "Agent"
   'bench-plan "Plan"
   'bench-plan-hint "Written by your agent; Jig stores it and never invents one."
   'bench-note "Conclusion"
   'bench-anchors "Anchors (action numbers)"
   'bench-add-note "Record conclusion"
   'bench-agent-empty "No conclusion recorded for this run. A sentence with no anchor shows as a claim without one, which is the point."

   ;; ---- errors (keys are the stable codes the agent faces report) ----
   'err-arg "The arguments do not name a target or a configuration."
   'err-path-missing "A path that was given does not exist: ~a"
   'err-ccs-missing "A part of Code Composer Studio is missing on this computer: ~a"
   'err-ccs-service "The Code Composer Studio debug service is not reachable."
   'err-ccs-service-hint "Open Code Composer Studio with the workspace that holds the project and enable its AI assistant integration once (Help > Get Started with AI > Apply)."
   'err-ccs-timeout "The Code Composer Studio debug service did not answer in time: ~a"
   'err-ccs-session "No debug session was found in Code Composer Studio."
   'err-ccs-target "Code Composer Studio could not carry out the target operation."
   'err-ccs-launch "The debug session did not start. The IDE log lines written during the attempt explain why."
   'err-iar-missing "A part of IAR Embedded Workbench is missing on this computer: ~a"
   'err-iar-settings "IAR could not prepare the batch debug settings of this project (iarbuild -cspybat_cmds). The detail carries its output."
   'err-iar-no-image "The image the IAR project points to does not exist: ~a. Build the project first, or pass an image."
   'err-iar-target "C-SPY did not carry out the target operation. The detail carries its output."
   'err-keil-missing "Keil µVision is not installed on this computer: ~a"
   'err-keil-target "µVision did not download the image. The detail carries the exit code and output."
   'err-probe-missing "The probe tool is not installed on this computer."
   'err-probe-target "The probe did not reach the target. The detail carries the tool's output."
   'err-tool-missing "A tool this action needs is not installed on this computer."
   'err-internal "An unexpected error occurred."
   'err-unknown-op "There is no operation with this name."))
