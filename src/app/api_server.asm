; What the server says about itself (src/server/routes/api/server: public,
; settings/web, themes, status) and /api/version. The replies are described by
; tables of literal text, each followed by a value from the settings.

%include "macros.inc"
%include "structs.inc"
%include "app.inc"
%include "syscalls.inc"
%include "db.inc"

extern auth_require, user, api_error, api_internal, reply_json
extern sb_new, sb_put, sb_putc, sb_put_u64, json_escape, json_parse, json_get, json_write
extern req_arena, themes_json, code_json, code_json_end, db_q, db_params, db_exec
extern st_return_https, st_max_file_size, st_max_files, st_extensionless, st_default_format
extern st_files_default_compression_format, st_default_expiration, st_max_expiration
extern st_urls_route, st_file_requests_route, st_domains, st_invites_enabled
extern st_website_title, st_website_title_logo, st_website_external_links
extern st_website_login_background, st_website_login_background_blur, st_website_tos
extern st_theme_default, st_theme_dark, st_theme_light
extern st_chunks_max, st_chunks_size, st_chunks_enabled
extern st_features_file_requests, st_features_oauth_registration, st_user_registration
extern st_features_metrics_enabled, st_features_metrics_admin_only
extern st_oauth_bypass_local_login, st_oauth_login_only
extern st_oauth_discord_client_id, st_oauth_discord_client_secret
extern st_oauth_github_client_id, st_oauth_github_client_secret
extern st_oauth_google_client_id, st_oauth_google_client_secret
extern st_oauth_oidc_client_id, st_oauth_oidc_client_secret, st_oauth_oidc_authorize_url
extern st_oauth_oidc_token_url, st_oauth_oidc_userinfo_url
extern st_mfa_totp_enabled, st_mfa_passkeys_enabled, st_mfa_passkeys_rp_id, st_mfa_passkeys_origin
extern st_datasource_dir
extern ds_s3, ds_total, s3_bucket, s3_subdir

%define OUT_MAX (1 << 20)

; what follows the literal
%define V_NONE  0
%define V_BOOL  1
%define V_NUM   2
%define V_STR   3       ; "..", or null when empty
%define V_CALL  4       ; a routine that writes it (sb in rdi)
%define V_TEXT  5       ; "..", even when empty

%macro OUT 1-3 V_NONE, 0
section .rodata
%%s: db %1
%%len equ $ - %%s
section .data
    dq %%s, %%len, %2, %3
%endmacro

section .rodata
LSTR k_name, "name"
LSTR k_url, "url"

section .data
align 8

public_reply:
    OUT `{"oauth":{"bypassLocalLogin":`, V_BOOL, st_oauth_bypass_local_login
    OUT `,"loginOnly":`, V_BOOL, st_oauth_login_only
    OUT `},"oauthEnabled":`, V_CALL, oauth_enabled
    OUT `,"website":{"loginBackground":`, V_STR, st_website_login_background
    OUT `,"loginBackgroundBlur":`, V_BOOL, st_website_login_background_blur
    OUT `,"title":`, V_TEXT, st_website_title
    OUT `,"tos":true` ; (tos !== undefined) holds for null
    OUT `},"features":{"fileRequests":`, V_BOOL, st_features_file_requests
    OUT `,"oauthRegistration":`, V_BOOL, st_features_oauth_registration
    OUT `,"userRegistration":`, V_BOOL, st_user_registration
    OUT ``, V_CALL, metrics_admin_only
    OUT `},"mfa":{"passkeys":`, V_CALL, passkeys
    OUT `},"files":{"maxFileSize":`, V_TEXT, st_max_file_size + 8
    OUT `,"maxFilesPerUpload":`, V_NUM, st_max_files
    OUT `,"defaultFormat":`, V_TEXT, st_default_format
    OUT `,"defaultCompressionFormat":`, V_TEXT, st_files_default_compression_format
    OUT `,"defaultExpiration":`, V_STR, st_default_expiration + 8
    OUT `,"maxExpiration":`, V_STR, st_max_expiration + 8
    OUT `,"extensionlessUrls":`, V_BOOL, st_extensionless
    OUT `},"fileRequests":{"route":`, V_TEXT, st_file_requests_route
    OUT `},"chunks":{"max":`, V_TEXT, st_chunks_max
    OUT `,"size":`, V_TEXT, st_chunks_size
    OUT `,"enabled":`, V_BOOL, st_chunks_enabled
    OUT `},"firstSetup":`, V_CALL, first_setup
    OUT `,"domains":`, V_CALL, domains
    OUT `,"returnHttps":`, V_BOOL, st_return_https
    OUT ``, V_CALL, tos_text
    OUT `}`
    dq 0, 0, 0, 0

web_reply:
    OUT `{"config":{"chunks":{"enabled":`, V_BOOL, st_chunks_enabled
    OUT `,"max":`, V_TEXT, st_chunks_max
    OUT `,"size":`, V_TEXT, st_chunks_size
    OUT `},"files":{"maxFileSize":`, V_TEXT, st_max_file_size + 8
    OUT `,"maxFilesPerUpload":`, V_NUM, st_max_files
    OUT `,"defaultFormat":`, V_TEXT, st_default_format
    OUT `,"defaultCompressionFormat":`, V_TEXT, st_files_default_compression_format
    OUT `,"defaultExpiration":`, V_STR, st_default_expiration + 8
    OUT `,"maxExpiration":`, V_STR, st_max_expiration + 8
    OUT `,"extensionlessUrls":`, V_BOOL, st_extensionless
    OUT `},"urls":{"route":`, V_TEXT, st_urls_route
    OUT `},"fileRequests":{"route":`, V_TEXT, st_file_requests_route
    OUT `},"features":{"fileRequests":`, V_BOOL, st_features_file_requests
    OUT `,"metrics":{"enabled":`, V_BOOL, st_features_metrics_enabled
    OUT `,"adminOnly":`, V_BOOL, st_features_metrics_admin_only
    OUT `}},"domains":`, V_CALL, domains
    OUT `,"invites":{"enabled":`, V_BOOL, st_invites_enabled
    OUT `},"website":{"title":`, V_TEXT, st_website_title
    OUT `,"titleLogo":`, V_STR, st_website_title_logo
    OUT ``, V_CALL, external_links
    OUT `},"mfa":{"totp":{"enabled":`, V_BOOL, st_mfa_totp_enabled
    OUT `},"passkeys":{"enabled":`, V_BOOL, st_mfa_passkeys_enabled
    OUT `}},"oauthEnabled":`, V_CALL, oauth_enabled
    OUT `,"oauth":{"bypassLocalLogin":`, V_BOOL, st_oauth_bypass_local_login
    OUT `,"loginOnly":`, V_BOOL, st_oauth_login_only
    OUT `},"version":"4.8.5"},"codeMap":`, V_CALL, code_map
    OUT `}`
    dq 0, 0, 0, 0

section .rodata
SQL sql_first_setup, `SELECT "firstSetup"::int FROM "Zipline" LIMIT 1`

section .text

; quoted(sb, ptr, len)
quoted:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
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

; boolean(sb, value)
boolean:
    test rsi, rsi
    jz .false
    SBL "true"
    ret
.false:
    SBL "false"
    ret

; send(table): fill it in and reply
send:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov edi, OUT_MAX
    call sb_new
    mov rbx, rax
.next:
    cmp qword [r12], 0
    je .done
    mov rdi, rbx
    mov rsi, [r12]
    mov rdx, [r12 + 8]
    call sb_put
    mov rax, [r12 + 16]
    mov r13, [r12 + 24]
    mov rdi, rbx
    cmp rax, V_BOOL
    je .bool
    cmp rax, V_NUM
    je .num
    cmp rax, V_STR
    je .string
    cmp rax, V_TEXT
    je .text
    cmp rax, V_CALL
    jne .step
    call r13
    jmp .step
.bool:
    mov rsi, [r13]
    call boolean
    jmp .step
.num:
    mov rsi, [r13]
    call sb_put_u64
    jmp .step
.string:
    cmp qword [r13 + 8], 0
    jne .text
    SBL "null"
    jmp .step
.text:
    mov rsi, [r13]
    mov rdx, [r13 + 8]
    call quoted
.step:
    add r12, 32
    jmp .next
.done:
    cmp qword [rbx + SB.overflow], 0
    jne .full
    mov edi, 200
    mov rsi, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    call reply_json
    jmp .out
.full:
    call api_internal
.out:
    pop r13
    pop r12
    pop rbx
    ret

; ---------------------------------------------------------------- values -----

; {"discord":..}: which sign-in providers are set up
oauth_enabled:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
%macro PROVIDER 3-7
    SBL %1
    xor r12d, r12d
    cmp qword [st_features_oauth_registration], 0
    je %%no
%rep %0 - 2
    cmp qword [%3 + 8], 0
    je %%no
%rotate 1
%endrep
%rotate 2
    mov r12d, 1
%%no:
    mov rdi, rbx
    mov rsi, r12
    call boolean
    mov rdi, rbx
%endmacro
    PROVIDER `{"discord":`, 2, st_oauth_discord_client_id, st_oauth_discord_client_secret
    PROVIDER `,"github":`, 2, st_oauth_github_client_id, st_oauth_github_client_secret
    PROVIDER `,"google":`, 2, st_oauth_google_client_id, st_oauth_google_client_secret
    PROVIDER `,"oidc":`, 5, st_oauth_oidc_client_id, st_oauth_oidc_client_secret, \
        st_oauth_oidc_authorize_url, st_oauth_oidc_token_url, st_oauth_oidc_userinfo_url
    SBL "}"
    add rsp, 8
    pop r12
    pop rbx
    ret

; ,"metrics":{"adminOnly":true}, or nothing
metrics_admin_only:
    cmp qword [st_features_metrics_admin_only], 0
    je .out
    SBL `,"metrics":{"adminOnly":true}`
.out:
    ret

passkeys:
    xor esi, esi
    cmp qword [st_mfa_passkeys_enabled], 0
    je boolean
    cmp qword [st_mfa_passkeys_rp_id + 8], 0
    je boolean
    cmp qword [st_mfa_passkeys_origin + 8], 0
    je boolean
    mov esi, 1
    jmp boolean

first_setup:
    push rbx
    mov rbx, rdi
    DBCALL db_exec, sql_first_setup, 0
    xor esi, esi
    test rax, rax
    jnz .out
    mov rax, [db_q + PGQ.first]
    test rax, rax
    jz .out
    mov rax, [rax + ROW_CELLS]
    cmp byte [rax], '1'
    sete sil
.out:
    mov rdi, rbx
    call boolean
    pop rbx
    ret

domains:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov esi, '['
    call sb_putc
    xor r12d, r12d
.next:
    cmp r12, [st_domains + 8]
    jae .done
    test r12, r12
    jz .first
    mov rdi, rbx
    mov esi, ','
    call sb_putc
.first:
    mov rax, r12
    shl rax, 4
    add rax, [st_domains]
    mov rdi, rbx
    mov rsi, [rax]
    mov rdx, [rax + 8]
    call quoted
    inc r12
    jmp .next
.done:
    mov rdi, rbx
    mov esi, ']'
    call sb_putc
    pop r13
    pop r12
    pop rbx
    ret

; ,"tos":<the file's text>: read when asked, at most 512 KiB
tos_text:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    cmp qword [st_website_tos + 8], 0
    je .out
    mov edi, AT_FDCWD
    mov rsi, [st_website_tos]
    mov edx, O_RDONLY | O_CLOEXEC
    xor r10d, r10d
    SYSCALL SYS_openat
    test rax, rax
    js .out
    mov r12, rax
    mov edi, (512 << 10) + 8
    call sb_new
    mov r13, rax
.read:
    mov rdx, (512 << 10)
    sub rdx, [r13 + SB.len]
    jz .close
    mov rsi, [r13 + SB.ptr]
    add rsi, [r13 + SB.len]
    mov rdi, r12
    SYSCALL SYS_read
    test rax, rax
    jle .close
    add [r13 + SB.len], rax
    jmp .read
.close:
    mov rdi, r12
    SYSCALL SYS_close
    mov rdi, rbx
    SBL `,"tos":`
    mov rsi, [r13 + SB.ptr]
    mov rdx, [r13 + SB.len]
    call quoted
.out:
    pop r13
    pop r12
    pop rbx
    ret

; ,"externalLinks":[{"name":..,"url":..}]
external_links:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    cmp qword [st_website_external_links + 8], 0
    je .out
    mov rdi, [req_arena]
    mov rsi, [st_website_external_links]
    mov rdx, [st_website_external_links + 8]
    call json_parse
    test rax, rax
    js .out
    cmp qword [rax + JSON.type], J_ARRAY
    jne .out
    mov r12, [rax + JSON.child]
    mov rdi, rbx
    SBL `,"externalLinks":[`
    xor r13d, r13d
.next:
    test r12, r12
    jz .done
    mov rdi, rbx
    test r13, r13
    jz .first
    mov esi, ','
    call sb_putc
    mov rdi, rbx
.first:
    mov r13d, 1
    SBL `{"name":`
    mov rdi, r12
    lea rsi, [k_name]
    mov edx, k_name_len
    call .member
    SBL `,"url":`
    mov rdi, r12
    lea rsi, [k_url]
    mov edx, k_url_len
    call .member
    SBL "}"
    mov r12, [r12 + JSON.next]
    jmp .next
.done:
    mov rdi, rbx
    mov esi, ']'
    call sb_putc
.out:
    pop r13
    pop r12
    pop rbx
    ret
.member:
    sub rsp, 8
    call json_get
    add rsp, 8
    mov rdi, rbx
    test rax, rax
    jz .null
    mov rsi, rax
    jmp json_write
.null:
    SBL "null"
    ret

code_map:
    lea rsi, [code_json]
    lea rdx, [code_json_end]
    sub rdx, rsi
    jmp sb_put

; datasource_path(sb in rbx): the directory, absolute, as a JSON string
datasource_path:
    push r12
    push r13
    push r14
    mov r12, [st_datasource_dir]
    mov r13, [st_datasource_dir + 8]
    mov edi, 8192
    call sb_new
    mov r14, rax
    cmp byte [r12], '/'
    je .append
    mov rdi, [rax + SB.ptr]
    mov esi, 4096
    SYSCALL SYS_getcwd
    test rax, rax
    js .append
    dec rax
    mov [r14 + SB.len], rax
    cmp r13, 2
    jb .slash
    cmp word [r12], './'
    jne .slash
    add r12, 2
    sub r13, 2
.slash:
    mov rdi, r14
    mov esi, '/'
    call sb_putc
.append:
    mov rdi, r14
    mov rsi, r12
    mov rdx, r13
    call sb_put
    mov rax, [r14 + SB.ptr]
    mov rdx, [r14 + SB.len]
    cmp rdx, 1
    jbe .done
    cmp byte [rax + rdx - 1], '/'
    jne .done
    dec rdx
.done:
    mov rdi, rbx
    mov rsi, rax
    call quoted
    pop r14
    pop r13
    pop r12
    ret

; ---------------------------------------------------------------- routes -----

FUNC api_server_public
    sub rsp, 8
    lea rdi, [public_reply]
    call send
    add rsp, 8
    ret

FUNC api_server_web
    sub rsp, 8
    call auth_require
    test eax, eax
    jz .out
    lea rdi, [web_reply]
    call send
.out:
    add rsp, 8
    ret

FUNC api_themes
    push rbx
    mov edi, OUT_MAX
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBL `{"themes":`
    call themes_json
    mov rdi, rbx
    SBL `,"defaultTheme":{"default":`
    mov rsi, [st_theme_default]
    mov rdx, [st_theme_default + 8]
    call quoted
    mov rdi, rbx
    SBL `,"dark":`
    mov rsi, [st_theme_dark]
    mov rdx, [st_theme_dark + 8]
    call quoted
    mov rdi, rbx
    SBL `,"light":`
    mov rsi, [st_theme_light]
    mov rdx, [st_theme_light + 8]
    call quoted
    mov rdi, rbx
    SBL "}}"
    mov edi, 200
    mov rsi, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    call reply_json
    pop rbx
    ret

; GET /api/server/status: the space on the datasource's filesystem, or what the
; bucket holds
FUNC api_server_status
    push rbx
    push r12
    push r13
    sub rsp, 128                    ; struct statfs
    call auth_require
    test eax, eax
    jz .out
    cmp qword [user + USER.role], ROLE_ADMIN
    jb .forbidden
    cmp qword [ds_s3], 0
    jne .bucket
    mov rdi, [st_datasource_dir]
    mov rsi, rsp
    SYSCALL SYS_statfs
    test rax, rax
    js .internal
    mov edi, 8192
    call sb_new
    mov rbx, rax
    mov r12, [rsp + 8]              ; f_bsize
    mov rdi, rax
    SBL `{"datasource":"local","storage":{"used":`
    mov rsi, [rsp + 16]             ; f_blocks
    sub rsi, [rsp + 24]             ; f_bfree
    imul rsi, r12
    call sb_put_u64
    mov rdi, rbx
    SBL `,"total":`
    mov rsi, [rsp + 16]
    imul rsi, r12
    call sb_put_u64
    mov rdi, rbx
    SBL `,"available":`
    mov rsi, [rsp + 32]             ; f_bavail
    imul rsi, r12
    call sb_put_u64
    mov rdi, rbx
    SBL `,"path":`
    call datasource_path
    mov rdi, rbx
    SBL "}}"
.reply:
    mov edi, 200
    mov rsi, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    call reply_json
    jmp .out
.bucket:
    call ds_total
    test rax, rax
    js .internal
    mov r12, rax
    mov edi, 4096                   ; "<bucket>[/<subdirectory>]"
    call sb_new
    mov r13, rax
    mov rdi, rax
    SBM [s3_bucket], [s3_bucket + 8]
    cmp qword [s3_subdir + 8], 0
    je .named
    SBL "/"
    mov rsi, [s3_subdir]
    mov rdx, [s3_subdir + 8]
    cmp byte [rsi + rdx - 1], '/'
    jne .subdirectory
    dec rdx
.subdirectory:
    call sb_put
.named:
    mov edi, 8192
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBL `{"datasource":"s3","storage":{"used":`
    mov rsi, r12
    call sb_put_u64
    mov rdi, rbx
    SBL `,"total":null,"available":null,"path":`
    mov rsi, [r13 + SB.ptr]
    mov rdx, [r13 + SB.len]
    call quoted
    mov rdi, rbx
    SBL "}}"
    jmp .reply
.forbidden:
    mov edi, 3000
    call api_error
    jmp .out
.internal:
    call api_internal
.out:
    add rsp, 128
    pop r13
    pop r12
    pop rbx
    ret

