#lang racket/base
(require rackunit
         racket/tcp
         "../shared/engine/thrift.rkt")

;; A callback service with the shapes the C-SPY backend calls: scalars,
;; strings, nested structs, bool results, void and an error.
(define server
  (thrift-serve
   (lambda (method args)
     (case method
       [(isAlive) 'void]
       [(messageBox) (list 'i32 1)]
       [(handlesAliasStorage) (list 'bool #f)]
       [(loadAliases) (list 'map (tmap 'string 'string '()))]
       [(many) (list 'list (tlist 'i32 (list (i32 1) (i32 2))))]
       [(echo) (list 'string (cdar args))]
       [(struct) (list 'struct (tstruct (list (cons 1 "abc") (cons 2 (i32 7)))))]
       [(boom) (raise (exn:fail "handler failed" (current-continuation-marks)))]
       [else (raise "no such method")]))))

(define port (thrift-server-port server))

(check-equal? (thrift-call "127.0.0.1" port "isAlive" '() #:result-type 'void) '(ok #f))
(check-equal? (thrift-call "127.0.0.1" port "messageBox" '() #:result-type 'i32) '(ok 1))
(check-equal? (thrift-call "127.0.0.1" port "handlesAliasStorage" '() #:result-type 'bool) '(ok #f))
(check-equal? (thrift-call "127.0.0.1" port "loadAliases" '() #:result-type 'map) '(ok ()))
(check-equal? (thrift-call "127.0.0.1" port "many" '() #:result-type '(list i32)) '(ok (1 2)))
(check-equal? (thrift-call "127.0.0.1" port "echo" (list (cons 1 "hello") (cons 2 (i32 42)))
                            #:result-type 'string)
              '(ok "hello"))
(define nested
  (thrift-call "127.0.0.1" port "struct" '()
               #:result-type (hash 1 '(a . string) 2 '(b . i32))))
(check-equal? (car nested) 'ok)
(check-equal? (hash-ref (cadr nested) 'a) "abc")
(check-equal? (hash-ref (cadr nested) 'b) 7)
(check-equal? (car (thrift-call "127.0.0.1" port "boom" '())) 'error)

;; A struct argument arrives as (field-id . value) pairs in wire order.
(define seen (box #f))
(define server2 (thrift-serve (lambda (method args) (set-box! seen args) 'void)))
(define port2 (thrift-server-port server2))
(thrift-call "127.0.0.1" port2 "post"
             (list (cons 1 (i32 3)) (cons 2 "note") (cons 3 (tlist 'string '("a" "b"))))
             #:result-type 'void)
(sync (system-idle-evt))
(check-equal? (map car (unbox seen)) '(1 2 3))
(check-equal? (cdr (assoc 2 (unbox seen))) #"note")
(check-equal? (map bytes->string/utf-8 (cdr (assoc 3 (unbox seen)))) '("a" "b"))

;; A oneway message (message type 4) reaches the handler and gets no
;; reply; the connection just moves on to the next message.
(define oneway-seen (box #f))
(define server3 (thrift-serve (lambda (method args) (set-box! oneway-seen (cons method args)) 'void)))
(define port3 (thrift-server-port server3))
(define message (bytes-copy (thrift-encode-call "postDebugEvent" (list (cons 1 (i32 0)) (cons 2 "stopped")))))
(bytes-set! message 3 4)
(define-values (in3 out3) (tcp-connect "127.0.0.1" port3))
(write-bytes message out3)
(flush-output out3)
(sync (system-idle-evt))
(check-equal? (car (unbox oneway-seen)) 'postDebugEvent)
(check-equal? (cdr (assoc 1 (cdr (unbox oneway-seen)))) 0)
(check-equal? (bytes->string/utf-8 (cdr (assoc 2 (cdr (unbox oneway-seen))))) "stopped")
(close-input-port in3)
(close-output-port out3)

;; The bytes IAR's own Python client (thriftpy2) sends for
;; Frontend.createProgressBar: bool fields are type 2 followed by their
;; value byte, and i64 fields are 8 bytes wide.
(define (hex->bytes text)
  (list->bytes (for/list ([i (in-range 0 (string-length text) 2)])
                (string->number (substring text i (+ i 2)) 16))))
(define create-progress-bar
  (hex->bytes
   (string-append
    "800100010000001163726561746550726f677265737342617200000000"
    "0b0001000000076c6f6164696e670b000200000001630a00030000000000000000"
    "0a00040000000000000064020005010200060000")))
(define progress-in (open-input-bytes create-progress-bar))
(define-values (ptype pname pseq) (read-message-begin progress-in))
(check-equal? pname "createProgressBar")
(check-equal? (read-value progress-in struct-type)
              '((1 . #"loading") (2 . #"c") (3 . 0) (4 . 100) (5 . #t) (6 . #f)))


;; Connection failures and deadlines are exn:fail:thrift, not crashes.
(check-exn exn:fail:thrift? (lambda () (thrift-call "127.0.0.1" 1 "isAlive" '())))
(define slow (thrift-serve (lambda (m a) (sleep 5) 'void)))
(check-exn exn:fail:thrift?
           (lambda () (thrift-call "127.0.0.1" (thrift-server-port slow) "isAlive" '() #:deadline 0.3)))
(thrift-serve-stop server)
(thrift-serve-stop server2)
(thrift-serve-stop server3)
(thrift-serve-stop slow)
(displayln "thrift ok")
