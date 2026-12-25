; PostgreSQL frontend/backend protocol, version 3.
;
; pg_query is the extended query protocol, so values never become part of the
; SQL. pg_script is the simple protocol and is for SQL fixed at build time.
;
; Internal helpers take the connection in rbx and preserve it.

%include "macros.inc"
%include "structs.inc"
%include "crypto.inc"
%include "db.inc"
%include "net.inc"

extern mem_copy, send_all, arena_alloc, cstr_len
extern dns_resolve, tcp_connect, tls_open, tls_read, tls_write, tls_close
extern tls_error, tls_error_len, store_new, store_add_file, store_free
extern scram_init, scram_first, scram_final, scram_verify

%define BODY_MAX  (16 << 20)        ; largest message accepted
%define MAX_COLS  1664              ; PostgreSQL's own limit

section .rodata
LSTR k_user, {"user", 0}
LSTR k_database, {0, "database", 0}
LSTR k_encoding, {0, "client_encoding", 0, "UTF8", 0, 0}
LSTR mechanism, {"SCRAM-SHA-256", 0}
LSTR msg_connect, "could not connect to the database server"
LSTR msg_io, "lost the connection to the database server"
LSTR msg_protocol, "unexpected message from the database server"
LSTR msg_auth_method, "the server asks for an authentication method that is not supported (use scram-sha-256)"
LSTR msg_auth_proof, "the server did not prove that it knows the password"
LSTR msg_memory, "query result does not fit in memory"
LSTR msg_no_tls, "the database server does not accept TLS connections (enable ssl on it, or remove sslmode)"
LSTR msg_rootcert, "the sslrootcert file could not be loaded"
ssl_request: db 0, 0, 0, 8, 0x04, 0xd2, 0x16, 0x2f

section .text

; ---------------------------------------------------------------- errors ----

; pg_set_msg(rsi, rdx): local failure, no SQLSTATE
pg_set_msg:
    mov byte [rbx + PG.code], 0
    mov [rbx + PG.msg_len], rdx
    lea rdi, [rbx + PG.msg]
    jmp mem_copy

pg_drop:                            ; close the socket
    mov rdi, [rbx + PG.tls]
    test rdi, rdi
    jz .socket
    mov qword [rbx + PG.tls], 0
    call tls_close
.socket:
    mov rdi, [rbx + PG.fd]
    test rdi, rdi
    js .done
    SYSCALL SYS_close
    mov qword [rbx + PG.fd], -1
.done:
    ret

; FATAL msg: record it, drop the connection, rax = the error
pg_fatal:                           ; rax = -errno, rsi/rdx = message
    push rax
    call pg_set_msg
    call pg_drop
    pop rax
    ret

%macro FAILURE 3
%1:
    mov rax, -%2
    lea rsi, [%3]
    mov edx, %3_len
    jmp pg_fatal
%endmacro

FAILURE pg_io_error, EIO, msg_io
FAILURE pg_protocol_error, EPROTO, msg_protocol

; --------------------------------------------------------------- writing ----

; pg_send(rsi = bytes, rdx = length) -> 0 | -errno
pg_send:
    mov rdi, [rbx + PG.tls]
    test rdi, rdi
    jnz tls_write
    mov rdi, [rbx + PG.fd]
    xor ecx, ecx
    jmp send_all

; pg_put(rsi = bytes, rdx = length): buffered; errors surface at pg_flush
pg_put:
    mov rax, PG_BUF
    sub rax, [rbx + PG.wlen]
    cmp rdx, rax
    ja .spill
    lea rdi, [rbx + PG.wbuf]
    add rdi, [rbx + PG.wlen]
    add [rbx + PG.wlen], rdx
    jmp mem_copy
.spill:
    push rsi
    push rdx
    call pg_drain
    pop rdx
    pop rsi
    cmp rdx, PG_BUF
    jbe pg_put
    call pg_send
    test rax, rax
    jns .done
    mov [rbx + PG.werr], rax
.done:
    ret

pg_drain:                           ; send what is buffered
    mov rdx, [rbx + PG.wlen]
    mov qword [rbx + PG.wlen], 0
    test rdx, rdx
    jz .done
    cmp qword [rbx + PG.werr], 0
    jne .done
    lea rsi, [rbx + PG.wbuf]
    call pg_send
    test rax, rax
    jns .done
    mov [rbx + PG.werr], rax
