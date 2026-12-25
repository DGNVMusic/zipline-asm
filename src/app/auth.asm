; Who is asking: API tokens and session cookies (src/server/middleware/user.ts
; and session.ts).
;
; The session cookie is this server's own format, not upstream's iron-session:
; the upstream secret encryption of "session:<session id>:<expiry ms>".

%include "macros.inc"
%include "structs.inc"
%include "db.inc"
%include "app.inc"

extern http_header, res_header, ralloc, sb_new, api_error, api_internal
extern sb_put, sb_put_u64, mem_eq, mem_copy, find_byte, parse_u64, time_now_ms
extern fmt_u64, random_chars, token_decrypt, secret_encrypt, secret_decrypt
extern db_exec, db_text, db_q, db_params, make_cuid
extern json_parse, json_get, req_arena
extern st_secret, st_return_https

%define SESSION_SECONDS (14 * 24 * 60 * 60)
%define SESSION_ID_LEN  32

section .rodata
LSTR h_authorization, "authorization"
LSTR h_cookie, "cookie"
LSTR h_set_cookie, "set-cookie"
LSTR h_user_agent, "user-agent"
LSTR h_client, "x-zipline-client"
LSTR cookie_name, "zipline_session"
LSTR cookie_prefix, "session:"
LSTR k_client, "client"
LSTR k_device, "device"
LSTR k_ua, "ua"
LSTR role_admin, "ADMIN"
LSTR role_superadmin, "SUPERADMIN"
LSTR v_web, "Web"
LSTR v_unknown, "unknown unknown"

SQL sql_by_token, `SELECT "id", "username", "role"::text FROM "User" WHERE "token" = $1`
SQL sql_by_session, `SELECT u."id", u."username", u."role"::text FROM "User" u JOIN "UserSession" s ON s."userId" = u."id" WHERE s."id" = $1`
SQL sql_new_session, `INSERT INTO "UserSession" ("id", "userId", "client", "device", "ua", "oauthProvider", "oidcIdToken") VALUES ($1, $2, $3, $4, $5, $6, $7)`

SQL sql_user, `SELECT json_build_object('id', u."id", 'username', u."username", `, \
    `'createdAt', `, TS_OPEN, `u."createdAt"`, TS_CLOSE, `, `, \
    `'updatedAt', `, TS_OPEN, `u."updatedAt"`, TS_CLOSE, `, `, \
    `'role', u."role", `, \
    `'view', COALESCE((SELECT jsonb_object_agg(key, value) FROM jsonb_each(u."view") WHERE key IN `, \
    `('enabled','disableTextFiles','align','showMimetype','showTags','showFolder','content','embed',`, \
    `'embedMediaOnly','embedTitle','embedDescription','embedColor','embedSiteName','discordComponentEmbed')), '{}'), `, \
    `'quickLinks', u."quickLinks", `, \
    `'sessions', COALESCE((SELECT json_agg(json_build_object('id', s."id", 'createdAt', `, TS_OPEN, `s."createdAt"`, TS_CLOSE, `, `, \
    `'ua', s."ua", 'client', s."client", 'device', s."device", 'userId', s."userId")) FROM "UserSession" s WHERE s."userId" = u."id"), '[]'), `, \
    `'oauthProviders', COALESCE((SELECT json_agg(json_build_object('id', o."id", 'createdAt', `, TS_OPEN, `o."createdAt"`, TS_CLOSE, `, `, \
    `'updatedAt', `, TS_OPEN, `o."updatedAt"`, TS_CLOSE, `, 'userId', o."userId", 'provider', o."provider", `, \
    `'username', o."username", 'oauthId', o."oauthId")) FROM "OAuthProvider" o WHERE o."userId" = u."id"), '[]'), `, \
    `'totpEnabled', u."totpSecret" IS NOT NULL, `, \
    `'passkeys', COALESCE((SELECT json_agg(json_build_object('id', p."id", 'createdAt', `, TS_OPEN, `p."createdAt"`, TS_CLOSE, `, `, \
    `'updatedAt', `, TS_OPEN, `p."updatedAt"`, TS_CLOSE, `, 'lastUsed', `, TS_OPEN, `p."lastUsed"`, TS_CLOSE, `, `, \
    `'name', p."name", 'reg', p."reg", 'userId', p."userId")) FROM "UserPasskey" p WHERE p."userId" = u."id"), '[]'), `, \
    `'quota', (SELECT json_build_object('id', q."id", 'createdAt', `, TS_OPEN, `q."createdAt"`, TS_CLOSE, `, `, \
    `'updatedAt', `, TS_OPEN, `q."updatedAt"`, TS_CLOSE, `, 'filesQuota', q."filesQuota", 'maxBytes', q."maxBytes", `, \
    `'maxFiles', q."maxFiles", 'maxUrls', q."maxUrls", 'userId', q."userId") FROM "UserQuota" q WHERE q."userId" = u."id")`, \
    `)::text FROM "User" u WHERE u."id" = $1`

