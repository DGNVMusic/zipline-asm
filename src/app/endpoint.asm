; The engine behind include/endpoint.inc: validate the request, sign the caller
; in, hand everything to the statements as one JSON object, and reply.

%include "macros.inc"
%include "structs.inc"
%include "db.inc"
%include "endpoint.inc"

extern auth_require, user, api_error, api_error_msg, api_internal, status_override
extern read_json, reply_json_db, query_get, sb_new, sb_put, sb_putc, sb_put_u64
extern body_override, body_left, req_query_len
extern json_get, json_write, json_escape, trim, utf8_valid, parse_u64
extern make_cuid, password_hash, unlink_stored, mem_eq
extern db_exec, db_script, db_q, db_params
extern log_begin, log_msg, log_kv, log_end
extern st_files_route, st_invites_enabled, st_invites_length, st_user_registration
extern st_file_requests_route, st_features_file_requests, st_features_metrics_enabled
extern st_features_metrics_admin_only, st_features_metrics_show_user_specific
extern st_features_thumbnails_enabled
extern st_tampered, error_extra
extern token_create, random_chars, time_now_ms, parse_iso_date, parse_duration
extern client_valid, reply_text

; what a handler that runs an endpoint has found the caller may see: "grant" in $1
global ep_grant
section .bss align=8
ep_grant: resq 2

%define D_FLAGS   0
%define D_LOG     8
%define D_LOG_LEN 16
%define D_ENTRIES 24
%define ENTRY_size 24

struc EC
    .param    resq 2
    .root     resq 1          ; the body, or 0
    .body_len resq 1
    .json     resq 1          ; the SB holding $1
    .reply    resq 2
    .unlink   resq 1          ; the first row naming a file to delete
    .hashed   resq 1          ; its length
    .id       resb 32
    .hash     resb 128
    .token_len resq 1
    .token    resb 80
    .code_len resq 1
    .code     resb 72
    .expires  resq 1          ; milliseconds, 0 for none
    .pad      resq 1
endstruc
%define FRAME EC_size             ; 408: keeps calls aligned

section .rodata
LSTR log_name, "api"
LSTR k_user, "user"
LSTR k_password, "password"
LSTR sql_begin, "BEGIN"
LSTR sql_commit, "COMMIT"
LSTR sql_rollback, "ROLLBACK"
LSTR v_never, "never"
LSTR v_date, "date="
LSTR k_expires, "expiresAt"

; name, the setting it shows
%macro CFG_ENTRY 2
%%n: db %1
%%len equ $ - %%n
section .data
    dq %%n, %%len, %2
section .rodata
%endmacro
section .data
align 8
cfg_table:
section .rodata
    CFG_ENTRY "invites", st_invites_enabled
    CFG_ENTRY "inviteLength", st_invites_length
    CFG_ENTRY "registration", st_user_registration
    CFG_ENTRY "fileRequests", st_features_file_requests
    CFG_ENTRY "metrics", st_features_metrics_enabled
    CFG_ENTRY "metricsAdmin", st_features_metrics_admin_only
    CFG_ENTRY "metricsUsers", st_features_metrics_show_user_specific
    CFG_ENTRY "thumbnails", st_features_thumbnails_enabled
section .data
cfg_table_end:

section .text

; has_body(desc) -> ZF clear when it declares any body member
has_body:
    test qword [rdi + D_FLAGS], X_RAWBODY
    jnz .yes
    lea rax, [rdi + D_ENTRIES]
.next:
    cmp qword [rax], K_END
    je .no
    cmp qword [rax], K_FIELD
    je .yes
    add rax, ENTRY_size
    jmp .next
.yes:
    or eax, 1
    ret
.no:
    xor eax, eax
    ret

; valid(node, type) -> 1 | 0, trimming strings that ask for it
valid:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    mov rax, [rbx + JSON.type]
    cmp rax, J_NULL
    jne .typed
    test r12, F_NULL
    jnz .yes
.typed:
    mov rcx, r12
    and rcx, T_MASK
    cmp rcx, T_ANY
    je .yes
    cmp rcx, T_STR
    je .string
    cmp rcx, T_NUM
    je .number
    cmp rcx, T_STRARR
    je .array
    cmp rcx, T_OBJ
    jne .boolean
    cmp rax, J_OBJECT
    je .yes
    jmp .no
