#lang racket/base
;; Jig desktop API — the typed glaze routes (glaze.rktd is the schema
;; module) over the same operation table the command line and the MCP
;; server use (shared/engine/ops.rkt). The UI calls `api/op` with an
;; operation name and its parameters; the answer is `{ok, result}` or
;; `{ok: #f, code, message, detail}` — the detail carries what the
;; operation found (paths, log lines), which the UI shows as-is.
;;
;; Every string-bearing route takes `lang` ("en" | "zh"); string tables
;; live in ../i18n.

(require glaze
         glaze/api-macros
         glaze/types
         keel/error
         keel/operation
         keel/schema
         keel/value
         "../../app/version.rkt"
         "../i18n/en.rkt"
         (prefix-in zh: "../i18n/zh.rkt")
         (only-in "updater.rkt" update-check! update-download! update-state)
         "ops.rkt")

(provide ops-value api
         jig-app-id
         app-version
         run-operation)

(define jig-app-id "com.turlamai.jig")

;; ---- string tables ----------------------------------------------------------

(define en-strings strings)
(define zh-strings zh:strings)

(define (strings-for lang)
  (if (equal? lang "zh") zh-strings en-strings))

(define (norm-lang lang)
  (if (equal? lang "zh") "zh" "en"))

;; Localized sentence for an update state snapshot.
(define (update-phrase lang st)
  (define key
    (case (hash-ref st 'phase "idle")
      [("available") 'update-available]
      [("up-to-date") 'update-up-to-date]
      [("checking") 'update-checking]
      [("downloading") 'update-downloading]
      [("downloaded") 'update-downloaded]
      [("cancelled") 'update-cancelled]
      [("error") 'update-error]
      [else 'update-idle]))
  (define text (hash-ref (strings-for lang) key (hash-ref en-strings key (symbol->string key))))
  (define version (hash-ref st 'availableVersion #f))
  (if (and version (string? version) (regexp-match? #px"~a" text))
      (format text version)
      text))

;; ---- the operation face --------------------------------------------------------

;; JSON values carry symbol keys (jsexpr); keel answers come with string
;; keys, so they are re-keyed here.
(define (symbol-keys v)
  (cond
    [(hash? v) (for/hasheq ([(k x) (in-hash v)]) (values (string->symbol (format "~a" k)) (symbol-keys x)))]
    [(list? v) (map symbol-keys v)]
    [else v]))

;; A route body arrives as a jsexpr, whose object keys are symbols; the
;; operation table names its parameters with strings. Re-key the top level so
;; a page call means the same thing as the CLI call.
(define (string-keys v)
  (if (hash? v)
      (for/hash ([(k x) (in-hash v)]) (values (format "~a" k) x))
      v))

;; Run one operation of the table by name. An unknown name is a usage
;; error of the caller, so it answers the stable err-arg code instead of
;; raising through the route.
(define (run-operation name params)
  (define named (string-keys params))
  (define result
    (if (hash-has-key? (operation-table-operations jig-operations) name)
        (call-operation jig-operations name named)
        (call-result #f (make-app-error "err-arg" (format "unknown operation: ~a" name) (hasheq)))))
  (if (call-result-ok? result)
      (hasheq 'ok #t 'result (symbol-keys (call-result-value result)))
      (let ([err (call-result-value result)])
        (hasheq 'ok #f
                'code (app-error-code err)
                'message (app-error-message err)
                'detail (symbol-keys (app-error-data err))))))

;; The operation table as the UI and agents see it: for each operation its
;; name, description, permission and parameters (name, type, required).
;; The op picker renders from this, so the desktop cannot drift from the
;; CLI and the MCP server.
(define (operations->app-value table)
  (define schema (operation-table-schema table))
  (for/list ([(name operation) (in-hash (operation-table-operations table))])
    (hasheq 'name name
            'description (operation-description operation)
            'permission (symbol->string (operation-permission operation))
            'parameters
            (for/list ([parameter (in-list (schema-command-parameters (operation-command operation)))])
              (define type (schema-parameter-type parameter))
              (hasheq 'name (schema-parameter-name parameter)
                      'type (symbol-keys (schema-type->app-value type))
                      'required (not (optional-type? type)))))))

(define ops-value (operations->app-value jig-operations))

;; ---- typed routes ----------------------------------------------------------------

(define-api-routes api
  [(GET "api/health" #:returns (grecord "Health" "ok" GString
                                         "version" GString))
   (health)
   (hasheq 'ok "ok" 'version app-version)]

  [(POST "api/app/meta" #:returns GValue)
   (app-meta [lang GString "en"])
   (hasheq 'ok #t 'name "Jig" 'version app-version)]

  [(POST "api/app/update-check" #:returns GValue)
   (app-update-check [lang GString "en"])
   (let ([st (update-check! app-version)])
     (hasheq 'ok #t 'state st 'phrase (update-phrase (norm-lang lang) st)))]

  [(POST "api/app/update-download" #:returns GValue)
   (app-update-download [lang GString "en"])
   (let ([st (update-download! app-version)])
     (hasheq 'ok #t 'state st 'phrase (update-phrase (norm-lang lang) st)))]

  [(POST "api/app/update-state" #:returns GValue)
   (app-update-state [lang GString "en"])
   (let ([st (update-state app-version)])
     (hasheq 'ok #t 'state st 'phrase (update-phrase (norm-lang lang) st)))]

  [(POST "api/i18n/strings" #:returns GValue)
   (i18n-strings [lang GString "en"])
   (strings-for (norm-lang lang))]

  [(POST "api/ops" #:returns GValue)
   (ops [lang GString "en"])
   (hasheq 'ok #t 'ops ops-value)]

  ;; The one operation route: name + parameters as the CLI takes them.
  [(POST "api/op" #:returns GValue)
   (op [name GString] [params GValue 'null] [lang GString "en"])
   (run-operation name (if (hash? params) params (hash)))])