.done:
    ret

pg_flush:                           ; -> 0 | -EIO (connection dropped)
    call pg_drain
    cmp qword [rbx + PG.werr], 0
    jne pg_io_error
    xor eax, eax
    ret

pg_put8:                            ; al
    sub rsp, 8
    mov [rsp], al
    mov rsi, rsp
    mov edx, 1
    call pg_put
    add rsp, 8
    ret

pg_put16:                           ; ax, big-endian
    sub rsp, 8
    xchg al, ah
    mov [rsp], ax
    mov rsi, rsp
    mov edx, 2
    call pg_put
    add rsp, 8
    ret

pg_put32:                           ; eax, big-endian
    sub rsp, 8
    bswap eax
    mov [rsp], eax
    mov rsi, rsp
    mov edx, 4
    call pg_put
    add rsp, 8
    ret

; MSG type, length-including-itself (in eax after the type is written)
%macro MSG_START 1
    push rax
    mov al, %1
    call pg_put8
    pop rax
    call pg_put32
%endmacro

%macro PUT_L 1
    lea rsi, [%1]
    mov edx, %1_len
    call pg_put
%endmacro

; --------------------------------------------------------------- reading ----

; pg_read(rdi = destination, rsi = length) -> 0 | -EIO
pg_read:
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
.loop:
    test r13, r13
    jz .ok
    mov rcx, [rbx + PG.rlen]
    sub rcx, [rbx + PG.rpos]
    jz .fill
    cmp rcx, r13
    cmova rcx, r13
    lea rsi, [rbx + PG.rbuf]
    add rsi, [rbx + PG.rpos]
    add [rbx + PG.rpos], rcx
    sub r13, rcx
    mov rdi, r12
    add r12, rcx
    rep movsb
    jmp .loop
.fill:
    mov rdi, [rbx + PG.tls]
    test rdi, rdi
    jz .plain
    lea rsi, [rbx + PG.rbuf]
    mov edx, PG_BUF
    call tls_read
    jmp .got
.plain:
    mov rdi, [rbx + PG.fd]
    lea rsi, [rbx + PG.rbuf]
    mov edx, PG_BUF
    SYSCALL SYS_read
    cmp rax, -EINTR
    je .fill
.got:
    test rax, rax
    jle .fail
    mov [rbx + PG.rlen], rax
    mov qword [rbx + PG.rpos], 0
    jmp .loop
.fail:
    call pg_io_error
    jmp .out
.ok:
    xor eax, eax
.out:
    pop r13
    pop r12
    ret

; pg_skip(rsi = length) -> 0 | -EIO
pg_skip:
    push r12
    sub rsp, 256
    mov r12, rsi
.loop:
    xor eax, eax
    test r12, r12
    jz .out
    mov esi, 256
    cmp r12, rsi
    cmovb rsi, r12
    sub r12, rsi
    mov rdi, rsp
    call pg_read
    test rax, rax
    jz .loop
.out:
    add rsp, 256
    pop r12
    ret

; pg_header() -> eax = message type, rdx = body length | rax = -errno
; Notices, parameter reports and notifications are consumed here.
pg_header:
    sub rsp, 8
.next:
    mov rdi, rsp
    mov esi, 5
    call pg_read
    test rax, rax
    jnz .out
    mov edx, [rsp + 1]
    bswap edx
    sub edx, 4
    cmp edx, BODY_MAX
    ja .bad
    movzx eax, byte [rsp]
    cmp al, 'N'
    je .ignore
    cmp al, 'S'
    je .ignore
    cmp al, 'A'
    jne .out
.ignore:
    mov esi, edx
    call pg_skip
    test rax, rax
    jz .next
    jmp .out
.bad:
    call pg_protocol_error
.out:
    add rsp, 8
    ret

; pg_error(rdx = body length) -> 0 | -errno: record SQLSTATE and message
pg_error:
    push r12
    push r13
    sub rsp, 1024
    mov byte [rbx + PG.code], 0
    mov qword [rbx + PG.msg_len], 0
    mov r12d, 1024
    cmp rdx, r12
    cmovb r12, rdx                  ; kept
    mov r13, rdx
    sub r13, r12                    ; excess
    mov rdi, rsp
    mov rsi, r12
    call pg_read
    test rax, rax
    jnz .out
    xor ecx, ecx                    ; position