.boolean:
    cmp rax, J_TRUE
    je .yes
    cmp rax, J_FALSE
    je .yes
    jmp .no
.number:
    cmp rax, J_NUMBER
    je .yes
    jmp .no
.string:
    cmp rax, J_STRING
    jne .no
    test r12, F_TRIM
    jz .length
    mov rdi, [rbx + JSON.ptr]
    mov rsi, [rbx + JSON.len]
    call trim
    mov [rbx + JSON.ptr], rax
    mov [rbx + JSON.len], rdx
    jmp .length
.array:
    cmp rax, J_ARRAY
    jne .no
    mov rax, [rbx + JSON.child]
.element:
    test rax, rax
    jz .length
    cmp qword [rax + JSON.type], J_STRING
    jne .no
    mov rax, [rax + JSON.next]
    jmp .element
.length:
    test r12, F_NONEMPTY
    jz .yes
    cmp qword [rbx + JSON.len], 0
    je .no
.yes:
    mov eax, 1
    jmp .out
.no:
    xor eax, eax
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; validate(desc, root) -> 1 | 0
validate:
    push rbx
    push r12
    push r13
    lea rbx, [rdi + D_ENTRIES]
    mov r12, rsi
.next:
    cmp qword [rbx], K_END
    je .yes
    cmp qword [rbx], K_FIELD
    jne .skip
    mov rdi, r12
    mov rsi, [rbx + 8]
    mov edx, [rbx + 16]
    call json_get
    mov r13d, [rbx + 20]
    test rax, rax
    jz .absent
    mov rdi, rax
    mov rsi, r13
    call valid
    test eax, eax
    jz .out
    jmp .skip
.absent:
    test r13, F_REQ
    jnz .no
.skip:
    add rbx, ENTRY_size
    jmp .next
.yes:
    mov eax, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; member(sb, name, len): ,"name":  (the comma unless it opens an object)
member:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov rax, [rbx + SB.ptr]
    add rax, [rbx + SB.len]
    cmp byte [rax - 1], '{'
    je .name
    mov esi, ','
    call sb_putc
    mov rdi, rbx
.name:
    mov esi, '"'
    call sb_putc
    mov rdi, rbx
    mov rsi, r12
    mov rdx, r13
    call sb_put
    mov rdi, rbx
    SBL `":`
    pop r13
    pop r12
    pop rbx
    ret

; string_member(sb, name, len, value, value_len)
string_member:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rcx
    mov r13, r8
    call member
    mov rdi, rbx
    mov esi, '"'
    call sb_putc
    mov rdi, rbx
    mov rsi, r12
    mov rdx, r13
    call json_escape
    mov rdi, rbx
    mov esi, '"'
    call sb_putc
    pop r13
    pop r12
    pop rbx
    ret

; SMEMBER "name", value_ptr, value_len   (sb in r15)
%macro SMEMBER 3
    mov rcx, %2
    mov r8, %3
    STRING rsi, edx, %1
    mov rdi, r15
    call string_member
%endmacro
%macro MEMBER 1
    STRING rsi, edx, %1
    mov rdi, r15
    call member
%endmacro

; build(desc, frame): write $1 into frame.json
build:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r14, rdi                    ; desc
    mov r13, rsi                    ; frame
    mov rax, [r13 + EC.body_len]
    add rax, [r13 + EC.param + 8]
    add rax, [req_query_len]
    add rax, [user + USER.id_len]
    add rax, [user + USER.name_len]
    add rax, [st_files_route + 8]
    add rax, [st_file_requests_route + 8]
    add rax, [st_tampered + 8]
    add rax, [ep_grant + 8]
    lea rax, [rax + rax * 2]
    lea rdi, [rax + rax + 8192]     ; every byte might be escaped
    call sb_new
    mov r15, rax
    mov [r13 + EC.json], rax
    mov rdi, rax
    mov esi, '{'
    call sb_putc

    ; the path parameter, unless it cannot be a database string
    mov r12, [r13 + EC.param + 8]
    mov rdi, [r13 + EC.param]
    mov rsi, r12
    call utf8_valid
    test eax, eax
    jz .no_param
    xor ecx, ecx
    mov rax, [r13 + EC.param]