; Browser rules in the order of the detect-browser package: needle, name, and
; a second word the user agent must contain (or none).
%macro RULE 3
section .rodata
%%needle: db %1
%%needle_len equ $ - %%needle
%%name: db %2
%%name_len equ $ - %%name
%%also: db %3
%%also_len equ $ - %%also
section .data
    dq %%needle, %%needle_len, %%name, %%name_len, %%also, %%also_len
%endmacro
%define RULE_size 48

section .data
align 8
browsers:
    RULE "Edge/", "edge", ""
    RULE "EdgiOS/", "edge-ios", ""
    RULE "SamsungBrowser/", "samsung", ""
    RULE "Edg/", "edge-chromium", ""
    RULE "EdgA/", "edge-chromium", ""
    RULE "OPR/", "opera", ""
    RULE "Chrome/", "chrome", ""
    RULE "Chromium/", "chrome", ""
    RULE "CriOS/", "crios", ""
    RULE "Firefox/", "firefox", ""
    RULE "FxiOS/", "fxios", ""
    RULE "Version/", "ios", "Mobile"
    RULE "Version/", "safari", "Safari"
    RULE "curl/", "curl", ""
browsers_end:

; needle, operating system
%macro OS 2
section .rodata
%%needle: db %1
%%needle_len equ $ - %%needle
%%name: db %2
%%name_len equ $ - %%name
section .data
    dq %%needle, %%needle_len, %%name, %%name_len
%endmacro

align 8
systems:
    OS "iPhone", "iOS"
    OS "iPad", "iOS"
    OS "iPod", "iOS"
    OS "Android", "Android OS"
    OS "Windows NT 10.0", "Windows 10"
    OS "Windows NT 6.3", "Windows 8.1"
    OS "Windows NT 6.1", "Windows 7"
    OS "CrOS", "Chrome OS"
    OS "Linux", "Linux"
    OS "X11", "Linux"
    OS "Macintosh", "Mac OS"
systems_end:

section .bss align=8
global user
user:       resb USER_size
; How the next session was signed in (provider, then ID token), for OAuth;
; pointer 0 for neither. session_start takes it and clears it.
global session_oauth
session_oauth: resq 4
client:     resq 2              ; (pointer, length) x client, device, ua
device:     resq 2
agent:      resq 2
spare:      resq 2

section .text

; find(hay, hay_len, needle, needle_len) -> index | -1
find:
    push rbx
    push r12
    xor eax, eax
    mov r8, rsi
    sub r8, rcx
    jl .no
.at:
    xor ebx, ebx
.compare:
    cmp rbx, rcx
    jae .out
    lea r9, [rax + rbx]
    mov r12b, [rdi + r9]
    cmp r12b, [rdx + rbx]
    jne .next
    inc rbx
    jmp .compare
.next:
    inc rax
    cmp rax, r8
    jle .at
.no:
    mov rax, -1
.out:
    pop r12
    pop rbx
    ret

; get_cookie(name, len) -> rax = value | 0, rdx
FUNC get_cookie
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r13, rdi
    mov r14, rsi
    lea rdi, [h_cookie]
    mov esi, h_cookie_len
    call http_header
    test rax, rax
    jz .none
    mov rbx, rax                    ; cursor
    lea r12, [rax + rdx]
.pair:
    cmp rbx, r12
    jae .none
    cmp byte [rbx], ' '
    je .skip
    cmp byte [rbx], ';'
    je .skip
    mov r15, rbx                    ; end of the pair