.field:
    cmp rcx, r12
    jae .rest
    movzx eax, byte [rsp + rcx]
    test al, al
    jz .rest
    inc rcx
    mov rsi, rcx                    ; value start
.scan:
    cmp rcx, r12
    jae .value
    cmp byte [rsp + rcx], 0
    je .value
    inc rcx
    jmp .scan
.value:
    mov rdx, rcx
    sub rdx, rsi                    ; value length
    inc rcx
    cmp al, 'C'
    je .sqlstate
    cmp al, 'M'
    jne .field
    mov eax, PG_MSG_MAX
    cmp rdx, rax
    cmova rdx, rax
    mov [rbx + PG.msg_len], rdx
    push rcx
    lea rdi, [rbx + PG.msg]
    lea rsi, [rsp + 8 + rsi]
    call mem_copy
    pop rcx
    jmp .field
.sqlstate:
    cmp rdx, 5
    jne .field
    mov eax, [rsp + rsi]
    mov [rbx + PG.code], eax
    mov al, [rsp + rsi + 4]
    mov [rbx + PG.code + 4], al
    mov byte [rbx + PG.code + 5], 0
    jmp .field
.rest:
    mov rsi, r13
    call pg_skip
.out:
    add rsp, 1024
    pop r13
    pop r12
    ret

; --------------------------------------------------------------- connect ----


; pg_start_tls(cfg in r12) -> 0 | -errno: ask the server for TLS (SSLRequest),
; then negotiate it. The reply is read one byte at a time, so nothing that
; arrives in the clear can be taken for part of the encrypted stream.
pg_start_tls:
    push r13
    push r14
    sub rsp, TLSOPT_size + 8
    xor r14d, r14d                  ; the store made for sslrootcert
    mov rdi, [rbx + PG.fd]
    lea rsi, [ssl_request]
    mov edx, 8
    xor ecx, ecx
    call send_all
    test rax, rax
    js .broken
.reply:
    mov rdi, [rbx + PG.fd]
    mov rsi, rsp
    mov edx, 1
    SYSCALL SYS_read
    cmp rax, -EINTR
    je .reply
    cmp rax, 1
    jne .broken
    cmp byte [rsp], 'N'
    je .refused
    cmp byte [rsp], 'S'
    jne .broken

    mov rax, [r12 + DBCFG.host]
    mov [rsp + TLSOPT.name], rax
    mov rax, [r12 + DBCFG.host_len]
    mov [rsp + TLSOPT.name_len], rax
    mov rax, [r12 + DBCFG.verify]
    mov [rsp + TLSOPT.verify], rax
    mov qword [rsp + TLSOPT.store], 0
    mov qword [rsp + TLSOPT.alpn], 0
    mov qword [rsp + TLSOPT.alpn_len], 0
    cmp qword [r12 + DBCFG.rootcert], 0
    je .open
    cmp qword [r12 + DBCFG.verify], TLS_VERIFY_NONE
    je .open
    call store_new
    test rax, rax
    js .no_roots
    mov r14, rax
    mov rdi, rax
    mov rsi, [r12 + DBCFG.rootcert]
    call store_add_file
    test rax, rax
    jle .no_roots
    mov [rsp + TLSOPT.store], r14
.open:
    mov rdi, [rbx + PG.fd]
    mov rsi, rsp
    call tls_open
    test rax, rax
    js .failed
    mov [rbx + PG.tls], rax
    xor r13d, r13d
    jmp .done
.failed:
    mov rsi, [tls_error]
    mov rdx, [tls_error_len]
    call pg_fatal
    mov r13, rax
    jmp .done
.refused:
    mov rax, -EACCES
    lea rsi, [msg_no_tls]
    mov edx, msg_no_tls_len
    jmp .fail
.no_roots:
    mov rax, -EACCES
    lea rsi, [msg_rootcert]
    mov edx, msg_rootcert_len
    jmp .fail
.broken:
    mov rax, -EPROTO
    lea rsi, [msg_protocol]
    mov edx, msg_protocol_len