.nul:
    cmp rcx, r12
    jae .param
    cmp byte [rax + rcx], 0
    je .no_param
    inc rcx
    jmp .nul
.no_param:
    xor r12d, r12d
.param:
    SMEMBER "p", [r13 + EC.param], r12

    mov rax, [st_files_route]
    mov rbx, [st_files_route + 8]
    cmp rbx, 1
    jne .route
    xor ebx, ebx
.route:
    SMEMBER "fr", [st_files_route], rbx
    SMEMBER "rr", [st_file_requests_route], [st_file_requests_route + 8]
    cmp qword [ep_grant + 8], 0
    je .no_grant
    SMEMBER "grant", [ep_grant], [ep_grant + 8]
.no_grant:

    mov rax, [r14 + D_FLAGS]
    and eax, A_MASK
    jz .body
    SMEMBER "uid", [user + USER.id], [user + USER.id_len]
    SMEMBER "uname", [user + USER.name], [user + USER.name_len]
    MEMBER "role"
    mov rdi, r15
    mov rsi, [user + USER.role]
    call sb_put_u64

.body:
    MEMBER "env"
    mov rdi, r15
    mov esi, '{'
    call sb_putc
    mov rdi, r15
    mov rsi, [st_tampered]
    mov rdx, [st_tampered + 8]
    call sb_put
    mov rdi, r15
    mov esi, '}'
    call sb_putc

    MEMBER "b"
    test qword [r14 + D_FLAGS], X_RAWBODY
    jz .declared
    mov rdi, r15
    mov rsi, [r13 + EC.root]
    call json_write
    jmp .after_body
.declared:
    mov rdi, r15
    mov esi, '{'
    call sb_putc
    lea rbx, [r14 + D_ENTRIES]
.field:
    cmp qword [rbx], K_END
    je .fields_done
    cmp qword [rbx], K_FIELD
    jne .field_next
    mov rdi, [r13 + EC.root]
    mov rsi, [rbx + 8]
    mov edx, [rbx + 16]
    call json_get
    test rax, rax
    jz .field_next
    mov r12, rax
    mov rdi, r15
    mov rsi, [rbx + 8]
    mov edx, [rbx + 16]
    call member
    mov rdi, r15
    mov rsi, r12
    call json_write
.field_next:
    add rbx, ENTRY_size
    jmp .field
.fields_done:
    mov rdi, r15
    mov esi, '}'
    call sb_putc
.after_body:

    MEMBER "cfg"
    mov rdi, r15
    mov esi, '{'
    call sb_putc
    lea rbx, [cfg_table]
.setting:
    lea rax, [cfg_table_end]
    cmp rbx, rax
    jae .settings_done
    mov rdi, r15
    mov rsi, [rbx]
    mov rdx, [rbx + 8]
    call member
    mov rax, [rbx + 16]
    mov rsi, [rax]
    mov rdi, r15
    call sb_put_u64
    add rbx, 24
    jmp .setting
.settings_done:
    mov rdi, r15
    mov esi, '}'
    call sb_putc

    MEMBER "q"
    mov rdi, r15
    mov esi, '{'
    call sb_putc
    lea rbx, [r14 + D_ENTRIES]
.query:
    cmp qword [rbx], K_END
    je .queries_done
    cmp qword [rbx], K_QUERY
    jne .query_next
    mov rdi, [rbx + 8]
    mov esi, [rbx + 16]
    call query_get
    test rax, rax
    jz .query_next
    mov r12, rax
    push rdx
    push rdx
    mov rdi, rax
    mov rsi, rdx
    call utf8_valid
    pop rdx
    pop rdx
    test eax, eax
    jz .query_next
    mov rcx, r12
    mov r8, rdx
    mov rdi, r15
    mov rsi, [rbx + 8]
    mov edx, [rbx + 16]
    call string_member
.query_next:
    add rbx, ENTRY_size
    jmp .query
.queries_done:
    mov rdi, r15
    mov esi, '}'
    call sb_putc

    test qword [r14 + D_FLAGS], X_ID
    jz .no_id
    lea rdi, [r13 + EC.id]
    call make_cuid
    lea rax, [r13 + EC.id]
    SMEMBER "id", rax, 24
.no_id:
    cmp qword [r13 + EC.hashed], 0
    je .close
    lea rax, [r13 + EC.hash]
    SMEMBER "hash", rax, [r13 + EC.hashed]
