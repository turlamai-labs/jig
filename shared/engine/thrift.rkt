#lang racket/base
;; Minimal Thrift binary protocol over buffered TCP: a client call and a
;; callback server. Only what the IAR C-SPY services use is implemented:
;; strict and non-strict message headers, the binary encoding of every
;; value type, declared exceptions and TApplicationException.
;;
;; Values are encoded with explicit type tags ((i32 5), (list string (..)),
;; (struct ((1 . "x"))) ...) so that a field's width on the wire always
;; matches the IDL the server was generated from; a plain string is a
;; Thrift string, bytes are binary, a boolean is a bool.
;;
;; Decoding is driven by the wire types alone: a struct comes back as a
;; list of (field-id . value) pairs in wire order, strings and binary as
;; bytes; `struct->hash` then names the fields an adapter reads.

(require racket/bytes
         racket/tcp)

(provide thrift-call
         thrift-serve
         thrift-server-port
         thrift-serve-stop
         thrift-encode-call
         struct->hash
         utf8
         i8 i16 i32 i64
         tlist
         tmap
         tstruct
         read-message-begin
         read-value
         struct-type
         exn:fail:thrift?
         (struct-out exn:fail:thrift))

(struct exn:fail:thrift exn:fail (method)
  #:transparent)

;; ---- wire types ---------------------------------------------------------------

(define stop 0)
(define bool-type 2)
(define byte-type 3)
(define double-type 4)
(define i16-type 6)
(define i32-type 8)
(define i64-type 10)
(define string-type 11)
(define struct-type 12)
(define map-type 13)
(define set-type 14)
(define list-type 15)

(define call-type 1)
(define reply-type 2)
(define exception-type 3)
(define oneway-type 4)

(define (type-name->code name)
  (case name
    [(bool) bool-type]
    [(byte i8) byte-type]
    [(double) double-type]
    [(i16) i16-type]
    [(i32) i32-type]
    [(i64) i64-type]
    [(string binary) string-type]
    [(struct) struct-type]
    [(map) map-type]
    [(set) set-type]
    [(list) list-type]
    [else (error 'thrift "unknown type name: ~a" name)]))

(define (tag? v)
  (and (pair? v) (symbol? (car v))
       (memq (car v) '(i8 i16 i32 i64 list set map struct))))

;; Type tags. Integers always carry their width; containers name the
;; element type (i32 string bool struct ...).
(define (i8 v) (list 'i8 v))
(define (i16 v) (list 'i16 v))
(define (i32 v) (list 'i32 v))
(define (i64 v) (list 'i64 v))
(define (tlist element items) (list 'list element items))
(define (tmap key value pairs) (list 'map key value pairs))
(define (tstruct fields) (list 'struct fields))

;; ---- encoding -----------------------------------------------------------------

(define (write-i out size v)
  (write-bytes (integer->integer-bytes v size #t #t) out))

(define (write-string out bstr)
  (write-i out 4 (bytes-length bstr))
  (write-bytes bstr out))

(define (write-field-header out type id)
  (write-byte type out)
  (write-i out 2 id))

(define (value-type v)
  (cond
    [(string? v) string-type]
    [(bytes? v) string-type]
    [(boolean? v) bool-type]
    [(tag? v)
     (case (car v)
       [(i8) byte-type] [(i16) i16-type] [(i32) i32-type] [(i64) i64-type]
       [(list) list-type] [(set) set-type] [(map) map-type] [(struct) struct-type])]
    [else (error 'thrift "cannot encode: ~a" v)]))

;; The field list of a struct value, which may be wrapped in a 'struct tag.
(define (struct-fields v)
  (if (and (pair? v) (eq? (car v) 'struct)) (struct-fields (cadr v)) v))

;; Write `v` as a value of wire type `type` (a plain value for the scalar
;; types, the tagged form for the containers).
(define (write-value out type v)
  (cond
    [(= type bool-type) (write-byte (if v 1 0) out)]
    [(= type byte-type) (write-i out 1 v)]
    [(= type i16-type) (write-i out 2 v)]
    [(= type i32-type) (write-i out 4 v)]
    [(= type i64-type) (write-i out 8 v)]
    [(= type double-type)
     (write-bytes (real->floating-point-bytes v 8 #t) out)]
    [(= type string-type)
     (write-string out (if (bytes? v) v (string->bytes/utf-8 v)))]
    [(= type struct-type)
     (for ([field (in-list (struct-fields v))]) (write-field out (car field) (cdr field)))
     (write-byte stop out)]
    [(= type map-type)
     (define parts (if (and (pair? v) (eq? (car v) 'map)) (cdr v) v))
     (define kt (type-name->code (car parts)))
     (define vt (type-name->code (cadr parts)))
     (write-byte kt out)
     (write-byte vt out)
     (write-i out 4 (length (caddr parts)))
     (for ([pair (in-list (caddr parts))])
       (write-tagged out (car pair))
       (write-tagged out (cdr pair)))]
    [(or (= type set-type) (= type list-type))
     (define et (type-name->code (cadr v)))
     (write-byte et out)
     (write-i out 4 (length (caddr v)))
     (for ([item (in-list (caddr v))])
       (write-tagged out item))]))

;; One struct field. A bool field is written as type 2 followed by its
;; value byte, the form both Apache Thrift and IAR's Python client read;
;; the short form that encodes the value in the type byte is read, not
;; written.
(define (write-field out id v)
  (write-field-header out (value-type v) id)
  (write-tagged out v))

;; Write a value whose type follows from its form.
(define (write-tagged out v)
  (cond
    [(tag? v)
     (case (car v)
       [(i8) (write-value out byte-type (cadr v))]
       [(i16) (write-value out i16-type (cadr v))]
       [(i32) (write-value out i32-type (cadr v))]
       [(i64) (write-value out i64-type (cadr v))]
       [(list set) (write-value out (value-type v) v)]
       [(map) (write-value out map-type v)]
       [(struct) (write-value out struct-type v)])]
    [(boolean? v) (write-value out bool-type v)]
    [else (write-value out (value-type v) v)]))

;; Message header, strict form (version | type, name, seqid).
(define (write-message-begin out type name seqid)
  (write-i out 4 (- (bitwise-ior #x80010000 type) #x100000000))
  (write-string out (string->bytes/utf-8 name))
  (write-i out 4 seqid))

;; ---- decoding -----------------------------------------------------------------

(define (make-thrift-error message)
  (exn:fail:thrift (format "thrift: ~a" message) (current-continuation-marks) 'transport))

(define (read-i in size)
  (define bstr (read-bytes size in))
  (when (or (eof-object? bstr) ((bytes-length bstr) . < . size))
    (raise (make-thrift-error "connection closed mid-message")))
  (integer-bytes->integer bstr #t #t))

(define (read-bytes-n in n)
  (define bstr (read-bytes n in))
  (when (or (eof-object? bstr) ((bytes-length bstr) . < . n))
    (raise (make-thrift-error "connection closed mid-message")))
  bstr)

;; A byte, or the end of the stream.
(define (read-byte* in)
  (define b (read-byte in))
  (when (eof-object? b) (raise (make-thrift-error "connection closed mid-message")))
  b)

(define (read-value in type)
  (cond
    [(= type 1) #t]
    [(= type 2) (= 1 (read-byte* in))]
    [(= type byte-type) (read-i in 1)]
    [(= type i16-type) (read-i in 2)]
    [(= type i32-type) (read-i in 4)]
    [(= type i64-type) (read-i in 8)]
    [(= type double-type)
     (floating-point-bytes->real (read-bytes-n in 8) #t)]
    [(= type string-type)
     (define n (read-i in 4))
     (when (negative? n) (raise (make-thrift-error "negative string length")))
     (read-bytes-n in n)]
    [(= type struct-type)
     (let loop ([fields '()])
       (define type (read-byte* in))
       (cond
         [(= type stop) (reverse fields)]
         ;; A bool field of type 1 is the short form (true, no value
         ;; byte); type 2 is followed by its value byte, as both Apache
         ;; Thrift and IAR's clients write it.
         [(= type 1)
          (define id (read-i in 2))
          (loop (cons (cons id #t) fields))]
         [(= type 2)
          (define id (read-i in 2))
          (define value (= 1 (read-byte* in)))
          (loop (cons (cons id value) fields))]
         [else
          (define id (read-i in 2))
          (define value (read-value in type))
          (loop (cons (cons id value) fields))]))]
    [(= type map-type)
     (define kt (read-byte* in))
     (define vt (read-byte* in))
     (define n (read-i in 4))
     (for/list ([_ (in-range n)])
       (cons (read-value in kt) (read-value in vt)))]
    [(or (= type set-type) (= type list-type))
     (define et (read-byte* in))
     (define n (read-i in 4))
     (for/list ([_ (in-range n)]) (read-value in et))]
    [else (raise (make-thrift-error (format "unknown wire type ~a" type)))]))

;; Message header, strict or non-strict. Returns (type name seqid).
(define (read-message-begin in)
  (define first (read-i in 4))
  (if (negative? first)
      (let* ([type (bitwise-and first #xff)]
             [name (utf8 (read-value in string-type))]
             [seqid (read-i in 4)])
        (values type name seqid))
      (let* ([name (utf8 (read-bytes-n in first))]
             [type (read-byte* in)]
             [seqid (read-i in 4)])
        (values type name seqid))))

;; UTF-8 text; undecodable bytes become '?' so a log line never fails a read.
(define (utf8 bstr)
  (bytes->string/utf-8 bstr #\?))

;; Give the fields of a decoded struct the names of the IDL. `spec` maps
;; field ids to (name . type); 'string decodes bytes, a hash is a nested
;; struct spec, (list t) maps over the elements, 'bytes keeps the bytes.
(define (struct->hash spec fields)
  (define result (make-hash))
  (for ([field (in-list fields)])
    (define entry (hash-ref spec (car field) #f))
    (when entry
      (hash-set! result (car entry) (decode-named (cdr entry) (cdr field)))))
  result)

(define (decode-named type v)
  (cond
    [(eq? type 'string) (if (bytes? v) (utf8 v) v)]
    [(eq? type 'bytes) v]
    [(hash? type) (struct->hash type v)]
    [(and (pair? type) (eq? (car type) 'list)) (map (lambda (x) (decode-named (cadr type) x)) v)]
    [else v]))

;; ---- client -------------------------------------------------------------------

;; Call `method` on the service at host:port with `args` (a list of
;; (field-id . value) pairs) and return one of:
;;   ('ok value)        the success field (0), decoded by `result-type`
;;   ('throw fields)    a declared exception (field 1, in wire order)
;;   ('error message)   TApplicationException raised by the server
;; Raises exn:fail:thrift when the connection fails or the deadline passes.
(define (thrift-call host port method args
                     #:deadline [deadline-s 30.0]
                     #:result-type [result-type 'void])
  (define cust (make-custodian))
  (define result-channel (make-channel))
  (define answer
    (parameterize ([current-custodian cust])
      (with-handlers ([exn:fail? (lambda (e)
                                   (raise (exn:fail:thrift (format "thrift: ~a: ~a" method (exn-message e))
                                                           (current-continuation-marks)
                                                           method)))])
        (define-values (in out) (tcp-connect host port))
        (thread
         (lambda ()
           (with-handlers ([exn:fail? (lambda (e) (channel-put result-channel (list 'exn e)))])
             (write-message-begin out call-type method 0)
             (write-value out struct-type args)
             (flush-output out)
             (define-values (type name _) (read-message-begin in))
             (channel-put
              result-channel
              (cond
                [(= type reply-type)
                 (define fields (read-value in struct-type))
                 (define success (assoc 0 fields))
                 (define exception (assoc 1 fields))
                 (cond
                   [success (list 'ok (decode-named result-type (cdr success)))]
                   [exception (list 'throw (cdr exception))]
                   ;; A void result is an empty struct: nothing to read.
                   [(eq? result-type 'void) (list 'ok #f)]
                   [else (list 'error "missing result")])]
                [(= type exception-type)
                 (define fields (read-value in struct-type))
                 (define message (assoc 1 fields))
                 (list 'error (if message (utf8 (cdr message)) "application exception"))]
                [else (list 'error (format "unexpected message type ~a" type))])))))
        (sync/timeout (max 0.0 deadline-s) result-channel))))
  (custodian-shutdown-all cust)
  (if answer
      answer
      (raise (exn:fail:thrift (format "thrift: ~a: no answer within ~a s" method deadline-s)
                              (current-continuation-marks)
                              method))))

;; The bytes of a call, as `thrift-call` sends them (tests compare
;; them with what the vendor's client sends).
(define (thrift-encode-call method args)
  (define out (open-output-bytes))
  (write-message-begin out call-type method 0)
  (write-value out struct-type args)
  (get-output-bytes out))

;; ---- server -------------------------------------------------------------------

(struct thrift-server (listener port thread)
  #:transparent)

;; Serve `handler` on 127.0.0.1, port 0 (assigned). The handler receives
;; (method args) where args is a list of (field-id . value) pairs and
;; returns one of:
;;   (type-symbol value)  a reply whose success field has that type
;;   'void                an empty reply
;; A raised exception becomes a TApplicationException. One-way calls
;; get no reply.
(define (thrift-serve handler)
  (define listener (tcp-listen 0 5 #f "127.0.0.1"))
  (define port (let-values ([(_local p _remote _remote-port) (tcp-addresses listener #t)]) p))
  (define (answer! out name seqid answer)
    (define tag (if (pair? answer) (car answer) answer))
    (define payload (and (pair? answer) (cadr answer)))
    (cond
      [(eq? tag 'error)
       (write-message-begin out exception-type name seqid)
       (write-field out 1 payload)
       (write-field out 2 (i32 6))
       (write-byte stop out)]
      [(eq? tag 'void)
       (write-message-begin out reply-type name seqid)
       (write-byte stop out)]
      [else
       (write-message-begin out reply-type name seqid)
       (write-field out 0
                    (case tag
                      [(string binary bool double list set map struct) payload]
                      [else (list tag payload)]))
       (write-byte stop out)])
    (flush-output out))
  (define (serve-connection in out)
    ;; A closed connection is the normal end of a client; anything else is
    ;; a bug in this code and goes to stderr.
    (with-handlers ([exn:fail?
                     (lambda (e)
                       (unless (regexp-match? #rx"connection closed" (exn-message e))
                         (eprintf "thrift callback: ~a~n" (exn-message e))))])
      (let loop ()
        (define-values (type name seqid) (read-message-begin in))
        (define args (read-value in struct-type))
        (define answer
          (with-handlers ([exn:fail? (lambda (e) (list 'error (exn-message e)))])
            (handler (string->symbol name) args)))
        ;; A oneway call still reaches the handler; it just gets no reply.
        (unless (= type oneway-type)
          (answer! out name seqid answer))
        (loop))))
  (define accept-loop
    (thread
     (lambda ()
       (let loop ()
         (with-handlers ([exn:fail? (lambda (_) (void))])
           (define-values (in out) (tcp-accept listener))
           (thread (lambda () (serve-connection in out) (close-input-port in) (close-output-port out))))
         (loop)))))
  (thrift-server listener port accept-loop))

;; Stop the server: close the listener; its connections end with it.
(define (thrift-serve-stop server)
  (with-handlers ([exn:fail? (lambda (_) (void))])
    (tcp-close (thrift-server-listener server)))
  (kill-thread (thrift-server-thread server)))