.fail:
    call pg_fatal
    mov r13, rax
.done:
    test r14, r14
    jz .out
    mov rdi, r14
    call store_free
.out:
    mov rax, r13
    add rsp, TLSOPT_size + 8
    pop r14
    pop r13
    ret

struc CN
    .scram    resb SCRAM_size
    .sasl     resq 1                ; 0 none, 1 started, 2 proof sent, 3 verified
    .authed   resq 1
    .in       resb SCRAM_SERVER_MAX + 8
    .out      resb SCRAM_CLIENT_MAX
endstruc

; pg_connect(pg, cfg) -> 0 | -errno
FUNC pg_connect
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, CN_size
    mov rbx, rdi
    mov r12, rsi
    mov qword [rbx + PG.fd], -1
    mov qword [rbx + PG.tls], 0
    mov qword [rbx + PG.rpos], 0
    mov qword [rbx + PG.rlen], 0
    mov qword [rbx + PG.wlen], 0
    mov qword [rbx + PG.werr], 0
    mov qword [rbx + PG.txn], 'I'
    mov byte [rbx + PG.code], 0
    mov qword [rbx + PG.msg_len], 0
    mov qword [rsp + CN.sasl], 0
    mov qword [rsp + CN.authed], 0

    mov rdi, [r12 + DBCFG.host]
    mov rsi, [r12 + DBCFG.host_len]
    call dns_resolve
    test rax, rax
    js .no_connect
    mov edi, eax
    mov rsi, [r12 + DBCFG.port]
    mov rdx, [r12 + DBCFG.timeout]
    call tcp_connect                ; the timeout stays on the socket
    test rax, rax
    js .no_connect
    mov [rbx + PG.fd], rax
    cmp qword [r12 + DBCFG.tls], 0
    je .startup
    call pg_start_tls
    test rax, rax
    jnz .out
.startup:

    ; StartupMessage has no type byte
    mov rax, [r12 + DBCFG.user_len]
    add rax, [r12 + DBCFG.name_len]
    add rax, 8 + k_user_len + k_database_len + k_encoding_len
    call pg_put32
    mov eax, 3 << 16                ; protocol 3.0
    call pg_put32
    PUT_L k_user
    mov rsi, [r12 + DBCFG.user]
    mov rdx, [r12 + DBCFG.user_len]
    call pg_put
    PUT_L k_database
    mov rsi, [r12 + DBCFG.name]
    mov rdx, [r12 + DBCFG.name_len]
    call pg_put
    PUT_L k_encoding

.send:
    call pg_flush
    test rax, rax
    jnz .out
.receive:
    call pg_header
    test rax, rax
    js .out
    mov r13, rdx                    ; body length
    cmp al, 'R'
    je .auth
    cmp al, 'E'
    je .server_error
    cmp al, 'K'
    je .skip
    cmp al, 'Z'
    je .ready
    jmp .protocol
.skip:
    mov rsi, r13
    call pg_skip
    test rax, rax
    jnz .out
    jmp .receive

.ready:
    cmp qword [rsp + CN.authed], 0
    je .protocol
    mov rsi, r13
    call pg_skip
    jmp .out

.server_error:
    mov rdx, r13
    call pg_error
    test rax, rax
    jnz .out
    call pg_drop
    mov rax, -EREMOTEIO
    jmp .out

.auth:
    cmp r13, 4
    jb .protocol
    cmp r13, 4 + SCRAM_SERVER_MAX
    ja .protocol
    lea rdi, [rsp + CN.in]
    mov rsi, r13
    call pg_read
    test rax, rax
    jnz .out
    sub r13, 4                      ; data after the code
    lea r14, [rsp + CN.in + 4]
    mov eax, [rsp + CN.in]
    bswap eax
    test eax, eax
    jz .auth_ok
    cmp eax, 3
    je .cleartext
    cmp eax, 10
    je .sasl
    cmp eax, 11
    je .sasl_continue
    cmp eax, 12
    je .sasl_final
    jmp .unsupported

.auth_ok:
    mov rax, [rsp + CN.sasl]
    test rax, rax
    jz .accepted
    cmp rax, 3
    jne .unproven                   ; SCRAM was cut short
.accepted:
    mov qword [rsp + CN.authed], 1
    jmp .receive

.cleartext:
    mov rax, [r12 + DBCFG.pass_len]
    add rax, 5
    MSG_START 'p'
    mov rsi, [r12 + DBCFG.pass]
    mov rdx, [r12 + DBCFG.pass_len]
    call pg_put
    xor eax, eax
    call pg_put8
    jmp .send

.sasl:                              ; a list of mechanism names
    cmp qword [rsp + CN.sasl], 0
    jne .protocol
    xor r15d, r15d
.mechanism:
    lea rax, [r15 + mechanism_len]
    cmp rax, r13
    ja .unsupported
    lea rsi, [r14 + r15]
    lea rdi, [mechanism]
    mov ecx, mechanism_len
    repe cmpsb
    je .start
.next_name:
    cmp r15, r13
    jae .unsupported
    inc r15
    cmp byte [r14 + r15 - 1], 0
    jne .next_name
    jmp .mechanism
.start:
    lea rdi, [rsp + CN.scram]
    call scram_init
    test rax, rax
    js .io
    lea rdi, [rsp + CN.scram]
    lea rsi, [rsp + CN.out]
    call scram_first
    mov r15, rax
    add rax, 4 + mechanism_len + 4
    MSG_START 'p'
    PUT_L mechanism
    mov rax, r15
    call pg_put32
    lea rsi, [rsp + CN.out]
    mov rdx, r15
    call pg_put
    mov qword [rsp + CN.sasl], 1
    jmp .send

.sasl_continue:
    cmp qword [rsp + CN.sasl], 1
    jne .protocol
    lea rdi, [rsp + CN.scram]
    mov rsi, r14
    mov rdx, r13
    mov rcx, [r12 + DBCFG.pass]
    mov r8, [r12 + DBCFG.pass_len]
    lea r9, [rsp + CN.out]
    call scram_final
    test rax, rax
    js .protocol
    mov r15, rax
    add rax, 4
    MSG_START 'p'
    lea rsi, [rsp + CN.out]
    mov rdx, r15
    call pg_put
    mov qword [rsp + CN.sasl], 2
    jmp .send

.sasl_final:
    cmp qword [rsp + CN.sasl], 2
    jne .protocol
    lea rdi, [rsp + CN.scram]
    mov rsi, r14
    mov rdx, r13
    call scram_verify
    test rax, rax
    jnz .unproven
    mov qword [rsp + CN.sasl], 3
    jmp .receive

.unproven:
    mov rax, -EACCES
    lea rsi, [msg_auth_proof]
    mov edx, msg_auth_proof_len
    jmp .fail
.unsupported:
    mov rax, -EACCES
    lea rsi, [msg_auth_method]
    mov edx, msg_auth_method_len
    jmp .fail
.no_connect:
    lea rsi, [msg_connect]
    mov edx, msg_connect_len
.fail:
    call pg_fatal
    jmp .out
.io:
    call pg_io_error
    jmp .out
.protocol:
    call pg_protocol_error
.out:
    add rsp, CN_size
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; pg_close(pg): tell the server, then close. Safe on a closed connection.
FUNC pg_close
    push rbx
    mov rbx, rdi
    cmp qword [rbx + PG.fd], 0
    jl .out
    mov qword [rbx + PG.wlen], 0
    mov eax, 4
    MSG_START 'X'
    call pg_drain
    call pg_drop
.out:
    pop rbx
    ret

; --------------------------------------------------------------- queries ----

pg_begin_request:                   ; -> 0 | -ENOTCONN
    cmp qword [rbx + PG.fd], 0
    jl .closed
    mov byte [rbx + PG.code], 0
    mov qword [rbx + PG.msg_len], 0
    xor eax, eax
    ret
.closed:
    lea rsi, [msg_io]
    mov edx, msg_io_len
    call pg_set_msg
    mov rax, -ENOTCONN
    ret

pg_ready:                           ; rdx = length of ReadyForQuery
    sub rsp, 8
    cmp rdx, 1
    jne .bad
    mov rdi, rsp
    mov esi, 1
    call pg_read
    test rax, rax
    jnz .out
    movzx ecx, byte [rsp]
    mov [rbx + PG.txn], rcx
    jmp .out
.bad:
    call pg_protocol_error