.close:
    cmp qword [r13 + EC.token_len], 0
    je .no_token
    lea rax, [r13 + EC.token]
    SMEMBER "token", rax, [r13 + EC.token_len]
.no_token:
    cmp qword [r13 + EC.code_len], 0
    je .no_code
    lea rax, [r13 + EC.code]
    SMEMBER "code", rax, [r13 + EC.code_len]
.no_code:
    cmp qword [r13 + EC.expires], 0
    je .end
    MEMBER "expires"
    mov rdi, r15
    mov rsi, [r13 + EC.expires]
    call sb_put_u64
.end:
    mov rdi, r15
    mov esi, '}'
    call sb_putc
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; cell(row, column) -> rax = pointer (0 for NULL or no such column), rdx
cell:
    xor eax, eax
    xor edx, edx
    cmp rsi, [db_q + PGQ.ncols]
    jae .out
    shl rsi, 4
    mov rax, [rdi + rsi + ROW_CELLS]
    mov rdx, [rdi + rsi + ROW_CELLS + 8]
.out:
    ret

; refuse(row): roll back, then reply with the error the row names
refuse:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov rbx, rdi
    lea rdi, [sql_rollback]
    mov esi, sql_rollback_len
    call db_script
    mov rdi, rbx
    mov esi, 3
    call cell
    mov [error_extra], rax
    mov [error_extra + 8], rdx
    mov rdi, rbx
    mov esi, 2
    call cell
    test rax, rax
    jz .code
    mov rdi, rax
    mov rsi, rdx
    call parse_u64
    mov [status_override], rax
.code:
    mov rdi, rbx
    xor esi, esi
    call cell
    mov rdi, rax
    mov rsi, rdx
    call parse_u64
    mov r12, rax
    mov rdi, rbx
    mov esi, 1
    call cell
    mov rsi, rax
    mov rdi, r12
    call api_error_msg
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; steps(desc, frame) -> 1 when committed | 0 with the error replied
steps:
    push rbx
    push r12
    push r13
    lea rbx, [rdi + D_ENTRIES]
    mov r12, rsi
    lea rdi, [sql_begin]
    mov esi, sql_begin_len
    call db_script
    test rax, rax
    jnz .lost
.next:
    mov r13, [rbx]
    cmp r13, K_END
    je .commit
    cmp r13, K_CHECK
    jb .skip
    cmp r13, K_UNLINK
    ja .skip
    mov rax, [r12 + EC.json]
    DBP 0, [rax + SB.ptr], [rax + SB.len]
    mov rdi, [rbx + 8]
    mov rsi, [rbx + 16]
    mov edx, 1
    call db_exec
    test rax, rax
    jnz .failed
    mov rdi, [db_q + PGQ.first]
    test rdi, rdi
    jz .skip
    cmp r13, K_CHECK
    je .check
    cmp r13, K_REPLY
    je .reply
    cmp r13, K_UNLINK
    jne .skip
    mov [r12 + EC.unlink], rdi
    jmp .skip
.check:
    cmp qword [rdi + ROW_CELLS], 0
    je .skip
    call refuse
    jmp .no
.reply:
    mov rax, [rdi + ROW_CELLS]
    mov [r12 + EC.reply], rax
    mov rax, [rdi + ROW_CELLS + 8]
    mov [r12 + EC.reply + 8], rax
.skip:
    add rbx, ENTRY_size
    jmp .next
.commit:
    lea rdi, [sql_commit]
    mov esi, sql_commit_len
    call db_script
    test rax, rax
    jnz .failed
    mov eax, 1
    jmp .out
.failed:
    lea rdi, [sql_rollback]
    mov esi, sql_rollback_len
    call db_script
.lost:
    call api_internal
.no:
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; finish(desc, frame): what follows the commit
finish:
    push rbx
    push r12
    push r13
    mov r13, rdi                    ; desc
    mov r12, rsi                    ; frame
    mov rbx, [r12 + EC.unlink]
.unlink:
    test rbx, rbx
    jz .calls
    mov rdi, [rbx + ROW_CELLS]
    mov rsi, [rbx + ROW_CELLS + 8]
    test rdi, rdi
    jz .unlinked
    call unlink_stored