.scan:
    cmp r15, r12
    jae .scanned
    cmp byte [r15], ';'
    je .scanned
    inc r15
    jmp .scan
.scanned:
    lea rax, [rbx + r14]
    cmp rax, r15
    jae .next
    cmp byte [rax], '='
    jne .next
    mov rdi, rbx
    mov rsi, r14
    mov rdx, r13
    mov rcx, r14
    call mem_eq
    test eax, eax
    jz .next
    lea rax, [rbx + r14 + 1]
    mov rdx, r15
    sub rdx, rax
    jmp .out
.next:
    mov rbx, r15
    jmp .pair
.skip:
    inc rbx
    jmp .pair
.none:
    xor eax, eax
    xor edx, edx
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; version_text(sb, ptr, end): up to three numbers of [0-9._], padded with 0
version_text:
    push rbx
    push r12
    push r13
    mov rbx, rsi
    mov r12, rdx
    mov r13d, 1                     ; numbers written
.next:
    cmp rbx, r12
    jae .pad
    movzx eax, byte [rbx]
    cmp al, '.'
    je .separator
    cmp al, '_'
    je .separator
    lea ecx, [rax - '0']
    cmp ecx, 9
    ja .pad
    mov rsi, rbx
    mov edx, 1
    call sb_put
    inc rbx
    jmp .next
.separator:
    cmp r13d, 3
    jae .out
    inc r13d
    inc rbx
    SBL "."
    jmp .next
.pad:
    cmp r13d, 3
    jae .out
    inc r13d
    SBL ".0"
    jmp .pad
.out:
    pop r13
    pop r12
    pop rbx
    ret

; detect_client(): fill client, device and ua from the request headers
detect_client:
    push rbx
    push r12
    push r13
    push r14
    push r15
    lea rdi, [h_user_agent]
    mov esi, h_user_agent_len
    call http_header
    test rax, rax
    jnz .have_agent
    lea rax, [v_web]
    xor edx, edx
.have_agent:
    cmp rdx, 1024
    mov ecx, 1024
    cmova rdx, rcx
    mov [agent], rax
    mov [agent + 8], rdx
    mov r12, rax
    mov r13, rdx

    lea rax, [v_unknown]
    mov [client], rax
    mov qword [client + 8], v_unknown_len
    lea rax, [v_web]
    mov [device], rax
    mov qword [device + 8], v_web_len

    lea rbx, [browsers]
.browser:
    lea rax, [browsers_end]
    cmp rbx, rax
    jae .system_done
    mov rdi, r12
    mov rsi, r13
    mov rdx, [rbx]
    mov rcx, [rbx + 8]
    call find
    test rax, rax
    js .next_browser
    mov r14, rax
    mov rdi, r12
    mov rsi, r13
    mov rdx, [rbx + 32]
    mov rcx, [rbx + 40]
    call find
    test rax, rax
    js .next_browser
    mov edi, 96
    call sb_new
    mov r15, rax
    mov rdi, rax
    SBM [rbx + 16], [rbx + 24]
    SBL " "
    mov rsi, r12
    add rsi, r14
    add rsi, [rbx + 8]
    lea rdx, [r12 + r13]
    call version_text
    mov rax, [r15 + SB.ptr]
    mov [client], rax
    mov rax, [r15 + SB.len]
    mov [client + 8], rax
    jmp .system
.next_browser:
    add rbx, RULE_size
    jmp .browser

.system:
    lea rbx, [systems]
.next_system:
    lea rax, [systems_end]
    cmp rbx, rax
    jae .system_done
    mov rdi, r12
    mov rsi, r13
    mov rdx, [rbx]
    mov rcx, [rbx + 8]
    call find
    test rax, rax
    jns .system_found
    add rbx, 32
    jmp .next_system
.system_found:
    mov rax, [rbx + 16]
    mov [device], rax
    mov rax, [rbx + 24]
    mov [device + 8], rax
.system_done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; client_override() -> 1 | 0 when an X-Zipline-Client header is not valid
client_override:
    push rbx
    push r12
    push r13
    lea rdi, [h_client]
    mov esi, h_client_len
    call http_header
    test rax, rax
    jz .ok
    mov rsi, rax
    mov rdi, [req_arena]
    call json_parse
    test rax, rax
    js .bad
    mov rbx, rax
%macro MEMBER 2
    mov rdi, rbx
    lea rsi, [%1]
    mov edx, %1_len
    call json_get
    test rax, rax
    jz .bad
    cmp qword [rax + JSON.type], J_STRING
    jne .bad
    mov rcx, [rax + JSON.ptr]
    mov [%2], rcx
    mov rcx, [rax + JSON.len]
    mov [%2 + 8], rcx
%endmacro
    MEMBER k_client, client
    MEMBER k_device, device
    MEMBER k_ua, spare              ; checked, then ignored as upstream does
.ok:
    mov eax, 1
    jmp .out
.bad:
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; client_valid() -> 1 | 0: detect the client and apply the header
FUNC client_valid
    sub rsp, 8
    call detect_client
    call client_override
    add rsp, 8
    ret

; set_session_cookie(value, len, max_age)
set_session_cookie:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    lea rdi, [r12 + 128]
    call sb_new
    push rax
    mov rdi, rax
    SBL "zipline_session="
    SBM rbx, r12
    SBL "; Max-Age="
    mov rsi, r13
    call sb_put_u64
    SBL "; Path=/; HttpOnly; SameSite=Lax"
    cmp qword [st_return_https], 0
    je .insecure
    SBL "; Secure"
.insecure:
    pop rax
    mov rdx, [rax + SB.ptr]
    mov rcx, [rax + SB.len]
    lea rdi, [h_set_cookie]
    mov esi, h_set_cookie_len
    call res_header
    pop r13
    pop r12
    pop rbx
    ret

; session_clear()
FUNC session_clear
    lea rdi, [cookie_name]
    xor esi, esi
    xor edx, edx
    jmp set_session_cookie

; session_start(user_id, len) -> 0 | -errno
; A new session row and its cookie; other sessions of the user are kept.
; client_valid must have run.
FUNC session_start
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov r12, rdi
    mov r13, rsi
    mov edi, 512
    call ralloc
    mov rbx, rax                    ; [0] session id, [64] plaintext, [192] cookie
    mov rdi, rax
    mov esi, SESSION_ID_LEN
    call random_chars
    test rax, rax
    jnz .out
    DBP 0, rbx, SESSION_ID_LEN
    DBP 1, r12, r13
    DBP 2, [client], [client + 8]
    DBP 3, [device], [device + 8]
    DBP 4, [agent], [agent + 8]
    DBP 5, [session_oauth], [session_oauth + 8]
    DBP 6, [session_oauth + 16], [session_oauth + 24]
    mov qword [session_oauth], 0
    mov qword [session_oauth + 16], 0
    DBCALL db_exec, sql_new_session, 7
    test rax, rax
    jnz .out

    lea rdi, [rbx + 64]
    lea rsi, [cookie_prefix]
    mov edx, cookie_prefix_len
    call mem_copy
    mov rdi, rax
    mov rsi, rbx
    mov edx, SESSION_ID_LEN
    call mem_copy
    mov byte [rax], ':'
    lea r14, [rax + 1]
    call time_now_ms
    add rax, SESSION_SECONDS * 1000
    mov rsi, rax                    ; append the expiry
    mov rdi, r14
    call fmt_u64
    lea rsi, [rbx + 64]
    sub rax, rsi
    mov r14, rax                    ; plaintext length
    lea rdi, [rbx + 64]
    mov rsi, r14
    mov rdx, [st_secret]
    mov rcx, [st_secret + 8]
    lea r8, [rbx + 192]
    call secret_encrypt
    test rax, rax
    js .out
    lea rdi, [rbx + 192]
    mov rsi, rax
    mov edx, SESSION_SECONDS
    call set_session_cookie
    xor eax, eax
