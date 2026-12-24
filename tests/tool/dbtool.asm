; Test-only front end to the database client and the JSON code.
; stdin: one operation byte, then fields, each a 32-bit length and its bytes.
;
;   j  text                      parse, then write it back out (exit 1 if bad)
;   q  url, { count, sql, parameter x count } ...
;      runs each query on one connection. A parameter of length 0xffffffff is
;      NULL. Prints tab-separated rows (NULL as \N) and "ok <rows> <affected>",
;      or "error <sqlstate> <message>".

%include "macros.inc"
%include "structs.inc"
%include "db.inc"

extern write_all, arena_init, arena_reset, sb_init, sb_put, sb_putc, sb_put_u64
extern json_parse, json_write
extern db_url_parse, pg_connect, pg_query, pg_close

%define IN_MAX     (8 << 20)
%define OUT_MAX    (16 << 20)
%define ARENA_MAX  (32 << 20)
%define PARAMS_MAX 64

section .bss align=16
input:  resb IN_MAX
output: resb OUT_MAX
conn:   resb PG_size
cfg:    resb DBCFG_size
query:  resb PGQ_size
arena:  resb ARENA_size
out:    resb SB_size
params: resq 2 * PARAMS_MAX

section .text

; field() -> rax = pointer, rdx = length (-1 with pointer 0 for NULL);
; rax = 0, rdx = 0 at the end. r12 = position, r13 = end.
field:
    lea rax, [r12 + 4]
    cmp rax, r13
    ja .end
    mov edx, [r12]
    add r12, 4
    cmp edx, -1
    je .null
    mov rax, r12
    add r12, rdx
    ret
.null:
    xor eax, eax
    ret
.end:
    xor eax, eax
    xor edx, edx
    ret

emit:                               ; write what is in out
    mov edi, 1
    lea rsi, [output]
    mov rdx, [out + SB.len]
    mov qword [out + SB.len], 0
    jmp write_all

%macro PUTC 1
    lea rdi, [out]
    mov esi, %1
    call sb_putc
%endmacro

%macro PUT 2
    lea rdi, [out]
    mov rsi, %1
    mov rdx, %2
    call sb_put
%endmacro

%macro PUT_L 1
    jmp %%after
%%text: db %1
%%after:
    lea rdi, [out]
    lea rsi, [%%text]
    mov edx, %%after - %%text
    call sb_put
%endmacro

print_error:
    PUT_L "error "
    lea rbx, [conn + PG.code]
    mov edx, 5
    cmp byte [rbx], 0
    jne .code
    xor edx, edx
.code:
    lea rdi, [out]
    mov rsi, rbx
    call sb_put
    PUTC ' '
    lea rax, [conn + PG.msg]
    PUT rax, [conn + PG.msg_len]
    PUTC 10
    ret

print_rows:
    push rbx
    push r14
    push r15
    mov rbx, [query + PGQ.first]
.row:
    test rbx, rbx
    jz .status
    lea r14, [rbx + ROW_CELLS]
    mov r15, [query + PGQ.ncols]
.cell:
    test r15, r15
    jz .row_end
    cmp qword [r14], 0
    jne .value
    PUT_L "\N"
    jmp .next_cell
.value:
    PUT [r14], [r14 + 8]
.next_cell:
    add r14, CELL_SIZE
    dec r15
    jz .row_end
    PUTC 9
    jmp .cell
.row_end:
    PUTC 10
    mov rbx, [rbx + ROW_NEXT]
    jmp .row
.status:
    PUT_L "ok "
    lea rdi, [out]
    mov rsi, [query + PGQ.nrows]
    call sb_put_u64
    PUTC ' '
    lea rdi, [out]
    mov rsi, [query + PGQ.affected]
    call sb_put_u64
    PUTC 10
    pop r15
    pop r14
    pop rbx
    ret

global _start:function
_start:
    xor ebx, ebx
.read:
    xor edi, edi
    lea rsi, [input + rbx]
    mov edx, IN_MAX
    sub rdx, rbx
    SYSCALL SYS_read
    test rax, rax
    js .fail
    jz .dispatch
    add rbx, rax
    jmp .read
.dispatch:
    lea r12, [input + 1]
    lea r13, [input + rbx]
    lea rdi, [arena]
    mov esi, ARENA_MAX
    call arena_init
    test rax, rax
    js .fail
    lea rdi, [out]
    lea rsi, [output]
    mov edx, OUT_MAX
    call sb_init
    cmp byte [input], 'j'
    je .json
    cmp byte [input], 'q'
    jne .fail

    call field                      ; url
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [cfg]
    call db_url_parse
    test rax, rax
    jnz .fail
    mov qword [cfg + DBCFG.timeout], 20
    lea rdi, [conn]
    lea rsi, [cfg]
    call pg_connect
    test rax, rax
    jz .next_query
    call print_error
    call emit
    jmp .fail
.next_query:
    call field                      ; parameter count
    test rax, rax
    jz .done
    mov r14d, [rax]
    cmp r14, PARAMS_MAX
    ja .fail
    call field                      ; sql
    mov [query + PGQ.sql], rax
    mov [query + PGQ.sql_len], rdx
    mov [query + PGQ.nparams], r14
    xor r15d, r15d
.param:
    cmp r15, r14
    jae .run
    call field
    mov rcx, r15
    shl rcx, 4
    lea rsi, [params]
    mov [rsi + rcx], rax
    mov [rsi + rcx + 8], rdx
    inc r15
    jmp .param
.run:
    lea rax, [params]
    mov [query + PGQ.params], rax
    lea rax, [arena]
    mov [query + PGQ.arena], rax
    lea rdi, [arena]
    call arena_reset
    lea rdi, [conn]
    lea rsi, [query]
    call pg_query
    test rax, rax
    jnz .query_failed
    call print_rows
    jmp .flush
.query_failed:
    call print_error
.flush:
    call emit
    jmp .next_query
.done:
    lea rdi, [conn]
    call pg_close
    jmp .exit_ok

.json:
    call field
    mov rsi, rax
    lea rdi, [arena]
    call json_parse
    test rax, rax
    js .fail
    lea rdi, [out]
    mov rsi, rax
    call json_write
    cmp qword [out + SB.overflow], 0
    jne .fail
    call emit
.exit_ok:
    xor edi, edi
    SYSCALL SYS_exit_group
.fail:
    mov edi, 1
    SYSCALL SYS_exit_group