.unlinked:
    mov rbx, [rbx + ROW_NEXT]
    jmp .unlink
.calls:
    lea rbx, [r13 + D_ENTRIES]
.call:
    cmp qword [rbx], K_END
    je .log
    cmp qword [rbx], K_CALL
    jne .call_next
    lea rdi, [r12 + EC.id]
    mov esi, 24
    call [rbx + 8]
    test rax, rax
    jz .call_next
    mov [r12 + EC.reply], rax
    mov [r12 + EC.reply + 8], rdx
.call_next:
    add rbx, ENTRY_size
    jmp .call
.log:
    cmp qword [r13 + D_LOG_LEN], 0
    je .out
    xor edi, edi
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    mov rdi, [r13 + D_LOG]
    mov rsi, [r13 + D_LOG_LEN]
    call log_msg
    test qword [r13 + D_FLAGS], A_MASK
    jz .logged
    lea rdi, [k_user]
    mov esi, k_user_len
    mov rdx, [user + USER.name]
    mov rcx, [user + USER.name_len]
    call log_kv
.logged:
    call log_end
.out:
    pop r13
    pop r12
    pop rbx
    ret

; extras(desc, frame) -> 1 | 0 with the error replied: the values made here
extras:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    test qword [rbx + D_FLAGS], X_TOKEN
    jz .code
    lea rdi, [r12 + EC.token]
    call token_create
    test rax, rax
    js .internal
    mov [r12 + EC.token_len], rax
.code:
    test qword [rbx + D_FLAGS], X_CODE
    jz .expiry
    mov rsi, [st_invites_length]
    cmp rsi, 64
    jbe .length
    mov esi, 64
.length:
    mov [r12 + EC.code_len], rsi
    lea rdi, [r12 + EC.code]
    call random_chars
    test rax, rax
    jnz .internal
.expiry:
    test qword [rbx + D_FLAGS], X_EXPIRY
    jz .yes
    cmp qword [r12 + EC.root], 0
    je .yes
    mov rdi, [r12 + EC.root]
    lea rsi, [k_expires]
    mov edx, k_expires_len
    call json_get
    test rax, rax
    jz .yes
    cmp qword [rax + JSON.type], J_STRING
    jne .yes
    mov rdi, [rax + JSON.ptr]
    mov rsi, [rax + JSON.len]
    call parse_expiry
    mov [r12 + EC.expires], rax
.yes:
    mov eax, 1
    jmp .out
.internal:
    call api_internal
    xor eax, eax
