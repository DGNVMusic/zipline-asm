; The process's one database connection.

%include "macros.inc"
%include "structs.inc"
%include "db.inc"

extern pg_connect, pg_close, pg_query, pg_script, arena_init, arena_reset
extern cfg_db_enabled
extern cfg_db
extern log_begin, log_msg, log_kv, log_end

%define ARENA_BYTES (4 << 20)

section .rodata
LSTR log_name, "database"
LSTR k_code, "sqlstate"
LSTR k_detail, "detail"
LSTR ping_sql, "SELECT 1"
LSTR msg_ping, "healthcheck query failed"
LSTR msg_query, "query failed"

section .bss align=16
global db_conn, db_arena
db_conn:  resb PG_size
db_arena: resb ARENA_size
ping:     resb PGQ_size
global db_q, db_params
db_q:      resb PGQ_size
db_params: resq 2 * 32              ; (pointer, length); pointer 0 is NULL
peeked:    resb 8

section .text

; db_conn_reset(): mark the connection closed (bss would say fd 0)
FUNC db_conn_reset
    mov qword [db_conn + PG.fd], -1
    ret

; db_arena_ready() -> 0 | -errno: map the result arena on first use, else reset
FUNC db_arena_ready
    lea rdi, [db_arena]
    cmp qword [db_arena + ARENA.base], 0
    je .map
    call arena_reset
    xor eax, eax
    ret
.map:
    mov esi, ARENA_BYTES
    call arena_init
    test rax, rax
    js .out
    xor eax, eax
.out:
    ret

; db_log_error(msg, len): msg, then what the connection knows about the failure
FUNC db_log_error
    push rbx
    push r12
    mov rbx, rdi
    mov r12, rsi
    mov edi, 2
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    mov rdi, rbx
    mov rsi, r12
    call log_msg
    cmp byte [db_conn + PG.code], 0
    je .detail
    lea rdi, [k_code]
    mov esi, k_code_len
    lea rdx, [db_conn + PG.code]
    mov ecx, 5
    call log_kv
.detail:
    cmp qword [db_conn + PG.msg_len], 0
    je .end
    lea rdi, [k_detail]
    mov esi, k_detail_len
    lea rdx, [db_conn + PG.msg]
    mov rcx, [db_conn + PG.msg_len]
    call log_kv
.end:
    call log_end
    pop r12
    pop rbx
    ret

; db_ping() -> 0 | -errno (logged): SELECT 1, reconnecting a stale connection
FUNC db_ping
    push rbx
    call db_arena_ready
    test rax, rax
    js .fail
    xor ebx, ebx                    ; 1 once connected in this call
    cmp qword [db_conn + PG.fd], 0
    jge .query
.connect:
    mov ebx, 1
    lea rdi, [db_conn]
    lea rsi, [cfg_db]
    call pg_connect
    test rax, rax
    jnz .fail
.query:
    lea rax, [ping_sql]
    mov [ping + PGQ.sql], rax
    mov qword [ping + PGQ.sql_len], ping_sql_len
    mov qword [ping + PGQ.nparams], 0
    lea rax, [db_arena]
    mov [ping + PGQ.arena], rax
    lea rdi, [db_conn]
    lea rsi, [ping]
    call pg_query
    test rax, rax
    jz .out
    cmp qword [db_conn + PG.fd], 0
    jge .fail                       ; the server answered with an error
    test ebx, ebx
    jz .connect                     ; it had gone away since the last use
.fail:
    mov rbx, rax
    lea rdi, [msg_ping]
    mov esi, msg_ping_len
    call db_log_error
    mov rax, rbx
.out:
    pop rbx
    ret

; db_ensure() -> 0 | -errno (logged): a usable connection
; A server that went away between requests is noticed by peeking, so that a
; statement is never sent twice.
db_ensure:
    cmp qword [cfg_db_enabled], 0
    je .disabled
    cmp qword [db_conn + PG.fd], 0
    jl .connect
    cmp qword [db_conn + PG.txn], 'I'
    jne .ready
    mov rdi, [db_conn + PG.fd]
    lea rsi, [peeked]
    mov edx, 1
    mov r10d, MSG_PEEK | MSG_DONTWAIT
    xor r8d, r8d
    xor r9d, r9d
    SYSCALL SYS_recvfrom
    cmp rax, -EAGAIN
    je .ready                       ; nothing to read: still there
    lea rdi, [db_conn]
    call pg_close
.connect:
    lea rdi, [db_conn]
    lea rsi, [cfg_db]
    call pg_connect
    test rax, rax
    jz .out
    push rax
    lea rdi, [msg_query]
    mov esi, msg_query_len
    call db_log_error
    pop rax
    ret
.ready:
    xor eax, eax
.out:
    ret
.disabled:
    mov rax, -ENOTCONN
    ret

; db_exec(sql, sql_len, nparams) -> 0 | -errno (logged)
; Parameters are in db_params, the result in db_q, its rows in db_arena.
FUNC db_exec
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    call db_ensure
    test rax, rax
    jnz .out
    mov [db_q + PGQ.sql], rbx
    mov [db_q + PGQ.sql_len], r12
    lea rax, [db_params]
    mov [db_q + PGQ.params], rax
    mov [db_q + PGQ.nparams], r13
    lea rax, [db_arena]
    mov [db_q + PGQ.arena], rax
    lea rdi, [db_conn]
    lea rsi, [db_q]
    call pg_query
    test rax, rax
    jz .out
    mov rbx, rax
    lea rdi, [msg_query]
    mov esi, msg_query_len
    call db_log_error
    mov rax, rbx
.out:
    pop r13
    pop r12
    pop rbx
    ret

; db_text(sql, sql_len, nparams) -> rax = first cell of the first row,
;   rdx = its length; rax = 0 when there is no row or it is NULL; -errno.
FUNC db_text
    call db_exec
    test rax, rax
    jnz .out
    xor edx, edx
    mov rcx, [db_q + PGQ.first]
    test rcx, rcx
    jz .out
    mov rax, [rcx + ROW_CELLS]
    mov rdx, [rcx + ROW_CELLS + 8]
.out:
    ret

; db_script(sql, sql_len) -> 0 | -errno: BEGIN, COMMIT and the like
FUNC db_script
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    call db_ensure
    test rax, rax
    jnz .out
    lea rdi, [db_conn]
    mov rsi, rbx
    mov rdx, r12
    call pg_script
    test rax, rax
    jz .out
    mov rbx, rax
    lea rdi, [msg_query]
    mov esi, msg_query_len
    call db_log_error
    mov rax, rbx
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret
