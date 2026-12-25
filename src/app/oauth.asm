; Sign-in with Discord, Google, GitHub or an OpenID Connect provider
; (upstream's server/plugins/oauth.ts and routes/api/auth/oauth/*), and the
; linked providers of an account.
;
; Upstream keeps the pending sign-in in its session cookie. The session cookie
; here only exists once somebody is signed in, so the nonce, the provider, the
; PKCE verifier and the linking session travel in a second cookie, encrypted
; with the server secret.
;
; ZIPLINE_OAUTH_TEST_URL, for tests, stands in for "https://" in the providers'
; fixed token, profile and avatar URLs.

%include "macros.inc"
%include "structs.inc"
%include "db.inc"
%include "app.inc"
%include "client.inc"

extern http_header, res_header, ralloc, sb_new, sb_put, sb_putc, sb_put_u64
extern api_error, api_error_msg, api_internal, status_override
extern reply_json, reply_json_db, reply_redirect, query_get, read_json, json_string
extern json_parse, json_get, json_escape, req_arena
extern secret_encrypt, secret_decrypt, token_create, session_start, session_id
extern session_oauth, client_valid, get_cookie, auth_require, user
extern db_exec, db_text, db_script, db_q, db_conn, db_params, make_cuid
extern http_fetch, net_error, net_error_len
extern env_get, mem_eq, mem_eq_nocase, mem_copy, find_byte, parse_u64, fmt_u64
extern time_now_ms, random_chars, random_bytes, b64_encode, hash_oneshot, sha256_desc, trim
extern log_begin, log_msg, log_kv, log_end
extern st_secret, st_return_https, st_features_oauth_registration, st_oauth_login_only
extern st_oauth_discord_client_id, st_oauth_discord_client_secret, st_oauth_discord_redirect_uri
extern st_oauth_discord_allowed_ids, st_oauth_discord_denied_ids
extern st_oauth_github_client_id, st_oauth_github_client_secret, st_oauth_github_redirect_uri
extern st_oauth_google_client_id, st_oauth_google_client_secret, st_oauth_google_redirect_uri
extern st_oauth_oidc_client_id, st_oauth_oidc_client_secret, st_oauth_oidc_redirect_uri
extern st_oauth_oidc_authorize_url, st_oauth_oidc_token_url, st_oauth_oidc_userinfo_url
extern st_oauth_oidc_end_session_url

%define P_DISCORD 0
%define P_GITHUB  1
%define P_GOOGLE  2
%define P_OIDC    3

%define COOKIE_SECONDS 3600
%define NONCE_LEN      32
%define VERIFIER_LEN   43          ; 32 random bytes in base64url
%define SESSION_ID_LEN 32
%define TOKEN_CAP      (256 << 10) ; a token or profile answer
%define AVATAR_CAP     (4 << 20)
%define TIMEOUT        30

struc PD
    .enum       resq 2             ; the OAuthProviderType
    .path       resq 2             ; in /api/auth/oauth/<path>
    .client_id  resq 1             ; settings: (pointer, length)
    .secret     resq 1
    .redirect   resq 1
    .unset      resq 2             ; the "not configured" message
endstruc

section .rodata
LSTR e_discord, "DISCORD"
LSTR e_github, "GITHUB"
LSTR e_google, "GOOGLE"
LSTR e_oidc, "OIDC"
LSTR p_discord, "discord"
LSTR p_github, "github"
LSTR p_google, "google"
LSTR p_oidc, "oidc"
LSTR m_discord, "Discord OAuth is not configured."
LSTR m_github, "GitHub OAuth is not configured."
LSTR m_google, "Google OAuth is not configured."
LSTR m_oidc, "OpenID Connect OAuth is not configured."

section .data
align 8
providers:
    dq e_discord, e_discord_len, p_discord, p_discord_len
    dq st_oauth_discord_client_id, st_oauth_discord_client_secret, st_oauth_discord_redirect_uri
    dq m_discord, m_discord_len
    dq e_github, e_github_len, p_github, p_github_len
    dq st_oauth_github_client_id, st_oauth_github_client_secret, st_oauth_github_redirect_uri
    dq m_github, m_github_len
    dq e_google, e_google_len, p_google, p_google_len
    dq st_oauth_google_client_id, st_oauth_google_client_secret, st_oauth_google_redirect_uri
    dq m_google, m_google_len
    dq e_oidc, e_oidc_len, p_oidc, p_oidc_len
    dq st_oauth_oidc_client_id, st_oauth_oidc_client_secret, st_oauth_oidc_redirect_uri
    dq m_oidc, m_oidc_len

section .rodata
LSTR log_name, "oauth"
LSTR h_host, "host"
LSTR h_set_cookie, "set-cookie"
LSTR cookie_name, "zipline_oauth"
LSTR cookie_prefix, "oauth:"
LSTR n_test, "ZIPLINE_OAUTH_TEST_URL"
LSTR s_https_prefix, "https://"
LSTR q_code, "code"
LSTR q_error, "error"
LSTR q_state, "state"
LSTR v_link, "link"
LSTR v_default, "default"
LSTR k_mode, "mode"
LSTR k_nonce, "nonce"
LSTR k_provider, "provider"
LSTR k_user, "user"
LSTR k_access, "access_token"
LSTR k_refresh, "refresh_token"
LSTR k_id_token, "id_token"
LSTR k_id, "id"
LSTR k_sub, "sub"
LSTR k_login, "login"
LSTR k_username, "username"
LSTR k_preferred, "preferred_username"
LSTR k_fullname, "name"
LSTR k_given, "given_name"
LSTR k_email, "email"
LSTR k_avatar, "avatar"
LSTR k_avatar_url, "avatar_url"
LSTR k_picture, "picture"
LSTR k_discriminator, "discriminator"
LSTR v_zero, "0"
LSTR v_nan, "NaN"
LSTR m_get, "GET"
LSTR m_post, "POST"
LSTR t_json, "application/json"
LSTR t_image, "image/"
LSTR t_null, "null"
LSTR l_dashboard, "/dashboard"
LSTR l_settings, "/dashboard/settings"
LSTR h_form, "Content-Type: application/x-www-form-urlencoded", 13, 10
LSTR h_json, "Content-Type: application/json", 13, 10, "Accept: application/json", 13, 10
LSTR d_token, "https://discord.com/api/oauth2/token"
LSTR d_user, "https://discord.com/api/users/@me"
LSTR d_avatars, "https://cdn.discordapp.com/avatars/"
LSTR d_embed, "https://cdn.discordapp.com/embed/avatars/"
LSTR g_token, "https://github.com/login/oauth/access_token"
LSTR g_user, "https://api.github.com/user"
LSTR o_token, "https://oauth2.googleapis.com/token"
LSTR o_user, "https://www.googleapis.com/oauth2/v1/userinfo?alt=json"
LSTR m_denied, "OAuth authorization was denied or failed."
LSTR m_bad_state, "invalid oauth state"
LSTR m_fetch_failed, "a request to the provider failed"
LSTR m_token_refused, "the provider refused the code"
LSTR m_login_only, "user tried to create account with oauth, but login only is enabled"
LSTR m_linked, "linked oauth account"
LSTR m_logged_in, "logged in with oauth"
LSTR m_created, "created user with oauth"
LSTR m_unlinked, "unlinked an oauth provider"
LSTR k_reason, "reason"
LSTR k_status, "status"
LSTR logout_path, "/auth/login?logged_out=true"

SQL sql_session_user, `SELECT u."id", u."username" FROM "User" u JOIN "UserSession" s ON s."userId" = u."id" WHERE s."id" = $1`
SQL sql_find, `SELECT "id", "userId" FROM "OAuthProvider" WHERE "provider" = $1 AND "oauthId" = $2 LIMIT 1`
SQL sql_begin, `BEGIN`
SQL sql_commit, `COMMIT`
SQL sql_rollback, `ROLLBACK`
SQL sql_lock, `SELECT "id", COALESCE("password", '') <> '' FROM "User" WHERE "id" = $1 FOR UPDATE`
SQL sql_linked, `SELECT 1 FROM "OAuthProvider" WHERE "userId" = $1 AND "provider" = $2 LIMIT 1`
SQL sql_insert, `INSERT INTO "OAuthProvider" ("id", "updatedAt", "userId", "provider", "accessToken", "refreshToken", "username", "oauthId") VALUES ($1, now(), $2, $3, $4, $5, $6, $7)`
SQL sql_update, `UPDATE "OAuthProvider" SET "accessToken" = $1, "refreshToken" = COALESCE($2, "refreshToken"), "username" = $3, "updatedAt" = now() WHERE "id" = $4 RETURNING "id"`
SQL sql_exists, `SELECT "username" FROM "User" WHERE "id" = $1`
SQL sql_taken, `SELECT 1 FROM "User" WHERE "username" = $1`
SQL sql_create, `INSERT INTO "User" ("id", "updatedAt", "username", "token", "avatar") VALUES ($1, now(), $2, $3, $4)`
SQL sql_list, `SELECT COALESCE(json_agg(json_build_object('id', o."id", 'createdAt', `, TS_OPEN, `o."createdAt"`, TS_CLOSE, `, `, \
    `'updatedAt', `, TS_OPEN, `o."updatedAt"`, TS_CLOSE, `, 'userId', o."userId", 'provider', o."provider", `, \
    `'username', o."username", 'oauthId', o."oauthId")), '[]')::text FROM "OAuthProvider" o WHERE o."userId" = $1`
SQL sql_providers, `SELECT "provider"::text FROM "OAuthProvider" WHERE "userId" = $1`
SQL sql_unlink, `DELETE FROM "OAuthProvider" WHERE "userId" = $1 AND "provider" = $2`

section .bss align=8
prov:       resq 1                  ; index
desc:       resq 1                  ; its PD
code:       resq 2                  ; (pointer, length) pairs from here on
error:      resq 2
state:      resq 2
host:       resq 2
origin:     resq 2                  ; http(s)://<Host>
redirect:   resq 2                  ; this server's callback URL
nonce:      resq 2                  ; the pending sign-in, from the cookie
verifier:   resq 2
link_sid:   resq 2
access:     resq 2                  ; what the provider said
refresh:    resq 2
id_token:   resq 2
name:       resq 2
subject:    resq 2
avatar:     resq 2
link_id:    resq 2                  ; the account being linked
link_name:  resq 2
found_id:   resq 2                  ; an existing OAuthProvider row
found_user: resq 2
account:    resq 2                  ; the user signed in or created
account_name: resq 2
new_id:     resb 24
provider_id: resb 24
token:      resb 80
random:     resb 32
challenge:  resb 48
pkce:       resb 48
nonce_buf:  resb NONCE_LEN
fetch:      resb FETCH_size

section .text

; %1 = (pointer, length) pair in .bss, %2:%3 the registers to put there
%macro KEEP 3
    mov [%1], %2
    mov [%1 + 8], %3
%endmacro

; SBV pair: append the (pointer, length) stored at a label
%macro SBV 1
    SBM [%1], [%1 + 8]
%endmacro

; copy(ptr, len) -> rax = a copy in the request arena, rdx = len
copy:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    lea rdi, [rsi + 1]
    call ralloc
    mov rdi, rax
    mov rsi, rbx
    mov rdx, r12
    mov rbx, rax
    call mem_copy
    mov rax, rbx
    mov rdx, r12
    add rsp, 8
    pop r12
    pop rbx
    ret

; note(level, message, len): a log line naming the provider
note:
    push rbx
    push r12
    push r13
    mov ebx, edi
    mov r12, rsi
    mov r13, rdx
    mov edi, ebx
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    mov rdi, r12
    mov rsi, r13
    call log_msg
    mov rax, [desc]
    lea rdi, [k_provider]
    mov esi, k_provider_len
    mov rdx, [rax + PD.path]
    mov rcx, [rax + PD.path + 8]
    call log_kv
    pop r13
    pop r12
    pop rbx
    ret

; said(message, len): an info line with the provider and the user
%macro SAID 2
    xor edi, edi
    lea rsi, [%1]
    mov edx, %1_len
    call note
    lea rdi, [k_user]
    mov esi, k_user_len
    mov rdx, [%2]
    mov rcx, [%2 + 8]
    call log_kv
    call log_end
%endmacro

%macro WARN 1
    mov edi, 1
    lea rsi, [%1]
    mov edx, %1_len
    call note
    call log_end
%endmacro

; oauth_enabled(index) -> 1 | 0: client id, secret, registration and, for
; OpenID Connect, its three URLs
FUNC oauth_enabled
    xor eax, eax
    cmp qword [st_features_oauth_registration], 0
    je .out
    mov rcx, rdi
    imul rcx, rcx, PD_size
    lea rdx, [providers]
    add rcx, rdx
    mov rdx, [rcx + PD.client_id]
    cmp qword [rdx + 8], 0
    je .out
    mov rdx, [rcx + PD.secret]
    cmp qword [rdx + 8], 0
    je .out
    cmp rdi, P_OIDC
    jne .yes
    cmp qword [st_oauth_oidc_authorize_url + 8], 0
    je .out
    cmp qword [st_oauth_oidc_token_url + 8], 0
    je .out
    cmp qword [st_oauth_oidc_userinfo_url + 8], 0
    je .out
.yes:
    mov eax, 1
.out:
    ret

; configured() -> 1 | 0 with the error replied
configured:
    sub rsp, 8
    cmp qword [st_features_oauth_registration], 0
    je .closed
    mov rdi, [prov]
    call oauth_enabled
    test eax, eax
    jnz .out
    mov rax, [desc]
    mov edi, 2003
    mov rsi, [rax + PD.unset]
    mov rdx, [rax + PD.unset + 8]
    call api_error_msg
    xor eax, eax
    jmp .out
.closed:
    mov edi, 3016
    call api_error
    xor eax, eax
.out:
    add rsp, 8
    ret

; origin and redirect from the settings and the Host header
addresses:
    push rbx
    push r12
    sub rsp, 8
    lea rdi, [h_host]
    mov esi, h_host_len
    call http_header
    test rax, rax
    jnz .have
    xor edx, edx
.have:
    mov rbx, rax
    mov r12, rdx
    lea rdi, [rdx + 16]
    call sb_new
    mov rdi, rax
    push rax
    push rax
    cmp qword [st_return_https], 0
    je .plain
    SBL "https://"
    jmp .host
.plain:
    SBL "http://"
.host:
    SBM rbx, r12
    pop rax
    pop rax
    mov rcx, [rax + SB.ptr]
    mov rdx, [rax + SB.len]
    KEEP origin, rcx, rdx

    mov rax, [desc]
    mov rax, [rax + PD.redirect]
    mov rcx, [rax]
    mov rdx, [rax + 8]
    test rdx, rdx
    jnz .redirect
    mov rdi, [origin + 8]
    add rdi, 64
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBV origin
    SBL "/api/auth/oauth/"
    mov rax, [desc]
    SBM [rax + PD.path], [rax + PD.path + 8]
    mov rcx, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
.redirect:
    KEEP redirect, rcx, rdx
    add rsp, 8
    pop r12
    pop rbx
    ret

; form_put(sb, ptr, len): application/x-www-form-urlencoded, as URLSearchParams
; writes it. rdi survives.
form_put:
    push rbx
    push r12
    push r13
    mov rbx, rsi
    lea r12, [rsi + rdx]
.next:
    cmp rbx, r12
    jae .out
    movzx r13d, byte [rbx]
    inc rbx
    mov eax, r13d
    cmp al, ' '
    je .space
    cmp al, '*'
    je .keep
    cmp al, '-'
    je .keep
    cmp al, '.'
    je .keep
    cmp al, '_'
    je .keep
    lea ecx, [rax - '0']
    cmp ecx, 9
    jbe .keep
    or eax, 32
    sub eax, 'a'
    cmp eax, 25
    jbe .keep
    mov esi, '%'
    call sb_putc
    mov esi, r13d
    shr esi, 4
    call .hex
    mov esi, r13d
    and esi, 15
    call .hex
    jmp .next
.space:
    mov esi, '+'
    call sb_putc
    jmp .next
.keep:
    mov esi, r13d
    call sb_putc
    jmp .next
.out:
    pop r13
    pop r12
    pop rbx
    ret
.hex:
    add esi, '0'
    cmp esi, '9'
    jbe sb_putc
    add esi, 'A' - '0' - 10
    jmp sb_putc

; PARAM "name=" literal, pair: one form field, the value encoded
%macro PARAM 2
    SBL %1
    mov rsi, [%2]
    mov rdx, [%2 + 8]
    call form_put
%endmacro

; make_cookie(sb_of_value, len, max_age)
set_cookie:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    lea rdi, [rsi + 160]
    call sb_new
    push rax
    push rax
    mov rdi, rax
    SBL "zipline_oauth="
    SBM rbx, r12
    SBL "; Max-Age="
    mov rsi, r13
    call sb_put_u64
    SBL "; Path=/api/auth/oauth; HttpOnly; SameSite=Lax"
    cmp qword [st_return_https], 0
    je .insecure
    SBL "; Secure"
.insecure:
    pop rax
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

; seal(ptr, len) -> rax = the upstream secret encryption of it, rdx | 0
seal:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    lea rdi, [rsi + rsi + 64]
    call ralloc
    mov r13, rax
    mov rdi, rbx
    mov rsi, r12
    mov rdx, [st_secret]
    mov rcx, [st_secret + 8]
    mov r8, r13
    call secret_encrypt
    mov rdx, rax
    test rax, rax
    mov rax, r13
    jns .out
    xor eax, eax
    xor edx, edx
.out:
    pop r13
    pop r12
    pop rbx
    ret

; unseal(ptr, len) -> rax = the plain text, rdx | 0
unseal:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    cmp rsi, 4096
    ja .bad
    lea rdi, [rsi + 16]
    call ralloc
    mov r13, rax
    mov rdi, rbx
    mov rsi, r12
    mov rdx, [st_secret]
    mov rcx, [st_secret + 8]
    mov r8, r13
    call secret_decrypt
    test rax, rax
    js .bad
    mov rdx, rax
    mov rax, r13
    jmp .out
.bad:
    xor eax, eax
    xor edx, edx
.out:
    pop r13
    pop r12
    pop rbx
    ret

; session_owner(sid, len) -> 1 with link_id and link_name | 0 | -errno
session_owner:
    sub rsp, 8
    DBP 0, rdi, rsi
    DBCALL db_exec, sql_session_user, 1
    test rax, rax
    jnz .out
    mov rcx, [db_q + PGQ.first]
    test rcx, rcx
    jz .out
    push rcx
    push rcx
    mov rdi, [rcx + ROW_CELLS]
    mov rsi, [rcx + ROW_CELLS + 8]
    call copy
    KEEP link_id, rax, rdx
    pop rcx
    pop rcx
    mov rdi, [rcx + ROW_CELLS + CELL_SIZE]
    mov rsi, [rcx + ROW_CELLS + CELL_SIZE + 8]
    call copy
    KEEP link_name, rax, rdx
    mov eax, 1
.out:
    add rsp, 8
    ret

; ------------------------------------------------------------------ start ----

; start(link): remember what to expect back and send the browser to the provider
start:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r15, rdi                    ; 1 to link
    mov qword [link_sid + 8], 0
    test r15, r15
    jz .checked
    call session_id
    test rax, rax
    jz .anonymous
    KEEP link_sid, rax, rdx
    mov rdi, rax
    mov rsi, rdx
    call session_owner
    test rax, rax
    js .internal
    jz .anonymous
.checked:
    call configured
    test eax, eax
    jz .out

    lea rdi, [nonce_buf]
    mov esi, NONCE_LEN
    call random_chars
    test rax, rax
    jnz .internal
    mov qword [verifier + 8], 0
    cmp qword [prov], P_OIDC
    jne .cookie
    lea rdi, [random]
    mov esi, 32
    call random_bytes
    test rax, rax
    jnz .internal
    lea rdi, [pkce]
    lea rsi, [random]
    mov edx, 32
    mov ecx, 3                      ; URL alphabet, no padding
    call b64_encode
    mov [verifier + 8], rax
    lea rax, [pkce]
    mov [verifier], rax
    lea rdi, [sha256_desc]
    mov rsi, rax
    mov rdx, [verifier + 8]
    lea rcx, [random]
    call hash_oneshot
    lea rdi, [challenge]
    lea rsi, [random]
    mov edx, 32
    mov ecx, 3
    call b64_encode
    mov r14, rax                    ; challenge length

.cookie:
    ; oauth:<expiry>:<provider>:<nonce>:<verifier>:<linking session>
    mov edi, 256
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBL "oauth:"
    push rdi
    push rdi
    call time_now_ms
    pop rdi
    pop rdi
    add rax, COOKIE_SECONDS * 1000
    mov rsi, rax
    call sb_put_u64
    SBL ":"
    mov rsi, [prov]
    call sb_put_u64
    SBL ":"
    lea rsi, [nonce_buf]
    mov edx, NONCE_LEN
    call sb_put
    SBL ":"
    SBV verifier
    SBL ":"
    SBV link_sid
    mov rdi, [rbx + SB.ptr]
    mov rsi, [rbx + SB.len]
    call seal
    test rax, rax
    jz .internal
    mov rdi, rax
    mov rsi, rdx
    mov edx, COOKIE_SECONDS
    call set_cookie

    mov edi, 128
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBL `{"mode":"`
    test r15, r15
    jz .default
    SBL "link"
    jmp .nonce
.default:
    SBL "default"
.nonce:
    SBL `","nonce":"`
    lea rsi, [nonce_buf]
    mov edx, NONCE_LEN
    call sb_put
    SBL `"}`
    mov rdi, [rbx + SB.ptr]
    mov rsi, [rbx + SB.len]
    call seal
    test rax, rax
    jz .internal
    KEEP state, rax, rdx

    ; the authorize URL
    call addresses
    mov rax, [desc]
    mov rax, [rax + PD.client_id]
    mov r12, [rax]                  ; client id
    mov r13, [rax + 8]
    mov rdi, [redirect + 8]
    add rdi, r13
    lea rdi, [rdi + rdi * 2]
    add rdi, [st_oauth_oidc_authorize_url + 8]
    add rdi, 1024
    call sb_new
    mov rbx, rax
    mov rdi, rax
    cmp qword [prov], P_OIDC
    je .configured_url
    cmp qword [prov], P_GITHUB
    je .github
    cmp qword [prov], P_GOOGLE
    je .google
    SBL "https://discord.com/api/oauth2/authorize?"
    jmp .client
.github:
    SBL "https://github.com/login/oauth/authorize?"
    jmp .client
.google:
    SBL "https://accounts.google.com/o/oauth2/auth?"
    jmp .client
.configured_url:
    ; the configured URL, which may have a query of its own
    push r12
    push r13
    mov r12, [st_oauth_oidc_authorize_url]
    mov r13, [st_oauth_oidc_authorize_url + 8]
    push rdi
    push rdi
    mov rdi, r12
    mov rsi, r13
    mov edx, '#'
    call find_byte
    test rax, rax
    js .whole
    mov r13, rax
.whole:
    mov rdi, r12
    mov rsi, r13
    mov edx, '?'
    call find_byte
    mov r14d, '&'
    test rax, rax
    jns .separator
    mov r14d, '?'
.separator:
    pop rdi
    pop rdi
    SBM r12, r13
    mov esi, r14d
    call sb_putc
    pop r13
    pop r12
    ; the challenge length was in r14
    mov r14d, VERIFIER_LEN
.client:
    SBL "client_id="
    mov rsi, r12
    mov rdx, r13
    call form_put
    PARAM "&redirect_uri=", redirect
    cmp qword [prov], P_GITHUB
    je .q_github
    SBL "&response_type=code"
    cmp qword [prov], P_GOOGLE
    je .q_google
    cmp qword [prov], P_OIDC
    je .q_oidc
    SBL "&scope=identify&prompt=none"
    jmp .q_state
.q_github:
    SBL "&scope=read%3Auser"
    jmp .q_state
.q_google:
    SBL "&access_type=offline&scope=https%3A%2F%2Fwww.googleapis.com%2Fauth%2Fuserinfo.profile"
    jmp .q_state
.q_oidc:
    SBL "&scope=openid+email+profile+offline_access"
.q_state:
    SBL "&state="
    SBV state
    cmp qword [prov], P_OIDC
    jne .redirect
    SBL "&code_challenge_method=S256&code_challenge="
    lea rsi, [challenge]
    mov edx, r14d
    call sb_put
.redirect:
    mov edi, 302
    mov rsi, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    call reply_redirect
    jmp .out
.anonymous:
    mov edi, 2000
    call api_error
    jmp .out
.internal:
    call api_internal
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ------------------------------------------------------- the pending state ----

; field(cursor, end) -> rax = the next cursor, rsi:rdx = the text before ':'
field:
    mov rsi, rdi
    mov rax, rdi
.scan:
    cmp rax, rcx
    jae .end
    cmp byte [rax], ':'
    je .found
    inc rax
    jmp .scan
.found:
    mov rdx, rax
    sub rdx, rsi
    inc rax
    ret
.end:
    mov rdx, rax
    sub rdx, rsi
    ret

; pending() -> 1 when the cookie and the state in the query agree
pending:
    push rbx
    push r12
    push r13
    push r14
    push r15
    lea rdi, [cookie_name]
    mov esi, cookie_name_len
    call get_cookie
    test rax, rax
    jz .no
    mov rdi, rax
    mov rsi, rdx
    call unseal
    test rax, rax
    jz .no
    cmp rdx, cookie_prefix_len
    jbe .no
    mov rbx, rax
    lea r12, [rax + rdx]            ; end
    mov rdi, rax
    mov esi, cookie_prefix_len
    lea rdx, [cookie_prefix]
    mov ecx, cookie_prefix_len
    call mem_eq
    test eax, eax
    jz .no
    lea rdi, [rbx + cookie_prefix_len]
    mov rcx, r12
    call field                      ; expiry
    mov r13, rax
    mov rdi, rsi
    mov rsi, rdx
    call parse_u64
    test rax, rax
    js .no
    mov r14, rax
    call time_now_ms
    cmp rax, r14
    jae .no
    mov rdi, r13
    mov rcx, r12
    call field                      ; provider
    mov r13, rax
    cmp rdx, 1
    jne .no
    movzx eax, byte [rsi]
    sub eax, '0'
    cmp rax, [prov]
    jne .no
    mov rdi, r13
    mov rcx, r12
    call field
    cmp rdx, NONCE_LEN
    jne .no
    KEEP nonce, rsi, rdx
    mov rdi, rax
    mov rcx, r12
    call field
    KEEP verifier, rsi, rdx
    mov rdi, rax
    mov rcx, r12
    call field
    KEEP link_sid, rsi, rdx

    ; {"mode":"default"|"link","nonce":"..."} from the query
    cmp qword [state], 0
    je .no
    mov rdi, [state]
    mov rsi, [state + 8]
    call unseal
    test rax, rax
    jz .no
    mov rsi, rax
    mov rdi, [req_arena]
    call json_parse
    test rax, rax
    js .no
    cmp qword [rax + JSON.type], J_OBJECT
    jne .no
    mov rbx, rax
    mov rdi, rax
    lea rsi, [k_nonce]
    mov edx, k_nonce_len
    call text_member
    test rax, rax
    jz .no
    cmp rdx, NONCE_LEN
    jne .no
    mov rdi, rax
    mov rsi, rdx
    mov rdx, [nonce]
    mov rcx, [nonce + 8]
    call mem_eq
    test eax, eax
    jz .no
    mov rdi, rbx
    lea rsi, [k_mode]
    mov edx, k_mode_len
    call text_member
    test rax, rax
    jz .no
    mov r13, rax
    mov r14, rdx
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [v_default]
    mov ecx, v_default_len
    call mem_eq
    xor r15d, r15d
    test eax, eax
    jnz .yes
    mov rdi, r13
    mov rsi, r14
    lea rdx, [v_link]
    mov ecx, v_link_len
    call mem_eq
    test eax, eax
    jz .no
    mov r15d, 1
    ; the session that asked to link must still be the one in the browser
    cmp qword [link_sid + 8], 0
    je .yes
    call session_id
    test rax, rax
    jz .no
    mov rdi, rax
    mov rsi, rdx
    mov rdx, [link_sid]
    mov rcx, [link_sid + 8]
    call mem_eq
    test eax, eax
    jz .no
.yes:
    mov eax, 1
    lea rdx, [r15]                  ; 1 to link
    jmp .out
.no:
    xor eax, eax
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; text_member(object, name, len) -> rax = a non-empty string member, rdx | 0
text_member:
    sub rsp, 8
    call json_get
    add rsp, 8
    test rax, rax
    jz .none
    cmp qword [rax + JSON.type], J_STRING
    jne .none
    mov rdx, [rax + JSON.len]
    test rdx, rdx
    jz .none
    mov rax, [rax + JSON.ptr]
    ret
.none:
    xor eax, eax
    xor edx, edx
    ret

; TEXT_MEMBER object register, key -> rax, rdx
%macro MEMBER 2
    mov rdi, %1
    lea rsi, [%2]
    mov edx, %2_len
    call text_member
%endmacro

; named(object, name, len) -> as text_member, but a blank string counts as none
named:
    push rbx
    push r12
    sub rsp, 8
    call text_member
    test rax, rax
    jz .out
    mov rbx, rax
    mov r12, rdx
    mov rdi, rax
    mov rsi, rdx
    call trim
    test rdx, rdx
    jz .none
    mov rax, rbx
    mov rdx, r12
    jmp .out
.none:
    xor eax, eax
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; NAME_FROM object register, key: the username, if this member will do
%macro NAME_FROM 2
    mov rdi, %1
    lea rsi, [%2]
    mov edx, %2_len
    call named
    test rax, rax
    jnz .named
%endmacro

; ------------------------------------------------------------- the provider ----

; fixed(url, len) -> rax, rdx: a provider's fixed URL, or its stand-in in tests
fixed:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    lea rdi, [n_test]
    mov esi, n_test_len
    call env_get
    test rax, rax
    jz .as_is
    mov r13, rax
    mov r14, rdx
    lea rdi, [rdx + r12 + 8]
    call sb_new
    mov rdi, rax
    push rax
    push rax
    SBM r13, r14
    SBL "/"
    lea rsi, [rbx + s_https_prefix_len]
    lea rdx, [r12 - s_https_prefix_len]
    call sb_put
    pop rax
    pop rax
    mov rdx, [rax + SB.len]
    mov rax, [rax + SB.ptr]
    jmp .out
.as_is:
    mov rax, rbx
    mov rdx, r12
.out:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; request(url, len, capacity, redirects) -> status | -errno (logged)
; The method, headers, body and timeout are in `fetch` already.
request:
    push rbx
    mov [fetch + FETCH.url], rdi
    mov [fetch + FETCH.url_len], rsi
    mov [fetch + FETCH.out_cap], rdx
    mov [fetch + FETCH.redirects], rcx
    mov rdi, rdx
    call ralloc
    mov [fetch + FETCH.out], rax
    lea rdi, [fetch]
    call http_fetch
    mov rbx, rax
    test rax, rax
    jns .out
    mov edi, 1
    lea rsi, [m_fetch_failed]
    mov edx, m_fetch_failed_len
    call note
    lea rdi, [k_reason]
    mov esi, k_reason_len
    mov rdx, [net_error]
    mov rcx, [net_error_len]
    call log_kv
    call log_end
.out:
    mov rax, rbx
    pop rbx
    ret

; PREPARE method, timeout: a request without headers or body so far
%macro PREPARE 2
    lea rax, [%1]
    mov [fetch + FETCH.method], rax
    mov qword [fetch + FETCH.method_len], %1_len
    mov qword [fetch + FETCH.headers], 0
    mov qword [fetch + FETCH.headers_len], 0
    mov qword [fetch + FETCH.body], 0
    mov qword [fetch + FETCH.body_len], 0
    mov qword [fetch + FETCH.timeout], %2
%endmacro

; answer() -> the body as a JSON object or array | 0
answer:
    sub rsp, 8
    mov rdi, [req_arena]
    mov rsi, [fetch + FETCH.out]
    mov rdx, [fetch + FETCH.out_len]
    call json_parse
    test rax, rax
    js .none
    cmp qword [rax + JSON.type], J_OBJECT
    je .out
    cmp qword [rax + JSON.type], J_ARRAY
    je .out
.none:
    xor eax, eax
.out:
    add rsp, 8
    ret

; truthy(node) -> 1 | 0, as JavaScript sees a parsed value
truthy:
    xor eax, eax
    test rdi, rdi
    jz .out
    mov rcx, [rdi + JSON.type]
    cmp rcx, J_FALSE
    jbe .out                        ; null and false
    cmp rcx, J_STRING
    je .string
    cmp rcx, J_NUMBER
    jne .yes
    cmp qword [rdi + JSON.len], 1
    jne .yes
    mov rcx, [rdi + JSON.ptr]
    cmp byte [rcx], '0'
    je .out
    jmp .yes
.string:
    cmp qword [rdi + JSON.len], 0
    je .out
.yes:
    mov eax, 1
.out:
    ret

; exchange() -> 1 with access, refresh, id_token | 0 with the error replied
; The code for tokens at the provider's token endpoint.
exchange:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rax, [desc]
    mov r12, [rax + PD.client_id]
    mov r13, [rax + PD.secret]
    mov rdi, [r12 + 8]
    add rdi, [r13 + 8]
    add rdi, [code + 8]
    add rdi, [redirect + 8]
    imul rdi, rdi, 6
    add rdi, 512
    call sb_new
    mov rbx, rax
    mov rdi, rax
    cmp qword [prov], P_GITHUB
    je .json
    SBL "client_id="
    mov rsi, [r12]
    mov rdx, [r12 + 8]
    call form_put
    SBL "&client_secret="
    mov rsi, [r13]
    mov rdx, [r13 + 8]
    call form_put
    SBL "&grant_type=authorization_code"
    PARAM "&code=", code
    PARAM "&redirect_uri=", redirect
    cmp qword [prov], P_DISCORD
    jne .not_discord
    SBL "&scope=identify"
.not_discord:
    cmp qword [prov], P_OIDC
    jne .form
    PARAM "&code_verifier=", verifier
.form:
    lea r14, [h_form]
    mov r15d, h_form_len
    jmp .send
.json:
    SBL `{"client_id":"`
    mov rsi, [r12]
    mov rdx, [r12 + 8]
    call json_escape
    SBL `","client_secret":"`
    mov rsi, [r13]
    mov rdx, [r13 + 8]
    call json_escape
    SBL `","code":"`
    mov rsi, [code]
    mov rdx, [code + 8]
    call json_escape
    SBL `","redirect_uri":"`
    mov rsi, [redirect]
    mov rdx, [redirect + 8]
    call json_escape
    SBL `"}`
    lea r14, [h_json]
    mov r15d, h_json_len
.send:
    PREPARE m_post, TIMEOUT
    mov [fetch + FETCH.headers], r14
    mov [fetch + FETCH.headers_len], r15
    mov rax, [rbx + SB.ptr]
    mov [fetch + FETCH.body], rax
    mov rax, [rbx + SB.len]
    mov [fetch + FETCH.body_len], rax
    cmp qword [prov], P_OIDC
    je .oidc
    cmp qword [prov], P_GITHUB
    je .github
    cmp qword [prov], P_GOOGLE
    je .google
    lea rdi, [d_token]
    mov esi, d_token_len
    jmp .fixed
.github:
    lea rdi, [g_token]
    mov esi, g_token_len
    jmp .fixed
.google:
    lea rdi, [o_token]
    mov esi, o_token_len
.fixed:
    call fixed
    mov rdi, rax
    mov rsi, rdx
    jmp .go
.oidc:
    mov rdi, [st_oauth_oidc_token_url]
    mov rsi, [st_oauth_oidc_token_url + 8]
.go:
    mov edx, TOKEN_CAP
    mov ecx, 20
    call request
    test rax, rax
    js .internal
    mov r14, rax                    ; status
    cmp qword [prov], P_GITHUB
    jne .status
    ; GitHub: the answer has to say it is JSON
    cmp qword [fetch + FETCH.type_len], t_json_len
    jb .refused
    lea rdi, [fetch + FETCH.type]
    mov esi, t_json_len
    lea rdx, [t_json]
    mov ecx, t_json_len
    call mem_eq
    test eax, eax
    jz .refused
.status:
    lea rax, [r14 - 200]
    cmp rax, 99
    ja .refused
    call answer
    test rax, rax
    jz .failed
    mov r12, rax
    mov rdi, rax
    lea rsi, [q_error]
    mov edx, q_error_len
    call json_get
    mov rdi, rax
    call truthy
    test eax, eax
    jnz .failed
    MEMBER r12, k_access
    test rax, rax
    jz .no_token
    KEEP access, rax, rdx
    MEMBER r12, k_refresh
    KEEP refresh, rax, rdx
    mov qword [id_token], 0
    mov qword [id_token + 8], 0
    cmp qword [prov], P_OIDC
    jne .yes
    mov rdi, r12
    lea rsi, [k_id_token]
    mov edx, k_id_token_len
    call json_get
    test rax, rax
    jz .yes
    cmp qword [rax + JSON.type], J_STRING
    jne .yes
    mov rcx, [rax + JSON.ptr]
    mov rdx, [rax + JSON.len]
    KEEP id_token, rcx, rdx
.yes:
    mov eax, 1
    jmp .out
.refused:
    mov edi, 1
    lea rsi, [m_token_refused]
    mov edx, m_token_refused_len
    call note
    call log_end
    mov edi, 6004
    jmp .error
.failed:
    mov edi, 6008
    jmp .error
.no_token:
    mov edi, 6005
.error:
    call api_error
    xor eax, eax
    jmp .out
.internal:
    call api_internal
    xor eax, eax
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; userinfo() -> the profile as a JSON object | 0
userinfo:
    push rbx
    push r12
    push r13
    ; a token with control characters cannot be sent
    mov rsi, [access]
    mov rcx, [access + 8]
    cmp rcx, 16384
    ja .none
.scan:
    cmp byte [rsi], ' '
    jb .none
    cmp byte [rsi], 127
    je .none
    inc rsi
    dec rcx
    jnz .scan
    mov rdi, [access + 8]
    add rdi, 128
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBL "Authorization: Bearer "
    SBV access
    SBL 13, 10, "Accept: application/json", 13, 10
    PREPARE m_get, TIMEOUT
    mov rax, [rbx + SB.ptr]
    mov [fetch + FETCH.headers], rax
    mov rax, [rbx + SB.len]
    mov [fetch + FETCH.headers_len], rax
    cmp qword [prov], P_OIDC
    je .oidc
    cmp qword [prov], P_GITHUB
    je .github
    cmp qword [prov], P_GOOGLE
    je .google
    lea rdi, [d_user]
    mov esi, d_user_len
    jmp .fixed
.github:
    lea rdi, [g_user]
    mov esi, g_user_len
    jmp .fixed
.google:
    lea rdi, [o_user]
    mov esi, o_user_len
.fixed:
    call fixed
    mov rdi, rax
    mov rsi, rdx
    jmp .go
.oidc:
    mov rdi, [st_oauth_oidc_userinfo_url]
    mov rsi, [st_oauth_oidc_userinfo_url + 8]
.go:
    mov edx, TOKEN_CAP
    mov ecx, 20
    call request
    test rax, rax
    js .none
    sub rax, 200
    cmp rax, 99
    ja .none
    call answer
    test rax, rax
    jz .none
    cmp qword [rax + JSON.type], J_OBJECT
    je .out
.none:
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; data_url(type, type_len): avatar = data:<type>;base64,<the body>
data_url:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    mov r13, [fetch + FETCH.out_len]
    lea rax, [r13 + 2]
    xor edx, edx
    mov ecx, 3
    div rcx
    lea rdi, [r12 + rax * 4 + 32]
    call ralloc
    mov r14, rax
    mov rdi, rax
    mov dword [rdi], 'data'
    mov byte [rdi + 4], ':'
    add rdi, 5
    mov rsi, rbx
    mov rdx, r12
    call mem_copy
    mov rcx, ';base64,'
    mov [rax], rcx
    lea rbx, [rax + 8]
    mov rdi, rbx
    mov rsi, [fetch + FETCH.out]
    mov rdx, r13
    xor ecx, ecx
    call b64_encode
    add rax, rbx
    sub rax, r14
    KEEP avatar, r14, rax
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; fetch_picture(url, len, redirects, timeout) -> 1 when the body is there
fetch_picture:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    PREPARE m_get, rcx
    mov rdi, rbx
    mov rsi, r12
    mov edx, AVATAR_CAP
    mov rcx, r13
    call request
    xor ecx, ecx
    sub rax, 200
    cmp rax, 99
    setbe cl
    mov eax, ecx
    pop r13
    pop r12
    pop rbx
    ret

; avatar_from(url, len): whatever the URL holds, as upstream's fetchToDataURL
avatar_from:
    sub rsp, 8
    test rdi, rdi
    jz .out
    mov edx, 20
    mov ecx, TIMEOUT
    call fetch_picture
    test eax, eax
    jz .out
    lea rdi, [fetch + FETCH.type]
    mov rsi, [fetch + FETCH.type_len]
    test rsi, rsi
    jnz .typed
    lea rdi, [t_null]
    mov esi, t_null_len
.typed:
    call data_url
.out:
    add rsp, 8
    ret

; authority(url, len) -> rax = length of "scheme://host[:port]" | 0, with rdx =
; the same without a default port
authority:
    xor eax, eax
    xor edx, edx
    cmp rsi, 8
    jb .out
    mov ecx, [rdi]
    or ecx, 0x20202020
    cmp ecx, 'http'
    jne .out
    mov r8d, 7                      ; past "://"
    mov r9d, 80
    cmp byte [rdi + 4], ':'
    je .slashes
    mov cl, [rdi + 4]
    or cl, 32
    cmp cl, 's'
    jne .out
    cmp byte [rdi + 5], ':'
    jne .out
    mov r8d, 8
    mov r9d, 443
.slashes:
    cmp word [rdi + r8 - 2], '//'
    jne .out
    mov rax, r8
.host:
    cmp rax, rsi
    jae .done
    mov cl, [rdi + rax]
    cmp cl, '/'
    je .done
    cmp cl, '?'
    je .done
    cmp cl, '#'
    je .done
    cmp cl, '@'                     ; credentials in the URL
    je .bad
    cmp cl, '\'
    je .bad
    inc rax
    jmp .host
.done:
    mov rdx, rax
    cmp r9d, 443
    je .https
    cmp rax, 3
    jb .out
    cmp word [rdi + rax - 3], ':8'
    jne .out
    cmp byte [rdi + rax - 1], '0'
    jne .out
    sub rdx, 3
    ret
.https:
    cmp rax, 4
    jb .out
    cmp dword [rdi + rax - 4], ':443'
    jne .out
    sub rdx, 4
.out:
    ret
.bad:
    xor eax, eax
    ret

; oidc_picture(url, len): upstream only takes a picture from the userinfo URL's
; own origin, without redirects, and only an image
oidc_picture:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    test rdi, rdi
    jz .out
    call authority
    test rax, rax
    jz .out
    mov r13, rdx                    ; the picture's origin
    mov rdi, [st_oauth_oidc_userinfo_url]
    mov rsi, [st_oauth_oidc_userinfo_url + 8]
    call authority
    cmp rdx, r13
    jne .out
    test rdx, rdx
    jz .out
    mov rdi, rbx
    mov rsi, rdx
    mov rdx, [st_oauth_oidc_userinfo_url]
    mov rcx, r13
    call mem_eq_nocase
    test eax, eax
    jz .out
    mov rdi, rbx
    mov rsi, r12
    xor edx, edx
    mov ecx, 5
    call fetch_picture
    test eax, eax
    jz .out
    cmp qword [fetch + FETCH.out_len], 0
    je .out
    ; the type before any ';', lower case, image/<token>
    lea rbx, [fetch + FETCH.type]
    mov r12, [fetch + FETCH.type_len]
    xor r13d, r13d
.type:
    cmp r13, r12
    jae .typed
    mov al, [rbx + r13]
    cmp al, ';'
    je .typed
    cmp al, 'A'
    jb .lower
    cmp al, 'Z'
    ja .lower
    or al, 32
    mov [rbx + r13], al
.lower:
    inc r13
    jmp .type
.typed:
    mov rdi, rbx
    mov rsi, r13
    call trim
    mov rbx, rax
    mov r12, rdx
    cmp rdx, t_image_len
    jbe .out
    mov rdi, rax
    mov esi, t_image_len
    lea rdx, [t_image]
    mov ecx, t_image_len
    call mem_eq
    test eax, eax
    jz .out
    mov r13d, t_image_len
.subtype:
    cmp r13, r12
    jae .image
    movzx eax, byte [rbx + r13]
    inc r13
    cmp al, '.'
    je .subtype
    cmp al, '+'
    je .subtype
    cmp al, '-'
    je .subtype
    lea ecx, [rax - '0']
    cmp ecx, 9
    jbe .subtype
    sub eax, 'a'
    cmp eax, 25
    jbe .subtype
    jmp .out
.image:
    mov rdi, rbx
    mov rsi, r12
    call data_url
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; digits(ptr, len) -> 1 when all are decimal digits, rdx = the value mod 2^64
digits:
    xor eax, eax
    xor edx, edx
    test rsi, rsi
    jz .out
.next:
    movzx ecx, byte [rdi]
    sub ecx, '0'
    cmp ecx, 9
    ja .out
    imul rdx, rdx, 10
    add rdx, rcx
    inc rdi
    dec rsi
    jnz .next
    mov eax, 1
.out:
    ret

; listed(list_setting, ptr, len) -> 1 | 0
listed:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov rbx, [rdi]                  ; (pointer, length) entries
    mov r12, [rdi + 8]
    mov r13, rsi
    mov r14, rdx
.next:
    test r12, r12
    jz .no
    mov rdi, [rbx]
    mov rsi, [rbx + 8]
    mov rdx, r13
    mov rcx, r14
    call mem_eq
    test eax, eax
    jnz .out
    add rbx, 16
    dec r12
    jmp .next
.no:
    xor eax, eax
.out:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; identify() -> 1 with name, subject and avatar | 0 with the error replied
identify:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov qword [avatar], 0
    mov qword [avatar + 8], 0
    call userinfo
    test rax, rax
    jz .bad
    mov rbx, rax                    ; the profile
    cmp qword [prov], P_OIDC
    je .oidc
    cmp qword [prov], P_GITHUB
    je .github
    cmp qword [prov], P_GOOGLE
    je .google

    MEMBER rbx, k_id
    test rax, rax
    jz .bad
    KEEP subject, rax, rdx
    mov rdi, rax
    mov rsi, rdx
    call digits
    test eax, eax
    jz .bad
    mov r12, rdx                    ; the snowflake
    MEMBER rbx, k_username
    test rax, rax
    jz .bad
    KEEP name, rax, rdx
    lea rdi, [st_oauth_discord_denied_ids]
    mov rsi, [subject]
    mov rdx, [subject + 8]
    call listed
    test eax, eax
    jnz .forbidden
    cmp qword [st_oauth_discord_allowed_ids + 8], 0
    je .allowed
    lea rdi, [st_oauth_discord_allowed_ids]
    mov rsi, [subject]
    mov rdx, [subject + 8]
    call listed
    test eax, eax
    jz .forbidden
.allowed:
    MEMBER rbx, k_avatar
    mov r13, rax
    mov r14, rdx
    mov rdi, [subject + 8]
    add rdi, r14
    add rdi, 128
    call sb_new
    mov r15, rax
    test r13, r13
    jz .default_avatar
    mov rdi, rax
    SBL "https://cdn.discordapp.com/avatars/"
    SBV subject
    SBL "/"
    SBM r13, r14
    SBL ".png"
    jmp .picture
.default_avatar:
    ; (id >> 22) % 6 for new usernames, else discriminator % 5
    MEMBER rbx, k_discriminator
    mov r13, rax
    mov r14, rdx
    test rax, rax
    jz .nan
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [v_zero]
    mov ecx, v_zero_len
    call mem_eq
    test eax, eax
    jz .legacy
    mov rax, r12
    shr rax, 22
    mov ecx, 6
    jmp .modulo
.legacy:
    mov rdi, r13
    mov rsi, r14
    call digits
    test eax, eax
    jz .nan
    mov rax, rdx
    mov ecx, 5
.modulo:
    xor edx, edx
    div rcx
    mov r13, rdx
    mov rdi, r15
    SBL "https://cdn.discordapp.com/embed/avatars/"
    mov rsi, r13
    call sb_put_u64
    SBL ".png"
    jmp .picture
.nan:
    mov rdi, r15
    SBL "https://cdn.discordapp.com/embed/avatars/NaN.png"
.picture:
    mov rdi, [r15 + SB.ptr]
    mov rsi, [r15 + SB.len]
    call fixed
    mov rdi, rax
    mov rsi, rdx
    call avatar_from
    jmp .yes

.github:
    ; a positive safe integer and a login
    mov rdi, rbx
    lea rsi, [k_id]
    mov edx, k_id_len
    call json_get
    test rax, rax
    jz .bad
    cmp qword [rax + JSON.type], J_NUMBER
    jne .bad
    mov r12, [rax + JSON.ptr]
    mov r13, [rax + JSON.len]
    cmp r13, 16
    ja .bad
    mov rdi, r12
    mov rsi, r13
    call digits
    test eax, eax
    jz .bad
    test rdx, rdx
    jz .bad
    mov rax, (1 << 53) - 1
    cmp rdx, rax
    ja .bad
    KEEP subject, r12, r13
    MEMBER rbx, k_login
    test rax, rax
    jz .bad
    KEEP name, rax, rdx
    MEMBER rbx, k_avatar_url
    mov rdi, rax
    mov rsi, rdx
    call avatar_from
    jmp .yes

.google:
    MEMBER rbx, k_id
    test rax, rax
    jz .bad
    KEEP subject, rax, rdx
    NAME_FROM rbx, k_given
    NAME_FROM rbx, k_fullname
    NAME_FROM rbx, k_id
    jmp .bad
.named:
    KEEP name, rax, rdx
    cmp qword [prov], P_OIDC
    je .oidc_picture
    MEMBER rbx, k_picture
    mov rdi, rax
    mov rsi, rdx
    call avatar_from
    jmp .yes

.oidc:
    MEMBER rbx, k_sub
    test rax, rax
    jz .bad
    KEEP subject, rax, rdx
    NAME_FROM rbx, k_preferred
    NAME_FROM rbx, k_fullname
    NAME_FROM rbx, k_given
    NAME_FROM rbx, k_email
    NAME_FROM rbx, k_sub
    jmp .bad
.oidc_picture:
    MEMBER rbx, k_picture
    mov rdi, rax
    mov rsi, rdx
    call oidc_picture
.yes:
    mov eax, 1
    jmp .out
.forbidden:
    mov edi, 3017
    jmp .error
.bad:
    mov edi, 6007
.error:
    call api_error
    xor eax, eax
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; --------------------------------------------------------------- accounts ----

; enter(path, len): a session for `account`, then the redirect
; rdx = 1 when the session records the provider
enter:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    mov rax, [desc]
    mov rcx, [rax + PD.enum]
    mov [session_oauth], rcx
    mov rcx, [rax + PD.enum + 8]
    mov [session_oauth + 8], rcx
    mov rcx, [id_token]
    mov [session_oauth + 16], rcx
    mov rcx, [id_token + 8]
    mov [session_oauth + 24], rcx
    call client_valid               ; the browser, for the session list
    mov rdi, [account]
    mov rsi, [account + 8]
    call session_start
    test rax, rax
    jnz .failed
    mov edi, 302
    mov rsi, rbx
    mov rdx, r12
    call reply_redirect
    jmp .out
.failed:
    call api_internal
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; insert_provider(user_id, len) -> 0 | -errno: the row for this sign-in
insert_provider:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    lea rdi, [provider_id]
    call make_cuid
    lea rax, [provider_id]
    DBP 0, rax, 24
    DBP 1, rbx, r12
    mov rcx, [desc]
    DBP 2, [rcx + PD.enum], [rcx + PD.enum + 8]
    DBP 3, [access], [access + 8]
    DBP 4, [refresh], [refresh + 8]
    DBP 5, [name], [name + 8]
    DBP 6, [subject], [subject + 8]
    DBCALL db_exec, sql_insert, 7
    add rsp, 8
    pop r12
    pop rbx
    ret

; duplicate() -> ZF set when the last statement broke a unique constraint
duplicate:
    cmp dword [db_conn + PG.code], '2350'
    jne .out
    cmp byte [db_conn + PG.code + 4], '5'
.out:
    ret

; link(): add the provider to the signed-in account
link:
    sub rsp, 8
    cmp qword [found_id], 0
    jne .taken
    DBCALL db_script, sql_begin, 0
    test rax, rax
    jnz .failed
    DBP 0, [link_id], [link_id + 8]
    DBCALL db_exec, sql_lock, 1
    test rax, rax
    jnz .abort
    cmp qword [db_q + PGQ.nrows], 0
    je .gone
    mov rcx, [desc]
    DBP 1, [rcx + PD.enum], [rcx + PD.enum + 8]
    DBCALL db_exec, sql_linked, 2
    test rax, rax
    jnz .abort
    cmp qword [db_q + PGQ.nrows], 0
    jne .linked
    mov rdi, [link_id]
    mov rsi, [link_id + 8]
    call insert_provider
    test rax, rax
    jnz .refused
    DBCALL db_script, sql_commit, 0
    test rax, rax
    jnz .failed
    SAID m_linked, link_name
    mov edi, 302
    lea rsi, [l_settings]
    mov edx, l_settings_len
    call reply_redirect
    jmp .out
.refused:
    call duplicate
    je .linked
    DBCALL db_script, sql_rollback, 0
    mov edi, 9005
    jmp .error
.linked:
    DBCALL db_script, sql_rollback, 0
.taken:
    mov edi, 1063
    jmp .error
.gone:
    DBCALL db_script, sql_rollback, 0
    mov edi, 2000
.error:
    call api_error
    jmp .out
.abort:
    DBCALL db_script, sql_rollback, 0
.failed:
    call api_internal
.out:
    add rsp, 8
    ret

; sign_in(): the account that has this provider identity already
sign_in:
    sub rsp, 8
    DBP 0, [access], [access + 8]
    DBP 1, [refresh], [refresh + 8]
    DBP 2, [name], [name + 8]
    DBP 3, [found_id], [found_id + 8]
    DBCALL db_exec, sql_update, 4
    test rax, rax
    jnz .failed
    cmp qword [db_q + PGQ.nrows], 0
    je .unsaved
    DBP 0, [found_user], [found_user + 8]
    DBCALL db_text, sql_exists, 1
    test rax, rax
    js .failed
    jz .gone
    mov rdi, rax
    mov rsi, rdx
    call copy
    KEEP account_name, rax, rdx
    mov rax, [found_user]
    mov rdx, [found_user + 8]
    KEEP account, rax, rdx
    SAID m_logged_in, account_name
    lea rdi, [l_dashboard]
    mov esi, l_dashboard_len
    call enter
    jmp .out
.unsaved:
    mov edi, 9005
    jmp .error
.gone:
    mov edi, 2001
.error:
    call api_error
    jmp .out
.failed:
    call api_internal
.out:
    add rsp, 8
    ret

; register(): a new account for an identity nobody has
register:
    push rbx
    cmp qword [st_oauth_login_only], 0
    je .open
    SAID m_login_only, name
    mov edi, 6009
    jmp .error
.open:
    DBP 0, [name], [name + 8]
    DBCALL db_exec, sql_taken, 1
    test rax, rax
    jnz .failed
    cmp qword [db_q + PGQ.nrows], 0
    jne .taken
    lea rdi, [token]
    call token_create
    test rax, rax
    js .failed
    mov rbx, rax
    DBCALL db_script, sql_begin, 0
    test rax, rax
    jnz .failed
    lea rdi, [new_id]
    call make_cuid
    lea rax, [new_id]
    DBP 0, rax, 24
    DBP 1, [name], [name + 8]
    lea rax, [token]
    DBP 2, rax, rbx
    DBP 3, [avatar], [avatar + 8]
    DBCALL db_exec, sql_create, 4
    test rax, rax
    jnz .refused
    lea rdi, [new_id]
    mov esi, 24
    call insert_provider
    test rax, rax
    jnz .refused
    DBCALL db_script, sql_commit, 0
    test rax, rax
    jnz .failed
    lea rax, [new_id]
    mov edx, 24
    KEEP account, rax, rdx
    SAID m_created, name
    lea rdi, [l_dashboard]
    mov esi, l_dashboard_len
    call enter
    jmp .out
.refused:
    call duplicate
    jne .abort
    DBCALL db_script, sql_rollback, 0
    mov edi, 1063
    jmp .error
.taken:
    mov edi, 6010
.error:
    call api_error
    jmp .out
.abort:
    DBCALL db_script, sql_rollback, 0
.failed:
    call api_internal
.out:
    pop rbx
    ret

; --------------------------------------------------------------- callback ----

; callback(): the provider sent the browser back
callback:
    push rbx
    push r12
    sub rsp, 8
    call pending
    test eax, eax
    jz .invalid
    mov rbx, rdx                    ; 1 to link
    ; the pending sign-in is used up
    lea rdi, [cookie_name]
    xor esi, esi
    xor edx, edx
    call set_cookie

    cmp qword [error], 0
    jne .denied
    test rbx, rbx
    jz .checked
    call session_id
    test rax, rax
    jz .anonymous
    mov rdi, rax
    mov rsi, rdx
    call session_owner
    test rax, rax
    js .internal
    jz .anonymous
.checked:
    call configured
    test eax, eax
    jz .out
    cmp qword [prov], P_OIDC
    jne .exchange
    cmp qword [verifier + 8], 0
    je .stale
.exchange:
    cmp qword [code + 8], 0
    je .stale
    call addresses
    call exchange
    test eax, eax
    jz .out
    call identify
    test eax, eax
    jz .out

    mov qword [found_id], 0
    mov rax, [desc]
    DBP 0, [rax + PD.enum], [rax + PD.enum + 8]
    DBP 1, [subject], [subject + 8]
    DBCALL db_exec, sql_find, 2
    test rax, rax
    jnz .internal
    mov r12, [db_q + PGQ.first]
    test r12, r12
    jz .decide
    mov rdi, [r12 + ROW_CELLS]
    mov rsi, [r12 + ROW_CELLS + 8]
    call copy
    KEEP found_id, rax, rdx
    mov rdi, [r12 + ROW_CELLS + CELL_SIZE]
    mov rsi, [r12 + ROW_CELLS + CELL_SIZE + 8]
    call copy
    KEEP found_user, rax, rdx
.decide:
    test rbx, rbx
    jz .visitor
    call link
    jmp .out
.visitor:
    cmp qword [found_id], 0
    je .new
    call sign_in
    jmp .out
.new:
    call register
    jmp .out
.denied:
    mov qword [status_override], 400
    mov edi, 6008
    lea rsi, [m_denied]
    mov edx, m_denied_len
    call api_error_msg
    jmp .out
.invalid:
    WARN m_bad_state
.stale:
    mov edi, 1064
    call api_error
    jmp .out
.anonymous:
    mov edi, 2000
    call api_error
    jmp .out
.internal:
    call api_internal
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; QUERY key, pair: a query parameter, pointer 0 when it is absent
%macro QUERY 2
    lea rdi, [%1]
    mov esi, %1_len
    call query_get
    KEEP %2, rax, rdx
%endmacro

; oauth_get(index): GET /api/auth/oauth/<provider>
oauth_get:
    sub rsp, 8
    mov [prov], rdi
    imul rax, rdi, PD_size
    lea rcx, [providers]
    add rax, rcx
    mov [desc], rax
    QUERY q_code, code
    QUERY q_error, error
    QUERY q_state, state
    ; an empty code or error is no value at all
    cmp qword [code], 0
    je .error
    cmp qword [code + 8], 0
    je .schema
.error:
    cmp qword [error], 0
    je .which
    cmp qword [error + 8], 0
    je .schema
.which:
    mov rax, [code]
    or rax, [error]
    jnz .back

    xor edi, edi                    ; 1 to link
    cmp qword [state + 8], 0
    je .start
    mov rdi, [state]
    mov rsi, [state + 8]
    lea rdx, [v_default]
    mov ecx, v_default_len
    call mem_eq
    xor edi, edi
    test eax, eax
    jnz .start
    mov rdi, [state]
    mov rsi, [state + 8]
    lea rdx, [v_link]
    mov ecx, v_link_len
    call mem_eq
    test eax, eax
    jz .stale
    mov edi, 1
.start:
    call start
    jmp .out
.back:
    call callback
    jmp .out
.stale:
    mov edi, 1064
    call api_error
    jmp .out
.schema:
    mov edi, 1000
    call api_error
.out:
    add rsp, 8
    ret

FUNC api_oauth_discord
    mov edi, P_DISCORD
    jmp oauth_get
FUNC api_oauth_github
    mov edi, P_GITHUB
    jmp oauth_get
FUNC api_oauth_google
    mov edi, P_GOOGLE
    jmp oauth_get
FUNC api_oauth_oidc
    mov edi, P_OIDC
    jmp oauth_get

; ------------------------------------------------------- linked providers ----

; reply_linked(): the providers of the signed-in user
reply_linked:
    sub rsp, 8
    DBP 0, [user + USER.id], [user + USER.id_len]
    DBCALL db_text, sql_list, 1
    test rax, rax
    jle .failed
    mov rsi, rax
    mov edi, 200
    call reply_json_db
    jmp .out
.failed:
    call api_internal
.out:
    add rsp, 8
    ret

; GET /api/auth/oauth
FUNC api_oauth_list
    sub rsp, 8
    call auth_require
    test eax, eax
    jz .out
    call reply_linked
.out:
    add rsp, 8
    ret

; provider_index(ptr, len) -> 0 .. 3 | -1
provider_index:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    xor ebx, ebx
.next:
    imul rax, rbx, PD_size
    lea rcx, [providers]
    add rax, rcx
    mov rdi, [rax + PD.enum]
    mov rsi, [rax + PD.enum + 8]
    mov rdx, r12
    mov rcx, r13
    call mem_eq
    test eax, eax
    jnz .found
    inc ebx
    cmp ebx, 4
    jb .next
    mov rax, -1
    jmp .out
.found:
    mov eax, ebx
.out:
    pop r13
    pop r12
    pop rbx
    ret

; DELETE /api/auth/oauth {provider}: one way to sign in has to stay
FUNC api_oauth_unlink
    push rbx
    push r12
    push r13
    push r14
    push r15
    call auth_require
    test eax, eax
    jz .out
    call read_json
    test rax, rax
    jz .out
    mov rdi, rax
    lea rsi, [k_provider]
    mov edx, k_provider_len
    call json_string
    cmp rax, -1
    je .schema
    test rax, rax
    jz .schema
    mov rdi, rax
    mov rsi, rdx
    call provider_index
    test rax, rax
    js .schema
    mov r12, rax                    ; which
    mov [prov], rax
    imul rax, rax, PD_size
    lea rcx, [providers]
    add rax, rcx
    mov [desc], rax

    DBCALL db_script, sql_begin, 0
    test rax, rax
    jnz .failed
    DBP 0, [user + USER.id], [user + USER.id_len]
    DBCALL db_exec, sql_lock, 1
    test rax, rax
    jnz .abort
    mov rcx, [db_q + PGQ.first]
    test rcx, rcx
    jz .gone
    mov rcx, [rcx + ROW_CELLS + CELL_SIZE]
    xor r15d, r15d                  ; 1 when another way to sign in exists
    cmp byte [rcx], 't'
    sete r15b
    DBCALL db_exec, sql_providers, 1
    test rax, rax
    jnz .abort
    xor r14d, r14d                  ; 1 when the provider is linked
    mov rbx, [db_q + PGQ.first]
.row:
    test rbx, rbx
    jz .checked
    mov rdi, [rbx + ROW_CELLS]
    mov rsi, [rbx + ROW_CELLS + 8]
    call provider_index
    mov rbx, [rbx + ROW_NEXT]
    test rax, rax
    js .row
    cmp rax, r12
    jne .other
    mov r14d, 1
    jmp .row
.other:
    mov rdi, rax
    call oauth_enabled
    or r15d, eax
    jmp .row
.checked:
    test r14d, r14d
    jz .not_linked
    test r15d, r15d
    jz .last
    mov rcx, [desc]
    DBP 1, [rcx + PD.enum], [rcx + PD.enum + 8]
    DBCALL db_exec, sql_unlink, 2
    test rax, rax
    jnz .abort
    DBCALL db_script, sql_commit, 0
    test rax, rax
    jnz .failed
    mov rax, [user + USER.name]
    mov rdx, [user + USER.name_len]
    KEEP account_name, rax, rdx
    SAID m_unlinked, account_name
    call reply_linked
    jmp .out
.gone:
    mov r13d, 9002
    jmp .refuse
.not_linked:
    mov r13d, 1030
    jmp .refuse
.last:
    mov r13d, 1043
.refuse:
    DBCALL db_script, sql_rollback, 0
    mov edi, r13d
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
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ----------------------------------------------------------------- logout ----

; oidc_logout_url(id_token, len) -> rax = where the browser ends the session at
; the provider, rdx | 0 when none is configured
FUNC oidc_logout_url
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    cmp qword [st_oauth_oidc_end_session_url + 8], 0
    je .none
    cmp qword [st_oauth_oidc_client_id + 8], 0
    je .none
    mov rdi, [st_oauth_oidc_end_session_url]
    mov rsi, [st_oauth_oidc_end_session_url + 8]
    call authority
    test rax, rax
    jz .none
    mov r13, rax

    ; post_logout_redirect_uri: the origin of the redirect URI, or of this server
    mov qword [prov], P_OIDC
    lea rax, [providers + P_OIDC * PD_size]
    mov [desc], rax
    call addresses
    mov rdi, [redirect]
    mov rsi, [redirect + 8]
    call authority
    test rax, rax
    jz .none
    mov r14, rdx                    ; without a default port
    lea rdi, [r14 + logout_path_len]
    call sb_new
    mov r15, rax
    mov rdi, rax
    SBM [redirect], r14
    SBL "/auth/login?logged_out=true"

    mov rdi, [st_oauth_oidc_end_session_url + 8]
    add rdi, [st_oauth_oidc_client_id + 8]
    add rdi, [r15 + SB.len]
    add rdi, r12
    lea rdi, [rdi + rdi * 2 + 256]
    call sb_new
    push rax
    push rax
    mov rdi, rax
    SBM [st_oauth_oidc_end_session_url], [st_oauth_oidc_end_session_url + 8]
    push rdi
    push rdi
    mov rdi, [st_oauth_oidc_end_session_url]
    mov rsi, [st_oauth_oidc_end_session_url + 8]
    cmp r13, rsi
    je .rootless
    mov edx, '?'
    call find_byte
    pop rdi
    pop rdi
    mov esi, '?'
    test rax, rax
    js .separator
    mov esi, '&'
    jmp .separator
.rootless:
    pop rdi
    pop rdi
    SBL "/"
    mov esi, '?'
.separator:
    call sb_putc
    SBL "client_id="
    mov rsi, [st_oauth_oidc_client_id]
    mov rdx, [st_oauth_oidc_client_id + 8]
    call form_put
    SBL "&post_logout_redirect_uri="
    mov rsi, [r15 + SB.ptr]
    mov rdx, [r15 + SB.len]
    call form_put
    test r12, r12
    jz .done
    SBL "&id_token_hint="
    mov rsi, rbx
    mov rdx, r12
    call form_put
.done:
    pop rax
    pop rax
    mov rdx, [rax + SB.len]
    mov rax, [rax + SB.ptr]
    jmp .out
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

; -------------------------------------------------------------- dashboard ----

SQL sql_panel, `WITH l AS (SELECT json_agg(json_build_object('path', v.path, 'label', v.label)) AS j FROM `, \
    `(VALUES ('DISCORD', 'discord', 'Discord', $2::boolean), ('GITHUB', 'github', 'GitHub', $3::boolean), `, \
    `('GOOGLE', 'google', 'Google', $4::boolean), ('OIDC', 'oidc', 'OIDC', $5::boolean)) v(provider, path, label, offered) `, \
    `WHERE v.offered AND NOT EXISTS (SELECT 1 FROM "OAuthProvider" o WHERE o."userId" = $1 AND o."provider"::text = v.provider)), `, \
    `k AS (SELECT json_agg(json_build_object('provider', o."provider", 'username', o."username") ORDER BY o."provider") AS j `, \
    `FROM "OAuthProvider" o WHERE o."userId" = $1) `, \
    `SELECT CASE WHEN l.j IS NOT NULL OR k.j IS NOT NULL THEN json_build_object(`, \
    `'links', COALESCE(l.j, '[]'), 'linked', COALESCE(k.j, '[]'))::text END FROM l, k`

section .rodata
LSTR v_true, "true"
LSTR v_false, "false"
section .text

; oauth_panel(user_id, len) -> rax = what the settings page offers to link and
; unlink, as JSON, rdx | 0 when there is neither
FUNC oauth_panel
    push rbx
    push r12
    sub rsp, 8
    DBP 0, rdi, rsi
    xor ebx, ebx
.offered:                               ; parameters $2 to $5
    mov rdi, rbx
    call oauth_enabled
    test eax, eax
    STRING rax, ecx, "false"
    jz .store
    STRING rax, ecx, "true"
.store:
    lea r12, [rbx + 1]
    shl r12, 4
    mov [db_params + r12], rax
    mov [db_params + r12 + 8], rcx
    inc ebx
    cmp ebx, 4
    jb .offered
    DBCALL db_text, sql_panel, 5
    test rax, rax
    jns .out
    xor eax, eax
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; oauth_login(sb or 0) -> rax = how many providers are offered, rdx = the last
; one's index; with a builder, the sign-in page's flags are written into it
FUNC oauth_login
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov rbx, rdi
    xor r12d, r12d                  ; offered
    xor r13d, r13d                  ; the last
    xor r14d, r14d                  ; index
.next:
    mov rdi, r14
    call oauth_enabled
    test eax, eax
    jz .skip
    inc r12d
    mov r13, r14
    test rbx, rbx
    jz .skip
    mov rdi, rbx
    SBL `,"oauth_`
    imul rax, r14, PD_size
    lea rcx, [providers]
    add rax, rcx
    SBM [rax + PD.path], [rax + PD.path + 8]
    SBL `":true`
.skip:
    inc r14d
    cmp r14d, 4
    jb .next
    test rbx, rbx
    jz .done
    test r12d, r12d
    jz .done
    mov rdi, rbx
    SBL `,"oauth":true`
.done:
    mov rax, r12
    mov rdx, r13
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
