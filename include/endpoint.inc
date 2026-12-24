; Declarative API endpoints (see app/endpoint.asm). A route is a description:
; who may call it, which body members and query parameters it takes, and the
; statements it runs, in one transaction.
;
; Every statement takes exactly one parameter, $1, a JSON object:
;   p     the path parameter          uid, uname, role   the signed-in user
;   b     the declared body members   q   the declared query parameters
;   id    a new id (X_ID)             hash  of b.password (X_HASH)
;   fr    the files route, without a trailing "/"
;   rr    the file requests route
;   cfg   numeric settings (see cfg_table in app/endpoint.asm)
;   token (X_TOKEN), code (X_CODE), expires (X_EXPIRY)
; A K_VERIFY routine gets the parsed body and returns 0, or the refusal's
; issues as JSON text in (rax, rdx), which is answered with 1022.
; A check row may carry that as a fourth column.
; A K_CALL routine gets (new id, 24) and returns the reply in (rax, rdx), or 0
; to keep the one the statements made.

%ifndef ENDPOINT_INC
%define ENDPOINT_INC

%include "app.inc"

; who may call
%define A_NONE      0
%define A_USER      1
%define A_ADMIN     2
%define A_SUPER     3
%define A_MASK      0xff
%define RL(seconds) ((seconds) << 16)   ; one request a window (app/ratelimit.asm)
%define X_ID        0x100
%define X_HASH      0x200
%define X_TOKEN     0x400         ; "token": a new API token
%define X_CODE      0x800         ; "code": a new invite code
%define X_EXPIRY    0x1000        ; "expires": b.expiresAt as milliseconds, if it is a time
%define X_CLIENT    0x2000        ; the x-zipline-client header must be valid
%define X_TEXT      0x4000        ; the reply is plain text
%define X_RAWBODY   0x8000        ; "b" is the whole body

; body member types, and what else they must be
%define T_STR       1
%define T_BOOL      2
%define T_NUM       3
%define T_STRARR    4
%define T_ANY       5
%define T_OBJ       6
%define T_MASK      0x0f
%define F_REQ       0x10
%define F_NULL      0x20          ; null is also accepted
%define F_TRIM      0x40          ; strings: trimmed first
%define F_NONEMPTY  0x80          ; strings and arrays

; entry kinds
%define K_END       0
%define K_FIELD     1
%define K_QUERY     2
%define K_CHECK     3             ; a row with a code is an error: (code, message, status)
%define K_EXEC      4
%define K_REPLY     5             ; column 0 of the first row is the response
%define K_UNLINK    6             ; column 0 names stored files to delete afterwards
%define K_CALL      7             ; a routine run after the commit
%define K_VERIFY    8             ; a routine that may refuse or rewrite the body

; ENDPOINT name, flags, "log message"
%macro ENDPOINT 2-3 ''
section .rodata
%%log: db %3
%%loglen equ $ - %%log
section .data
align 8
%%desc:
    dq %2, %%log, %%loglen
section .text
global %1
%1:
    lea rdx, [%%desc]
    jmp endpoint_run
section .data
%endmacro

%macro FIELD 2
section .rodata
%%n: db %1
%%len equ $ - %%n
section .data
    dq K_FIELD, %%n, %%len | ((%2) << 32)
%endmacro

%macro QUERY 1
section .rodata
%%n: db %1
%%len equ $ - %%n
section .data
    dq K_QUERY, %%n, %%len
%endmacro

%macro STEP 2+
section .rodata
%%s: db %2
%%len equ $ - %%s
section .data
    dq %1, %%s, %%len
%endmacro
%define CHECK  STEP K_CHECK,
%define EXEC   STEP K_EXEC,
%define REPLY  STEP K_REPLY,
%define UNLINK STEP K_UNLINK,

%macro VERIFY 1
    dq K_VERIFY, %1, 0
%endmacro

%macro CALL_AFTER 1
    dq K_CALL, %1, 0
%endmacro

%macro END_ENDPOINT 0
    dq K_END, 0, 0
section .text
%endmacro

; ------------------------------------------------------------ SQL shorthands --

%define J      `($1::jsonb)`
%define P      `($1::jsonb->>'p')`
%define ME     `($1::jsonb->>'uid')`
%define ROLE_N `(($1::jsonb->>'role')::int)`
%define NEW_ID `($1::jsonb->>'id')`
%define B(k)    `($1::jsonb->'b'->>'`, k, `')`
%define B_J(k)  `($1::jsonb->'b'->'`, k, `')`
%define HAS(k)  `($1::jsonb->'b' ? '`, k, `')`
%define Q(k)    `($1::jsonb->'q'->>'`, k, `')`
; the strings of an array member
%define B_LIST(k) `(SELECT jsonb_array_elements_text($1::jsonb->'b'->'`, k, `'))`

%define CFG(k) `(($1::jsonb->'cfg'->>'`, k, `')::bigint)`

; whether the caller outranks the role `r` (canInteract), and whether they may
; manage the user in the row `a` (canManage)
%define OUTRANKS(r) `((`, ROLE_N, ` = 2 AND `, r, ` <> 'SUPERADMIN') OR (`, ROLE_N, ` = 1 AND `, r, ` = 'USER'))`
%define MANAGES(a) `(`, a, `."id" = `, ME, ` OR (`, ROLE_N, ` = 2 AND `, a, `."role"::text <> 'SUPERADMIN') `, \
    `OR (`, ROLE_N, ` = 1 AND `, a, `."role"::text = 'USER'))`

; a file's address, from its name in the row f (encodeURIComponent)
%define FILE_URL `(`, J, `->>'fr') || '/' || (SELECT COALESCE(string_agg(CASE WHEN x < 128 AND `, \
    `chr(x) ~ '[A-Za-z0-9_.!~*''()-]' THEN chr(x) ELSE '%' || upper(lpad(to_hex(x), 2, '0')) END, `, \
    `'' ORDER BY i), '') FROM (SELECT i, get_byte(convert_to(f."name", 'UTF8'), i) AS x `, \
    `FROM generate_series(0, octet_length(f."name") - 1) AS i) bytes)`

%define OK_REPLY `SELECT '{"success":true}'::text WHERE $1::jsonb IS NOT NULL`

%endif
