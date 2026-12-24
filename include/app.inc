; Shorthands shared by the request handlers. Code must be in .text where the
; literal macros are used.

%ifndef APP_INC
%define APP_INC

; STRING ptr_reg, len_reg, "bytes": load a literal's address and length
%macro STRING 3+
section .rodata
%%s: db %3
%%e:
section .text
    lea %1, [%%s]
    mov %2, %%e - %%s
%endmacro

; SBL "bytes": append a literal to the string builder in rdi (rdi survives)
%macro SBL 1+
    STRING rsi, edx, %1
    call sb_put
%endmacro

; SBM ptr, len: append a slice held in registers or memory
%macro SBM 2
    mov rsi, %1
    mov rdx, %2
    call sb_put
%endmacro

; DBP index, ptr, len: set database parameter `index` (pointer 0 is NULL)
; (the length is read first, so it may be in rax; r11 is clobbered)
%macro DBP 3
    mov r11, %3
    mov rax, %2
    mov [db_params + (%1) * 16], rax
    mov [db_params + (%1) * 16 + 8], r11
%endmacro

; DBPS index, "literal"
%macro DBPS 2
    STRING rax, ecx, %2
    mov [db_params + (%1) * 16], rax
    mov [db_params + (%1) * 16 + 8], rcx
%endmacro

; SQL name, "text"...  (a statement in .rodata, with its length)
%macro SQL 2+
section .rodata
%1: db %2
%1_len equ $ - %1
section .text
%endmacro

; The last argument pair of db_* calls: the statement and the parameter count.
%macro DBCALL 3
    lea rdi, [%2]
    mov esi, %2_len
    mov edx, %3
    call %1
%endmacro

; The signed-in user (see app/auth.asm).
struc USER
    .id           resq 1
    .id_len       resq 1
    .name         resq 1
    .name_len     resq 1
    .role         resq 1      ; ROLE_*
    .session      resq 1      ; session id, 0 for token authentication
    .session_len  resq 1
endstruc

; A timestamp column as JavaScript's toISOString writes it, between these two.
%define TS_OPEN  `to_char(`
%define TS_CLOSE ` AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')`

%define ROLE_USER       0
%define ROLE_ADMIN      1
%define ROLE_SUPERADMIN 2

%endif