.out:
    add rsp, 8
    ret

; pg_script(pg, sql, len) -> 0 | -errno          (result rows are discarded)
FUNC pg_script
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    call pg_begin_request
    test rax, rax
    jnz .out
    lea rax, [r13 + 5]
    MSG_START 'Q'
    mov rsi, r12
    mov rdx, r13
    call pg_put
    xor eax, eax
    call pg_put8
    call pg_flush
    test rax, rax
    jnz .out
    xor r12d, r12d                  ; result
.receive:
    call pg_header
    test rax, rax
    js .out
    cmp al, 'Z'
    je .ready
    cmp al, 'E'
    je .error
    cmp al, 'T'
    je .skip
    cmp al, 'D'
    je .skip
    cmp al, 'C'
    je .skip
    cmp al, 'I'
    je .skip
    call pg_protocol_error          ; e.g. COPY
    jmp .out
.skip:
    mov rsi, rdx
    call pg_skip
    test rax, rax
    jnz .out
    jmp .receive
.error:
    call pg_error
    test rax, rax
    jnz .out
    mov r12, -EREMOTEIO
    jmp .receive
.ready:
    call pg_ready
    test rax, rax
    jnz .out
    mov rax, r12
.out:
    pop r13
    pop r12
    pop rbx
    ret

; pg_data_row(r12 = query, r14 = &link of the last row, rdx = body length)
;     -> rax = 0 | -ENOMEM (the message is consumed) | other -errno (fatal)
; Advances r14.
pg_data_row:
    push r13
    push r15
    mov r13, rdx                    ; body length
    cmp r13, 2
    jb .bad
    mov rdi, [r12 + PGQ.arena]
    mov rsi, r13
    call arena_alloc
    test rax, rax
    js .no_memory
    mov r15, rax                    ; body
    mov rdi, rax
    mov rsi, r13
    call pg_read
    test rax, rax
    jnz .out
    movzx eax, word [r15]
    xchg al, ah
    cmp eax, MAX_COLS
    ja .bad
    mov [r12 + PGQ.ncols], rax
    imul rsi, rax, CELL_SIZE
    add rsi, ROW_CELLS
    mov rdi, [r12 + PGQ.arena]
    call arena_alloc
    test rax, rax
    js .full
    mov qword [rax + ROW_NEXT], 0
    mov [r14], rax
    mov r14, rax                    ; the next link is at offset 0
    lea rdi, [rax + ROW_CELLS]
    lea rsi, [r15 + 2]
    lea r8, [r15 + r13]             ; end of the body
    mov rcx, [r12 + PGQ.ncols]
.cell:
    test rcx, rcx
    jz .done
    lea rax, [rsi + 4]
    cmp rax, r8
    ja .bad
    mov edx, [rsi]
    bswap edx
    mov rsi, rax
    cmp edx, -1
    je .null
    mov r9, r8
    sub r9, rsi
    cmp rdx, r9                     ; also rejects other negative lengths
    ja .bad
    mov [rdi], rsi
    mov [rdi + 8], rdx
    add rsi, rdx
    jmp .advance
.null:
    mov qword [rdi], 0
    mov qword [rdi + 8], 0
.advance:
    add rdi, CELL_SIZE
    dec rcx
    jmp .cell
.done:
    inc qword [r12 + PGQ.nrows]
    xor eax, eax
    jmp .out
.full:                              ; body already read
    mov rax, -ENOMEM
    jmp .out
.no_memory:
    mov rsi, r13
    call pg_skip
    test rax, rax
    jnz .out
    mov rax, -ENOMEM
    jmp .out
.bad:
    call pg_protocol_error
.out:
    pop r15
    pop r13
    ret

; pg_tag(r12 = query, rdx = body length): the trailing number of the tag
pg_tag:
    push r13
    sub rsp, 64
    cmp rdx, 64
    ja .long
    mov r13, rdx
    mov rdi, rsp
    mov rsi, rdx
    call pg_read
    test rax, rax
    jnz .out
    xor ecx, ecx
    xor eax, eax                    ; value of the latest run of digits
.next:
    cmp rcx, r13
    jae .store
    movzx edx, byte [rsp + rcx]
    inc rcx
    test dl, dl
    jz .store
    cmp dl, ' '
    je .reset
    sub edx, '0'
    cmp edx, 9
    ja .next
    imul rax, rax, 10
    add rax, rdx
    jmp .next
