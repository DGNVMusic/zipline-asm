; /api/setup, /api/auth/*, /api/user, its token and its sessions.

%include "macros.inc"
%include "structs.inc"
%include "crypto.inc"
%include "db.inc"
%include "app.inc"

extern read_json, json_string, json_trimmed, json_get
extern api_error, api_internal, reply_json, reply_json_db
extern sb_new, sb_put, sb_put_u64, json_escape, ralloc, res_header
extern db_exec, db_text, db_q, db_params, db_script, make_cuid
extern auth_require, user, user_json, session_start, session_clear, session_id
extern client_valid, get_cookie
extern password_hash, password_verify, token_create, token_encrypt
extern hmac, sha1_desc, time_now, mem_eq
extern st_secret, oidc_logout_url
extern log_begin, log_msg, log_kv, log_end

section .rodata
LSTR log_name, "auth"
LSTR k_username, "username"
LSTR k_password, "password"
LSTR k_code, "code"
LSTR k_session, "sessionId"
LSTR k_all, "all"
LSTR h_cache, "cache-control"
LSTR v_no_store, "no-store"
LSTR v_oidc, "OIDC"
LSTR cookie_token, "zipline_token"
LSTR msg_setup_done, "first setup complete"
LSTR msg_login, "user logged in successfully"
LSTR msg_login_bad, "invalid login attempt"
LSTR msg_totp_bad, "invalid totp code"
LSTR msg_logout, "user logged out"
LSTR msg_reset, "user reset their token"

SQL sql_first, `SELECT "firstSetup" FROM "Zipline" LIMIT 1`
SQL sql_begin, `BEGIN`
SQL sql_commit, `COMMIT`
SQL sql_rollback, `ROLLBACK`
SQL sql_claim, `UPDATE "Zipline" SET "firstSetup" = false, "updatedAt" = now() WHERE "firstSetup" = true RETURNING "id"`
SQL sql_superadmin, `INSERT INTO "User" ("id", "updatedAt", "username", "password", "token", "role") VALUES ($1, now(), $2, $3, $4, 'SUPERADMIN')`
SQL sql_login, `SELECT "id", "password", "totpSecret" FROM "User" WHERE "username" = $1`
SQL sql_logout, `DELETE FROM "UserSession" WHERE "userId" = $1 AND "id" = $2 RETURNING "oauthProvider"::text, "oidcIdToken"`
SQL sql_token, `SELECT "token" FROM "User" WHERE "id" = $1`
SQL sql_set_token, `UPDATE "User" SET "token" = $1, "updatedAt" = now() WHERE "id" = $2`

%define SESSION_OBJECT `json_build_object('id', s."id", 'createdAt', `, TS_OPEN, `s."createdAt"`, TS_CLOSE, `, 'ua', s."ua", 'client', s."client", 'device', s."device", 'userId', s."userId")`

SQL sql_sessions, `SELECT json_build_object('current', (SELECT `, SESSION_OBJECT, \
    ` FROM "UserSession" s WHERE s."userId" = $1 AND s."id" = $2), 'other', COALESCE((SELECT json_agg(`, SESSION_OBJECT, \
    `) FROM "UserSession" s WHERE s."userId" = $1 AND s."id" IS DISTINCT FROM $2), '[]'))::text`
SQL sql_drop_others, `DELETE FROM "UserSession" WHERE "userId" = $1 AND "id" <> $2`
SQL sql_has_session, `SELECT 1 FROM "UserSession" WHERE "userId" = $1 AND "id" = $2`
SQL sql_drop_session, `DELETE FROM "UserSession" WHERE "userId" = $1 AND "id" = $2`

section .bss align=8
new_id:   resb 24

section .text

; note(msg, len, username, username_len): an info line about a user
note:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    xor edi, edi
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    mov rdi, rbx
    mov rsi, r12
    call log_msg
    lea rdi, [k_username]
    mov esi, k_username_len
    mov rdx, r13
    mov rcx, r14
    call log_kv
    call log_end
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; reply_wrapped(prefix, prefix_len, json, json_len, suffix, suffix_len)
reply_wrapped:
    push rbx
    push r12
    push r13
    push r14
    push r15
    push rbp
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    mov r15, r8
    mov rbp, r9
    lea rdi, [rsi + rcx]
    add rdi, r9
    add rdi, 16
    call sb_new
    mov rdi, rax
    SBM rbx, r12
    SBM r13, r14
    SBM r15, rbp
    mov rsi, [rdi + SB.ptr]         ; the appends preserved rdi, not rax
    mov rdx, [rdi + SB.len]
    mov edi, 200
    call reply_json_db
    add rsp, 8
    pop rbp
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; first_setup() -> 1 | 0 | -errno
first_setup:
    sub rsp, 8
    DBCALL db_text, sql_first, 0
    add rsp, 8
    test rax, rax
    jle .out
    xor ecx, ecx
    cmp byte [rax], 't'
    sete cl
    mov rax, rcx
.out:
    ret

; GET /api/setup
FUNC api_setup_get
    sub rsp, 8
    call first_setup
    add rsp, 8
    test rax, rax
    js api_internal
    jz .done
    STRING rsi, edx, `{"firstSetup":true}`
    mov edi, 200
    jmp reply_json
.done:
    mov edi, 9001
    jmp api_error

struc SU
    .user     resq 2
    .pass     resq 2
    .hash     resb 128
    .token    resb 80
    .hash_len resq 1
    .token_len resq 1
    .pad      resq 1
endstruc

; POST /api/setup {username, password}
FUNC api_setup_post
    push rbx
    sub rsp, SU_size
    call read_json
    test rax, rax
    jz .out
    mov rbx, rax
%macro REQUIRED 2
    mov rdi, rbx
    lea rsi, [%1]
    mov edx, %1_len
    call json_trimmed
    cmp rax, 0
    je .schema
    cmp rax, -1
    je .schema
    mov [rsp + %2], rax
    mov [rsp + %2 + 8], rdx
%endmacro
    REQUIRED k_username, SU.user
    REQUIRED k_password, SU.pass
    RATE 1, 5, 1, 0, .out

    mov rdi, [rsp + SU.pass]
    mov rsi, [rsp + SU.pass + 8]
    lea rdx, [rsp + SU.hash]
    call password_hash
    test rax, rax
    js .failed
    mov [rsp + SU.hash_len], rax
    lea rdi, [rsp + SU.token]
    call token_create
    test rax, rax
    js .failed
    mov [rsp + SU.token_len], rax

    DBCALL db_script, sql_begin, 0
    test rax, rax
    jnz .failed
    DBCALL db_exec, sql_claim, 0
    test rax, rax
    jnz .abort
    cmp qword [db_q + PGQ.nrows], 0
    je .forbidden
    lea rdi, [new_id]
    call make_cuid
    lea rax, [new_id]
    DBP 0, rax, 24
    DBP 1, [rsp + SU.user], [rsp + SU.user + 8]
    lea rax, [rsp + SU.hash]
    DBP 2, rax, [rsp + SU.hash_len]
    lea rax, [rsp + SU.token]
    DBP 3, rax, [rsp + SU.token_len]
    DBCALL db_exec, sql_superadmin, 4
    test rax, rax
    jnz .abort
    DBCALL db_script, sql_commit, 0
    test rax, rax
    jnz .failed

    STRING rdi, esi, "first setup complete"
    mov rdx, [rsp + SU.user]
    mov rcx, [rsp + SU.user + 8]
    call note
    lea rdi, [new_id]
    mov esi, 24
    call user_json
    test rax, rax
    jz .failed
    mov rbx, rdx
    mov rdx, rax
    mov rcx, rbx
    STRING rdi, esi, `{"firstSetup":false,"user":`
    STRING r8, r9d, `}`
    call reply_wrapped
    jmp .out
.forbidden:
    DBCALL db_script, sql_rollback, 0
    mov edi, 9001
    call api_error
    jmp .out
.abort:
    DBCALL db_script, sql_rollback, 0
.failed:
    call api_internal
    jmp .out
.schema:
    mov edi, 1000
    call api_error
.out:
    add rsp, SU_size
    pop rbx
    ret

; totp_value(key, key_len, counter) -> 0 .. 999999   (RFC 4226, SHA-1)
FUNC totp_value
    push rbx
    push r12
    sub rsp, 40                     ; [0] counter, [8] mac
    mov rbx, rdi
    mov r12, rsi
    bswap rdx
    mov [rsp], rdx
    lea rdi, [sha1_desc]
    mov rsi, rbx
    mov rdx, r12
    mov rcx, rsp
    mov r8d, 8
    lea r9, [rsp + 8]
    call hmac
    movzx eax, byte [rsp + 8 + 19]
    and eax, 15
    mov eax, [rsp + 8 + rax]
    bswap eax
    and eax, 0x7fffffff
    xor edx, edx
    mov ecx, 1000000
    div ecx
    mov eax, edx
    add rsp, 40
    pop r12
    pop rbx
    ret

; totp_verify(code, code_len, secret, secret_len) -> 1 | 0
; The secret is base32. As upstream, the neighbouring 30 s steps count too.
FUNC totp_verify
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 128                    ; the key
    cmp rsi, 6
    jne .no
    mov r10, rdx                    ; secret
    mov r11, rcx                    ; its length
    xor ebx, ebx                    ; the code as a number
    xor eax, eax
.digit:
    movzx ecx, byte [rdi + rax]
    sub ecx, '0'
    cmp ecx, 9
    ja .no
    imul ebx, ebx, 10
    add ebx, ecx
    inc eax
    cmp eax, 6
    jb .digit

    xor r12d, r12d                  ; key bytes
    xor r13d, r13d                  ; bit buffer
    xor r14d, r14d                  ; bits held
    xor r8d, r8d
.char:
    cmp r8, r11
    jae .decoded
    movzx eax, byte [r10 + r8]
    inc r8
    cmp eax, '='
    je .char
    lea ecx, [rax - '2']
    cmp ecx, 5
    ja .letter
    add ecx, 26
    jmp .value
.letter:
    or eax, 32
    lea ecx, [rax - 'a']
    cmp ecx, 25
    ja .no
.value:
    shl r13d, 5
    or r13d, ecx
    add r14d, 5
    cmp r14d, 8
    jb .char
    sub r14d, 8
    cmp r12d, 128
    jae .no
    mov eax, r13d
    mov ecx, r14d
    shr eax, cl
    mov [rsp + r12], al
    inc r12d
    jmp .char
.decoded:
    test r12d, r12d
    jz .no
    call time_now
    sub rax, 30
    xor edx, edx
    mov ecx, 30
    div rcx
    mov r13, rax                    ; first step
    mov r14d, 3
.step:
    mov rdi, rsp
    mov rsi, r12
    mov rdx, r13
    call totp_value
    cmp eax, ebx
    je .yes
    inc r13
    dec r14d
    jnz .step
.no:
    xor eax, eax
    jmp .out
.yes:
    mov eax, 1
.out:
    add rsp, 128
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

struc LG
    .user   resq 2
    .pass   resq 2
    .code   resq 2
    .id     resq 2
    .secret resq 2
    .json   resq 2
endstruc

; POST /api/auth/login {username, password, code?}
FUNC api_login
    push rbx
    push r12
    push r13
    sub rsp, LG_size
    call client_valid
    test eax, eax
    jz .schema
    call read_json
    test rax, rax
    jz .out
    mov rbx, rax
    REQUIRED k_username, LG.user
    REQUIRED k_password, LG.pass
    mov qword [rsp + LG.code], 0
    mov rdi, rbx
    lea rsi, [k_code]
    mov edx, k_code_len
    call json_string
    cmp rax, -1
    je .schema
    test rax, rax
    jz .no_code
    test rdx, rdx
    jz .schema
    mov [rsp + LG.code], rax
    mov [rsp + LG.code + 8], rdx
.no_code:
    RATE 2, 10, 7, 0, .out

    DBP 0, [rsp + LG.user], [rsp + LG.user + 8]
    DBCALL db_exec, sql_login, 1
    test rax, rax
    jnz .failed
    mov r12, [db_q + PGQ.first]
    test r12, r12
    jz .unknown
    mov r13, [r12 + ROW_CELLS + CELL_SIZE]       ; password hash
    test r13, r13
    jz .unknown
    mov rax, [r12 + ROW_CELLS]
    mov [rsp + LG.id], rax
    mov rax, [r12 + ROW_CELLS + 8]
    mov [rsp + LG.id + 8], rax
    mov rax, [r12 + ROW_CELLS + 2 * CELL_SIZE]
    mov [rsp + LG.secret], rax
    mov rax, [r12 + ROW_CELLS + 2 * CELL_SIZE + 8]
    mov [rsp + LG.secret + 8], rax

    mov rdi, [rsp + LG.pass]
    mov rsi, [rsp + LG.pass + 8]
    mov rdx, r13
    mov rcx, [r12 + ROW_CELLS + CELL_SIZE + 8]
    call password_verify
    cmp rax, 0
    jl .failed
    je .wrong

    cmp qword [rsp + LG.secret], 0
    je .signed_in
    cmp qword [rsp + LG.secret + 8], 0
    je .signed_in
    cmp qword [rsp + LG.code], 0
    je .ask_code
    mov rdi, [rsp + LG.code]
    mov rsi, [rsp + LG.code + 8]
    mov rdx, [rsp + LG.secret]
    mov rcx, [rsp + LG.secret + 8]
    call totp_verify
    test eax, eax
    jz .wrong_code

.signed_in:
    ; the user as it was before this session, as upstream returns it
    mov rdi, [rsp + LG.id]
    mov rsi, [rsp + LG.id + 8]
    call user_json
    test rax, rax
    jz .failed
    mov [rsp + LG.json], rax
    mov [rsp + LG.json + 8], rdx
    mov rdi, [rsp + LG.id]
    mov rsi, [rsp + LG.id + 8]
    call session_start
    test rax, rax
    jnz .failed
    STRING rdi, esi, "user logged in successfully"
    mov rdx, [rsp + LG.user]
    mov rcx, [rsp + LG.user + 8]
    call note
    STRING rdi, esi, `{"user":`
    mov rdx, [rsp + LG.json]
    mov rcx, [rsp + LG.json + 8]
    STRING r8, r9d, `}`
    call reply_wrapped
    jmp .out
.ask_code:
    STRING rsi, edx, `{"totp":true}`
    mov edi, 200
    call reply_json
    jmp .out
.wrong_code:
    STRING rdi, esi, "invalid totp code"
    mov rdx, [rsp + LG.user]
    mov rcx, [rsp + LG.user + 8]
    call note
    mov edi, 1045
    call api_error
    jmp .out
.wrong:
    STRING rdi, esi, "invalid login attempt"
    mov rdx, [rsp + LG.user]
    mov rcx, [rsp + LG.user + 8]
    call note
.unknown:
    mov edi, 1044
    call api_error
    jmp .out
.failed:
    call api_internal
    jmp .out
.schema:
    mov edi, 1000
    call api_error
.out:
    add rsp, LG_size
    pop r13
    pop r12
    pop rbx
    ret

; GET /api/auth/logout
FUNC api_logout
    push rbx
    push r12
    push r13
    xor r12d, r12d                  ; where an OpenID Connect session ends
    call auth_require
    test eax, eax
    jz .out
    cmp qword [user + USER.session], 0
    je .cleared
    DBP 0, [user + USER.id], [user + USER.id_len]
    DBP 1, [user + USER.session], [user + USER.session_len]
    DBCALL db_exec, sql_logout, 2
    test rax, rax
    jnz .failed
    mov rbx, [db_q + PGQ.first]
    test rbx, rbx
    jz .cleared
    mov rdi, [rbx + ROW_CELLS]
    test rdi, rdi
    jz .cleared
    mov rsi, [rbx + ROW_CELLS + 8]
    lea rdx, [v_oidc]
    mov ecx, v_oidc_len
    call mem_eq
    test eax, eax
    jz .cleared
    mov rdi, [rbx + ROW_CELLS + CELL_SIZE]
    mov rsi, [rbx + ROW_CELLS + CELL_SIZE + 8]
    call oidc_logout_url
    mov r12, rax
    mov r13, rdx
.cleared:
    call session_clear
    STRING rdi, esi, "user logged out"
    mov rdx, [user + USER.name]
    mov rcx, [user + USER.name_len]
    call note
    lea rdi, [h_cache]
    mov esi, h_cache_len
    lea rdx, [v_no_store]
    mov ecx, v_no_store_len
    call res_header
    test r12, r12
    jnz .elsewhere
    STRING rsi, edx, `{"loggedOut":true}`
    mov edi, 200
    call reply_json
    jmp .out
.elsewhere:
    imul rdi, r13, 6
    add rdi, 64
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBL `{"loggedOut":true,"redirectUrl":"`
    mov rsi, r12
    mov rdx, r13
    call json_escape
    SBL `"}`
    mov rsi, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    mov edi, 200
    call reply_json
    jmp .out
.failed:
    call api_internal
.out:
    pop r13
    pop r12
    pop rbx
    ret

; GET /api/user -> {"user": ..., "token": <the zipline_token cookie, if any>}
FUNC api_user_get
    push rbx
    push r12
    push r13
    call auth_require
    test eax, eax
    jz .out
    mov rdi, [user + USER.id]
    mov rsi, [user + USER.id_len]
    call user_json
    test rax, rax
    jz .failed
    mov rbx, rax
    mov r12, rdx
    lea rdi, [cookie_token]
    mov esi, cookie_token_len
    call get_cookie
    mov r13, rax
    push rdx
    push rdx
    imul rdi, rdx, 6
    add rdi, r12
    add rdi, 64
    call sb_new
    pop rdx
    pop rdx
    mov rdi, rax
    push rax
    push rdx
    SBL `{"user":`
    SBM rbx, r12
    pop rdx
    test r13, r13
    jz .close
    push rdx
    push rdx
    SBL `,"token":"`
    pop rdx
    pop rdx
    mov rsi, r13
    call json_escape
    SBL `"`
.close:
    SBL "}"
    pop rax
    mov rsi, [rax + SB.ptr]
    mov rdx, [rax + SB.len]
    mov edi, 200
    call reply_json_db
    jmp .out
.failed:
    call api_internal
.out:
    pop r13
    pop r12
    pop rbx
    ret

; encrypted_token(token, len) -> rax = the API token string, rdx | 0
encrypted_token:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov edi, 800
    call ralloc
    mov r13, rax
    mov rdi, rbx
    mov rsi, r12
    mov rdx, [st_secret]
    mov rcx, [st_secret + 8]
    mov r8, r13
    call token_encrypt
    mov rdx, rax
    test rax, rax
    mov rax, r13
    jns .out
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; GET /api/user/token
FUNC api_token_get
    push rbx
    push r12
    push r13
    call auth_require
    test eax, eax
    jz .out
    DBP 0, [user + USER.id], [user + USER.id_len]
    DBCALL db_text, sql_token, 1
    test rax, rax
    jle .missing
    mov rdi, rax
    mov rsi, rdx
    call encrypted_token
    test rax, rax
    jz .failed
    mov rbx, rax                    ; base64 and dots: nothing to escape
    mov r12, rdx
    STRING rdi, esi, `{"token":"`
    mov rdx, rbx
    mov rcx, r12
    STRING r8, r9d, `"}`
    call reply_wrapped
    jmp .out
.missing:
    mov edi, 9004
    call api_error
    jmp .out
.failed:
    call api_internal
.out:
    pop r13
    pop r12
    pop rbx
    ret

; PATCH /api/user/token: a new token, which invalidates the old API tokens
FUNC api_token_patch
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 80
    call auth_require
    test eax, eax
    jz .out
    RATE 3, 1, 1, 1, .out
    mov rdi, rsp
    call token_create
    test rax, rax
    js .failed
    mov rbx, rax                    ; length
    mov rax, rsp
    DBP 0, rax, rbx
    DBP 1, [user + USER.id], [user + USER.id_len]
    DBCALL db_exec, sql_set_token, 2
    test rax, rax
    jnz .failed
    STRING rdi, esi, "user reset their token"
    mov rdx, [user + USER.name]
    mov rcx, [user + USER.name_len]
    call note
    mov rdi, [user + USER.id]
    mov rsi, [user + USER.id_len]
    call user_json
    test rax, rax
    jz .failed
    mov r12, rax
    mov r13, rdx
    mov rdi, rsp
    mov rsi, rbx
    call encrypted_token
    test rax, rax
    jz .failed
    mov r14, rax
    mov r15, rdx
    lea rdi, [r13 + r15 + 64]
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBL `{"user":`
    SBM r12, r13
    SBL `,"token":"`
    SBM r14, r15
    SBL `"}`
    mov rsi, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    mov edi, 200
    call reply_json_db
    jmp .out
.failed:
    call api_internal
.out:
    add rsp, 80
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; reply_sessions(): {"current": ..., "other": [...]} for the signed-in user
reply_sessions:
    sub rsp, 8
    DBP 0, [user + USER.id], [user + USER.id_len]
    DBP 1, [user + USER.session], [user + USER.session_len]
    DBCALL db_text, sql_sessions, 2
    test rax, rax
    jle .failed
    mov rsi, rax
    mov edi, 200
    call reply_json_db
    add rsp, 8
    ret
.failed:
    add rsp, 8
    jmp api_internal

; GET /api/user/sessions
FUNC api_sessions_get
    sub rsp, 8
    call auth_require
    add rsp, 8
    test eax, eax
    jnz reply_sessions
    ret

; DELETE /api/user/sessions {sessionId?, all?}
FUNC api_sessions_delete
    push rbx
    push r12
    push r13
    call auth_require
    test eax, eax
    jz .out
    call read_json
    test rax, rax
    jz .out
    mov rbx, rax
    mov rdi, rax
    lea rsi, [k_all]
    mov edx, k_all_len
    call json_get
    test rax, rax
    jz .one
    cmp qword [rax + JSON.type], J_FALSE
    je .one
    cmp qword [rax + JSON.type], J_TRUE
    jne .schema
    DBP 0, [user + USER.id], [user + USER.id_len]
    DBP 1, [user + USER.session], [user + USER.session_len]
    DBCALL db_exec, sql_drop_others, 2
    test rax, rax
    jnz .failed
    jmp .listed
.one:
    mov rdi, rbx
    lea rsi, [k_session]
    mov edx, k_session_len
    call json_string
    cmp rax, -1
    je .schema
    mov r12, rax
    mov r13, rdx
    test rax, rax
    jz .not_found
    mov rdi, rax
    mov rsi, rdx
    mov rdx, [user + USER.session]
    mov rcx, [user + USER.session_len]
    call mem_eq
    test eax, eax
    jnz .current
    DBP 0, [user + USER.id], [user + USER.id_len]
    DBP 1, r12, r13
    DBCALL db_exec, sql_has_session, 2
    test rax, rax
    jnz .failed
    cmp qword [db_q + PGQ.nrows], 0
    je .not_found
    DBCALL db_exec, sql_drop_session, 2
    test rax, rax
    jnz .failed
.listed:
    call reply_sessions
    jmp .out
.current:
    mov edi, 1021
    call api_error
    jmp .out
.not_found:
    mov edi, 1031
    call api_error
    jmp .out
.schema:
    mov edi, 1000
    call api_error
    jmp .out
.failed:
    call api_internal
.out:
    pop r13
    pop r12
    pop rbx
    ret
