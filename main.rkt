#lang racket/base

;; Jig desktop entry: glaze runs the shared engine behind the system
;; WebView. Window behavior stays here; product logic stays in
;; shared/engine/ (see AGENTS.md ownership routing).

(require glaze
         racket/runtime-path
         "shared/engine/main.rkt")

(define-runtime-path public "public")

(module+ main
  (run-app #:public-dir public
           #:api api
           #:title "Jig"
           #:width 1440
           #:height 900
           #:app-id jig-app-id
           #:window-state #t))

(provide api jig-app-id public)
