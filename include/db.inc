; Structures shared by the PostgreSQL client.

; Where the database is and how to talk to it. Strings are slices.
struc DBCFG
    .host     resq 1          ; name or IPv4 address
    .host_len resq 1
    .port     resq 1
    .user     resq 1
    .user_len resq 1
    .pass     resq 1
    .pass_len resq 1
    .name     resq 1
    .name_len resq 1
    .timeout  resq 1          ; seconds per socket operation
    .tls      resq 1          ; 1 to encrypt
    .verify   resq 1          ; TLS_VERIFY_* (net.inc)
    .rootcert resq 1          ; path of a CA file to trust instead, 0 for none
endstruc

%define PG_BUF 8192
%define PG_MSG_MAX 512

; One connection. After a failed call, .code holds the SQLSTATE when the server
; reported the error (empty otherwise) and .msg says what went wrong.
struc PG
    .fd       resq 1          ; -1 when closed
    .tls      resq 1          ; the TLS state, 0 for a plain connection
    .rpos     resq 1
    .rlen     resq 1
    .wlen     resq 1
    .werr     resq 1          ; first write error since the last flush
    .txn      resq 1          ; 'I' idle, 'T' in a transaction, 'E' failed one
    .code     resb 8          ; 5 characters and NULs
    .msg_len  resq 1
    .msg      resb PG_MSG_MAX
    .rbuf     resb PG_BUF
    .wbuf     resb PG_BUF
endstruc

; A parameterised query and its result.
;   .params is an array of .nparams (pointer, length) pairs; pointer 0 is NULL.
;   Rows are allocated from .arena and linked from .first. Each is
;   { next, .ncols x (pointer, length) } with pointer 0 for NULL.
struc PGQ
    .sql      resq 1
    .sql_len  resq 1
    .params   resq 1
    .nparams  resq 1
    .arena    resq 1
    ; results
    .first    resq 1
    .nrows    resq 1
    .ncols    resq 1
    .affected resq 1          ; the count in the command tag, 0 if none
endstruc

%define ROW_NEXT  0
%define ROW_CELLS 8
%define CELL_SIZE 16

; SCRAM-SHA-256, client side.
%define SCRAM_NONCE_LEN 24
struc SCRAM
    .user      resq 1         ; n= attribute; PostgreSQL ignores it
    .user_len  resq 1
    .nonce     resq 1
    .nonce_len resq 1
    .sig       resb 32        ; the signature the server has to present
    .buf       resb SCRAM_NONCE_LEN + 8
endstruc

%define SCRAM_SERVER_MAX 512
%define SCRAM_CLIENT_MAX 768
