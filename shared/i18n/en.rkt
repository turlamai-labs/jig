#lang racket/base
;; English strings. Keys are stable identifiers shared by the UI, the
;; engine errors and the agent faces. Mirror every key in zh.rkt.

(provide strings)

(define strings
  (hasheq
   ;; ---- app ----
   'app-name "Jig"
   'tagline "One way to build, flash and inspect a target — whatever the vendor tool"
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

   ;; ---- tools ----
   'section-tools "Toolchains on this computer"
   'note-tools "Jig drives the vendor tools you already have. Each row shows whether the tool is installed here and which systems it exists on."
   'label-found "Found"
   'label-not-found "Not found"
   'label-platforms "Runs on"
   'label-kind "Role"
   'kind-ide "IDE"
   'kind-toolchain "Toolchain"
   'kind-probe "Debug probe"
   'platform-windows "Windows"
   'platform-macos "macOS"
   'platform-linux "Linux"

   ;; ---- CCS ----
   'section-ccs "Code Composer Studio"
   'label-ccs-service "IDE debug service"
   'phrase-service-up "Running on port ~a."
   'phrase-service-down "Not running. Open Code Composer Studio and enable its AI assistant integration once (Help > Get Started with AI); the service starts with the IDE."
   'label-ccs-headless-build "Headless build"
   'label-ccs-flash "Flash loader"
   'label-log "IDE log"
   'phrase-not-installed "Code Composer Studio is not installed on this computer."

   ;; ---- workbench ----
   'note-slice "This first slice drives Code Composer Studio. The formal workbench is being designed; every action here runs the same operation an agent runs."
   'action-refresh "Refresh"
   'section-actions "Actions"
   'action-build "Build project"
   'label-project "Project folder"
   'label-configuration "Configuration"
   'action-flash "Flash image"
   'label-ccxml "Target configuration (.ccxml)"
   'label-image "Image (.out, .hex, .bin)"
   'action-debug "Start debug session"
   'label-workspace "Workspace folder"
   'label-configuration-name "Launch configuration name"
   'section-sessions "Debug sessions"
   'note-no-sessions "No debug session is open."
   'section-result "Result"
   'action-log-tail "Show IDE log"
   'label-toolpath "Installed at"
   'label-toolversion "Version"
   'status-working "Working…"
   'label-ops "All operations"
   'note-ops "Pick an operation to see its parameters; run it to see the raw answer."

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
   'err-internal "An unexpected error occurred."
   'err-unknown-op "There is no operation with this name."))