.reset:
    xor eax, eax
    jmp .next
.store:
    mov [r12 + PGQ.affected], rax
    xor eax, eax
    jmp .out
.long:
    mov rsi, rdx
    call pg_skip
.out:
    add rsp, 64
    pop r13
    ret

; pg_query(pg, query) -> 0 | -errno
; -EREMOTEIO: the server refused it (see .code); the connection stays usable.
FUNC pg_query
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    mov qword [r12 + PGQ.first], 0
    mov qword [r12 + PGQ.nrows], 0
    mov qword [r12 + PGQ.ncols], 0
    mov qword [r12 + PGQ.affected], 0
    call pg_begin_request
    test rax, rax
    jnz .out

    ; Parse: unnamed statement, parameter types left to the server
    mov rax, [r12 + PGQ.sql_len]
    add rax, 4 + 1 + 1 + 2
    MSG_START 'P'
    xor eax, eax
    call pg_put8
    mov rsi, [r12 + PGQ.sql]
    mov rdx, [r12 + PGQ.sql_len]
    call pg_put
    xor eax, eax
    call pg_put8
    xor eax, eax
    call pg_put16

    ; Bind: all parameters and results in text format
    mov r13, [r12 + PGQ.params]
    mov r14, [r12 + PGQ.nparams]
    mov eax, 4 + 1 + 1 + 2 + 2 + 2
    xor ecx, ecx
.size:
    cmp rcx, r14
    jae .sized
    mov rdx, rcx
    shl rdx, 4
    add rax, 4
    cmp qword [r13 + rdx], 0
    je .size_next
    add rax, [r13 + rdx + 8]
.size_next:
    inc rcx
    jmp .size
.sized:
    MSG_START 'B'
    xor eax, eax
    call pg_put16                   ; unnamed portal and statement
    xor eax, eax
    call pg_put16                   ; no format codes
    mov rax, r14
    call pg_put16
    xor r15d, r15d
.param:
    cmp r15, r14
    jae .params_done
    mov rax, r15
    shl rax, 4
    cmp qword [r13 + rax], 0
    je .null_param
    mov rax, [r13 + rax + 8]
    call pg_put32
    mov rax, r15
    shl rax, 4
    mov rsi, [r13 + rax]
    mov rdx, [r13 + rax + 8]
    call pg_put
    jmp .param_next
.null_param:
    mov eax, -1
    call pg_put32
.param_next:
    inc r15
    jmp .param
.params_done:
    xor eax, eax
    call pg_put16                   ; results in text

    mov eax, 4 + 1 + 4              ; Execute, no row limit
    MSG_START 'E'
    xor eax, eax
    call pg_put8
    xor eax, eax
    call pg_put32
    mov eax, 4                      ; Sync
    MSG_START 'S'
    call pg_flush
    test rax, rax
    jnz .out

    xor r13d, r13d                  ; result
    lea r14, [r12 + PGQ.first]
.receive:
    call pg_header
    test rax, rax
    js .out
    cmp al, 'D'
    je .row
    cmp al, 'C'
    je .tag
    cmp al, 'Z'
    je .ready
    cmp al, 'E'
    je .error
    cmp al, '1'
    je .skip
    cmp al, '2'
    je .skip
    cmp al, 'I'
    je .skip
    call pg_protocol_error
    jmp .out
.skip:
    mov rsi, rdx
    call pg_skip
    test rax, rax
    jnz .out
    jmp .receive
.row:
    test r13, r13
    jnz .skip                       ; already failed: just drain
    call pg_data_row
    test rax, rax
    jz .receive
    cmp rax, -ENOMEM
    jne .out
    mov r13, rax
    lea rsi, [msg_memory]
    mov edx, msg_memory_len
    call pg_set_msg
    jmp .receive
.tag:
    call pg_tag
    test rax, rax
    jnz .out
    jmp .receive
.error:
    call pg_error
    test rax, rax
    jnz .out
    mov r13, -EREMOTEIO
    jmp .receive
.ready:
    call pg_ready
    test rax, rax
    jnz .out
    mov rax, r13
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