.out:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; parse_expiry(ptr, len) -> milliseconds since 1970 | 0 for "never" and for
; anything that is not a time in the future (upstream's parseExpiry)
parse_expiry:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    mov rdi, rsi
    add rdi, 8
    call sb_new
    mov r13, rax
    mov rdi, rax
    mov rsi, rbx
    mov rdx, r12
    call sb_put
    mov rdi, [r13 + SB.ptr]
    mov rsi, [r13 + SB.len]
    call trim
    mov rbx, rax
    mov r12, rdx
    ; lower case, in the copy
    xor ecx, ecx
.lower:
    cmp rcx, r12
    jae .lowered
    mov al, [rbx + rcx]
    cmp al, 'A'
    jb .next
    cmp al, 'Z'
    ja .next
    or byte [rbx + rcx], 32
.next:
    inc rcx
    jmp .lower
.lowered:
    test r12, r12
    jz .never
    mov rdi, rbx
    mov rsi, r12
    lea rdx, [v_never]
    mov ecx, v_never_len
    call mem_eq
    test eax, eax
    jnz .never
    call time_now_ms
    mov r14, rax
    cmp r12, v_date_len
    jb .duration
    mov rdi, rbx
    mov esi, v_date_len
    lea rdx, [v_date]
    mov ecx, v_date_len
    call mem_eq
    test eax, eax
    jz .duration
    lea rdi, [rbx + v_date_len]
    lea rsi, [r12 - v_date_len]
    call parse_iso_date
    cmp rax, r14
    jle .never
    jmp .out
.duration:
    mov rdi, rbx
    mov rsi, r12
    call parse_duration
    test rax, rax
    jle .never
    add rax, r14
    jmp .out
.never:
    xor eax, eax
.out:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; endpoint_run(param, len, desc)
global endpoint_run
endpoint_run:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, FRAME
    mov rbx, rdx
    mov r12, rsp
    mov [r12 + EC.param], rdi
    mov [r12 + EC.param + 8], rsi
    xor eax, eax
    mov [r12 + EC.root], rax
    mov [r12 + EC.body_len], rax
    mov [r12 + EC.reply], rax
    mov [r12 + EC.unlink], rax
    mov [r12 + EC.hashed], rax
    mov [r12 + EC.token_len], rax
    mov [r12 + EC.code_len], rax
    mov [r12 + EC.expires], rax
    mov qword [user + USER.id_len], 0
    mov qword [user + USER.name_len], 0

    ; the body is checked before the caller is, as upstream does
    mov rdi, rbx
    call has_body
    jz .auth
    mov rax, [body_left]
    cmp qword [body_override], 0
    je .length
    mov rax, [body_override + 8]
.length:
    mov [r12 + EC.body_len], rax
    call read_json
    test rax, rax
    jz .out
    mov [r12 + EC.root], rax
    mov rdi, rbx
    mov rsi, rax
    call validate
    test eax, eax
    jz .schema
.auth:
    mov rax, [rbx + D_FLAGS]
    and eax, A_MASK
    jz .allowed
    call auth_require
    test eax, eax
    jz .out
    mov rax, [rbx + D_FLAGS]
    and eax, A_MASK
    cmp eax, A_ADMIN
    jb .allowed
    ja .super
    cmp qword [user + USER.role], ROLE_ADMIN
    jae .allowed
    mov edi, 3000
    jmp .error
.super:
    cmp qword [user + USER.role], ROLE_SUPERADMIN
    je .allowed
    mov edi, 3015
    jmp .error
.allowed:
    mov rsi, [rbx + D_FLAGS]
    shr rsi, 16
    and esi, 0xffff
    jz .unlimited
    mov rdi, rbx
    mov edx, 1
    mov ecx, 1
    call rate_check
    test eax, eax
    jz .out
.unlimited:
    test qword [rbx + D_FLAGS], X_CLIENT
    jz .client_fine
    call client_valid
    test eax, eax
    jz .schema
.client_fine:
    lea r13, [rbx + D_ENTRIES]
.verify:
    cmp qword [r13], K_END
    je .verified
    cmp qword [r13], K_VERIFY
    jne .verify_next
    mov rdi, [r12 + EC.root]
    call [r13 + 8]
    test rax, rax
    jz .verify_next
    mov [error_extra], rax
    mov [error_extra + 8], rdx
    mov edi, 1022
    jmp .error
.verify_next:
    add r13, ENTRY_size
    jmp .verify
.verified:
    ; hashed outside the transaction: it takes a while
    test qword [rbx + D_FLAGS], X_HASH
    jz .build
    cmp qword [r12 + EC.root], 0
    je .build
    mov rdi, [r12 + EC.root]
    lea rsi, [k_password]
    mov edx, k_password_len
    call json_get
    test rax, rax
    jz .build
    cmp qword [rax + JSON.type], J_STRING
    jne .build
    cmp qword [rax + JSON.len], 0
    je .build
    mov rdi, [rax + JSON.ptr]
    mov rsi, [rax + JSON.len]
    lea rdx, [r12 + EC.hash]
    call password_hash
    test rax, rax
    js .internal
    mov [r12 + EC.hashed], rax
.build:
    mov rdi, rbx
    mov rsi, r12
    call extras
    test eax, eax
    jz .out
    mov rdi, rbx
    mov rsi, r12
    call build
    mov rax, [r12 + EC.json]
    cmp qword [rax + SB.overflow], 0
    jne .schema
    mov rdi, rbx
    mov rsi, r12
    call steps
    test eax, eax
    jz .out
    mov rdi, rbx
    mov rsi, r12
    call finish
    cmp qword [r12 + EC.reply], 0
    je .internal
    mov edi, 200
    mov rsi, [r12 + EC.reply]
    mov rdx, [r12 + EC.reply + 8]
    test qword [rbx + D_FLAGS], X_TEXT
    jnz .text
    call reply_json_db
    jmp .out
.text:
    call reply_text
    jmp .out
.schema:
    mov edi, 1000
.error:
    call api_error
    jmp .out
.internal:
    call api_internal
.out:
    add rsp, FRAME
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