.out:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; session_id() -> rax = the session named by a valid cookie | 0, rdx = length
FUNC session_id
    push rbx
    push r12
    push r13
    lea rdi, [cookie_name]
    mov esi, cookie_name_len
    call get_cookie
    test rax, rax
    jz .none
    cmp rdx, 512
    ja .none
    mov rbx, rax
    mov r12, rdx
    lea rdi, [rdx + 16]
    call ralloc
    mov r13, rax                    ; plaintext
    mov rdi, rbx
    mov rsi, r12
    mov rdx, [st_secret]
    mov rcx, [st_secret + 8]
    mov r8, r13
    call secret_decrypt
    cmp rax, cookie_prefix_len + SESSION_ID_LEN + 2
    jl .none
    mov r12, rax
    mov rdi, r13
    mov esi, cookie_prefix_len
    lea rdx, [cookie_prefix]
    mov ecx, cookie_prefix_len
    call mem_eq
    test eax, eax
    jz .none
    cmp byte [r13 + cookie_prefix_len + SESSION_ID_LEN], ':'
    jne .none
    lea rdi, [r13 + cookie_prefix_len + SESSION_ID_LEN + 1]
    lea rsi, [r12 - cookie_prefix_len - SESSION_ID_LEN - 1]
    call parse_u64
    test rax, rax
    js .none
    mov rbx, rax
    call time_now_ms
    cmp rax, rbx
    jae .none
    lea rax, [r13 + cookie_prefix_len]
    mov edx, SESSION_ID_LEN
    jmp .out
.none:
    xor eax, eax
    xor edx, edx
.out:
    pop r13
    pop r12
    pop rbx
    ret

; load_user() -> 1 when db_q holds a row (id, username, role), else 0
load_user:
    push rbx
    mov rbx, [db_q + PGQ.first]
    test rbx, rbx
    jz .none
%assign field 0
%rep 2
    mov rax, [rbx + 8 + field * 16]
    mov [user + USER.id + field * 16], rax
    mov rax, [rbx + 16 + field * 16]
    mov [user + USER.id + field * 16 + 8], rax
  %assign field field + 1
%endrep
    mov qword [user + USER.role], ROLE_USER
    mov rdi, [rbx + 40]
    mov rsi, [rbx + 48]
    lea rdx, [role_admin]
    mov ecx, role_admin_len
    call mem_eq
    test eax, eax
    jz .not_admin
    mov qword [user + USER.role], ROLE_ADMIN
.not_admin:
    mov rdi, [rbx + 40]
    mov rsi, [rbx + 48]
    lea rdx, [role_superadmin]
    mov ecx, role_superadmin_len
    call mem_eq
    test eax, eax
    jz .done
    mov qword [user + USER.role], ROLE_SUPERADMIN
.done:
    mov eax, 1
    pop rbx
    ret
.none:
    xor eax, eax
    pop rbx
    ret

; auth_require() -> 1 with `user` filled | 0 with the error replied
FUNC auth_require
    push rbx
    push r12
    push r13
    mov qword [user + USER.session], 0
    mov qword [user + USER.session_len], 0
    lea rdi, [h_authorization]
    mov esi, h_authorization_len
    call http_header
    test rax, rax
    jz .cookie
    test rdx, rdx
    jz .cookie

    mov rbx, rax
    mov r12, rdx
    mov edi, 512
    call ralloc
    mov r13, rax
    mov rdi, rbx
    mov rsi, r12
    mov rdx, [st_secret]
    mov rcx, [st_secret + 8]
    mov r8, r13
    call token_decrypt
    test rax, rax
    js .invalid_token
    DBP 0, r13, rax
    DBCALL db_exec, sql_by_token, 1
    test rax, rax
    jnz .failed
    call load_user
    test eax, eax
    jz .invalid_token
    jmp .ok

.cookie:
    call session_id
    test rax, rax
    jz .no_session
    mov [user + USER.session], rax
    mov [user + USER.session_len], rdx
    DBP 0, [user + USER.session], [user + USER.session_len]
    DBCALL db_exec, sql_by_session, 1
    test rax, rax
    jnz .failed
    call load_user
    test eax, eax
    jz .invalid_token
.ok:
    mov eax, 1
    jmp .out
.no_session:
    mov edi, 2000
    jmp .error
.invalid_token:
    mov edi, 2001
.error:
    call api_error
    xor eax, eax
    jmp .out
.failed:
    call api_internal
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; user_json(id, len) -> rax = the user as upstream serialises it, rdx | 0
FUNC user_json
    DBP 0, rdi, rsi
    DBCALL db_text, sql_user, 1
    test rax, rax
    jns .out
    xor eax, eax
.out:
    ret
