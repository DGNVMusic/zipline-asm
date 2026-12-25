; Two-factor sign-in: TOTP (/api/user/mfa/totp) and passkeys
; (/api/user/mfa/passkey, /api/auth/webauthn), as upstream's routes answer.
;
; The challenges handed out live in memory the workers share: a registration's
; for three minutes under the user's id, a sign-in's for two under the id in
; its cookie.

%include "macros.inc"
%include "structs.inc"
%include "http.inc"
%include "db.inc"
%include "app.inc"
%include "webauthn.inc"
%include "crypto.inc"

extern read_json, json_string, json_trimmed, json_get, json_parse
extern api_error, api_internal, reply_json, reply_json_db, req_arena
extern sb_new, sb_put, sb_putc, sb_put_u64, json_escape, ralloc, res_header
extern db_exec, db_text, db_q, db_params
extern auth_require, user, user_json, session_start, client_valid, get_cookie
extern token_create, totp_verify, time_mono_ms, time_now_ms, random_bytes
extern b32_encode, b32_decode, b64_encode, b64_decode, pct_encode, pct_decode, mem_eq, mem_copy
extern qr_encode, qr_svg, wa_register, wa_authenticate, make_cuid, time_fmt_http
extern json_write, fmt_u64
extern st_mfa_totp_enabled, st_mfa_totp_issuer, st_mfa_passkeys_enabled
extern st_mfa_passkeys_rp_id, st_mfa_passkeys_origin, st_return_https
extern log_begin, log_msg, log_kv, log_end

%define SECRET_BYTES 16         ; a new TOTP secret
%define SECRET_MIN   16         ; what otplib takes
%define SECRET_MAX   64
%define CHALLENGE_LEN 43        ; 32 bytes as base64url

; ------------------------------------------------------- the challenge cache --

%define KEY_MAX 96
struc SLOT
    .klen    resq 1             ; 0: free
    .expires resq 1             ; milliseconds, monotonic
    .key     resb KEY_MAX
    .value   resb 48
endstruc

struc TABLE
    .lock    resq 1
    .count   resq 1             ; slots
    .ttl     resq 1             ; milliseconds
    .slots   resb 0
endstruc

%define REG_SLOTS  1024
%define AUTH_SLOTS 4096

section .rodata
LSTR log_passkey, "api::user::mfa::passkey"
LSTR log_totp, "api::user::mfa::totp"
LSTR log_webauthn, "api::auth::webauthn"
LSTR k_code, "code"
LSTR k_secret, "secret"
LSTR k_response, "response"
LSTR k_name, "name"
LSTR k_id, "id"
LSTR k_user, "username"
LSTR msg_secret, "user generated TOTP secret"
LSTR msg_enabled, "user enabled TOTP"
LSTR msg_disabled, "user disabled TOTP"
LSTR msg_created, "user created a new passkey"
LSTR msg_deleted, "user deleted a passkey"
LSTR msg_passkey_in, "user logged in with passkey"
LSTR msg_invalid, "invalid webauthn attempt"
LSTR msg_reg_error, "error verifying passkey registration"
LSTR msg_auth_error, "error verifying passkey authentication"
LSTR msg_auth_failed, "failed passkey authentication attempt"
LSTR s_zipline, "Zipline"
LSTR cookie_challenge, "webauthn-challenge-id"
LSTR h_set_cookie, "set-cookie"
LSTR s_single, "singleDevice"
LSTR s_multi, "multiDevice"
LSTR body_enabled, '{"enabled":true}'
LSTR svg_prefix, "data:image/svg+xml;base64,"

SQL sql_totp_state, `SELECT "totpSecret" FROM "User" WHERE "id" = $1`
SQL sql_totp_enable, `UPDATE "User" SET "totpSecret" = $1, "updatedAt" = now() WHERE "id" = $2 AND "totpSecret" IS NULL RETURNING "id"`
SQL sql_totp_disable, `UPDATE "User" SET "totpSecret" = NULL, "updatedAt" = now() WHERE "id" = $1`

SQL sql_passkeys, `SELECT COALESCE(json_agg(json_build_object('id', "id", 'createdAt', `, TS_OPEN, `"createdAt"`, TS_CLOSE, \
    `, 'updatedAt', `, TS_OPEN, `"updatedAt"`, TS_CLOSE, `, 'lastUsed', `, TS_OPEN, `"lastUsed"`, TS_CLOSE, \
    `, 'name', "name") ORDER BY "lastUsed" DESC), '[]')::text FROM "UserPasskey" WHERE "userId" = $1`

; the registrations that read as upstream's schema reads them, as descriptors
SQL sql_exclude, `SELECT COALESCE(json_agg(CASE WHEN w ? 'transports' `, \
    `THEN jsonb_build_object('id', w->'id', 'type', 'public-key', 'transports', w->'transports') `, \
    `ELSE jsonb_build_object('id', w->'id', 'type', 'public-key') END), '[]')::text `, \
    `FROM (SELECT "reg"->'webauthn' AS w FROM "UserPasskey" WHERE "userId" = $1) p WHERE `, \
    `jsonb_typeof(w) = 'object' AND jsonb_typeof(w->'webAuthnUserID') = 'string' AND jsonb_typeof(w->'id') = 'string' `, \
    `AND jsonb_typeof(w->'publicKey') = 'string' AND jsonb_typeof(w->'counter') = 'number' `, \
    `AND (NOT w ? 'transports' OR (jsonb_typeof(w->'transports') = 'array' AND NOT jsonb_path_exists(w->'transports', 'strict $[*] ? (@.type() != "string")'))) `, \
    `AND (NOT w ? 'deviceType' OR jsonb_typeof(w->'deviceType') = 'string') `, \
    `AND (NOT w ? 'backedUp' OR jsonb_typeof(w->'backedUp') = 'boolean')`

SQL sql_passkey_new, `INSERT INTO "UserPasskey" ("id", "updatedAt", "userId", "name", "reg", "lastUsed") `, \
    `VALUES ($1, now(), $2, $3, jsonb_build_object('webauthn', jsonb_strip_nulls(jsonb_build_object(`, \
    `'webAuthnUserID', $4::text, 'id', $5::text, 'publicKey', $6::text, 'counter', $7::bigint, `, \
    `'transports', $8::jsonb, 'deviceType', $9::text, 'backedUp', $10::boolean))), now())`
SQL sql_passkey_drop, `DELETE FROM "UserPasskey" WHERE "userId" = $1 AND "id" = $2 RETURNING "id"`

; the passkey with a credential id, and whether its registration reads
SQL sql_passkey_by_cred, `SELECT p."id", p."userId", u."username", `, \
    `(jsonb_typeof(w) = 'object' AND jsonb_typeof(w->'webAuthnUserID') = 'string' AND jsonb_typeof(w->'id') = 'string' `, \
    `AND jsonb_typeof(w->'publicKey') = 'string' AND jsonb_typeof(w->'counter') = 'number' `, \
    `AND (NOT w ? 'transports' OR (jsonb_typeof(w->'transports') = 'array' AND NOT jsonb_path_exists(w->'transports', 'strict $[*] ? (@.type() != "string")'))) `, \
    `AND (NOT w ? 'deviceType' OR jsonb_typeof(w->'deviceType') = 'string') `, \
    `AND (NOT w ? 'backedUp' OR jsonb_typeof(w->'backedUp') = 'boolean'))::int, `, \
    `w->>'publicKey', `, \
    `CASE WHEN jsonb_typeof(w->'counter') = 'number' THEN greatest(0, least(4294967296, (w->>'counter')::numeric))::bigint END `, \
    `FROM "UserPasskey" p JOIN "User" u ON u."id" = p."userId", LATERAL (SELECT p."reg"->'webauthn' AS w) x `, \
    `WHERE p."reg" #>> '{webauthn,id}' = $1 LIMIT 1`
SQL sql_passkey_used, `UPDATE "UserPasskey" SET "lastUsed" = now(), "updatedAt" = now(), `, \
    `"reg" = jsonb_build_object('webauthn', jsonb_set("reg"->'webauthn', '{counter}', to_jsonb($1::bigint))) WHERE "id" = $2`

section .bss align=8
reg_table:  resq 1
auth_table: resq 1
new_id:     resb 24
challenge:  resb 48
number:     resb 32
used_counter: resq 1            ; the passkey just signed in with
used_len:   resq 1
used_id:    resb 64

section .text

; map(slots, ttl) -> the table | 0
map:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    imul rsi, rdi, SLOT_size
    add rsi, TABLE_size
    xor edi, edi
    mov edx, PROT_READ | PROT_WRITE
    mov r10d, MAP_SHARED | MAP_ANONYMOUS
    mov r8, -1
    xor r9d, r9d
    SYSCALL SYS_mmap
    cmp rax, -4095
    jae .bad
    mov [rax + TABLE.count], r12
    mov [rax + TABLE.ttl], r13
    jmp .out
.bad:
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; mfa_init() -> 0 | -errno: before the workers are forked
FUNC mfa_init
    sub rsp, 8
    mov edi, REG_SLOTS
    mov esi, 3 * 60000
    call map
    test rax, rax
    jz .bad
    mov [reg_table], rax
    mov edi, AUTH_SLOTS
    mov esi, 2 * 60000
    call map
    test rax, rax
    jz .bad
    mov [auth_table], rax
    xor eax, eax
    add rsp, 8
    ret
.bad:
    mov rax, -ENOMEM
    add rsp, 8
    ret

%macro LOCK_TABLE 1
%%try:
    mov eax, 1
    xchg eax, [%1 + TABLE.lock]
    test eax, eax
    jz %%locked
    pause
    jmp %%try
%%locked:
%endmacro

; find(rbx = table, r12 = key, r13 = len, r15 = now) -> rax = its live slot | 0
; Call with the table locked.
find:
    push r14
    push rbp
    sub rsp, 8
    lea r14, [rbx + TABLE.slots]
    mov rbp, [rbx + TABLE.count]
.slot:
    cmp [r14 + SLOT.klen], r13
    jne .next
    cmp [r14 + SLOT.expires], r15
    jbe .next
    lea rdi, [r14 + SLOT.key]
    mov rsi, r13
    mov rdx, r12
    mov rcx, r13
    call mem_eq
    test eax, eax
    jz .next
    mov rax, r14
    jmp .out
.next:
    add r14, SLOT_size
    dec rbp
    jnz .slot
    xor eax, eax
.out:
    add rsp, 8
    pop rbp
    pop r14
    ret

; cache_get(table, key, len, out) -> 1 with the value copied out | 0
; cache_take(table, key, len, out): the same, and the entry is gone
cache_lookup:                       ; r8 = take it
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
    mov rbp, r8
    test r13, r13
    jz .none
    cmp r13, KEY_MAX
    ja .none
    call time_mono_ms
    mov r15, rax
    LOCK_TABLE rbx
    call find
    test rax, rax
    jz .unlock
    test rbp, rbp
    jz .copy
    mov qword [rax + SLOT.klen], 0
.copy:
    mov rdi, r14
    lea rsi, [rax + SLOT.value]
    mov ecx, 48
    rep movsb
    mov eax, 1
.unlock:
    mov dword [rbx + TABLE.lock], 0
    jmp .out
.none:
    xor eax, eax
.out:
    add rsp, 8
    pop rbp
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

cache_get:
    xor r8d, r8d
    jmp cache_lookup

cache_take:
    mov r8d, 1
    jmp cache_lookup

; cache_put(table, key, len, value): the key's slot, or a free or finished one,
; or else the one that would have finished first
cache_put:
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
    test r13, r13
    jz .out
    cmp r13, KEY_MAX
    ja .out
    call time_mono_ms
    mov r15, rax
    LOCK_TABLE rbx
    call find
    test rax, rax
    jnz .fill
    lea rax, [rbx + TABLE.slots]
    mov rbp, rax                    ; the best so far
    mov rcx, [rbx + TABLE.count]
.slot:
    cmp qword [rax + SLOT.klen], 0
    je .take
    cmp [rax + SLOT.expires], r15
    jbe .take
    mov rdx, [rax + SLOT.expires]
    cmp rdx, [rbp + SLOT.expires]
    cmovb rbp, rax
    add rax, SLOT_size
    dec rcx
    jnz .slot
    mov rax, rbp
    jmp .fill
.take:
.fill:
    mov [rax + SLOT.klen], r13
    mov rdx, [rbx + TABLE.ttl]
    add rdx, r15
    mov [rax + SLOT.expires], rdx
    lea rdi, [rax + SLOT.key]
    mov rsi, r12
    mov rcx, r13
    rep movsb
    lea rdi, [rax + SLOT.value]
    mov rsi, r14
    mov ecx, 48
    rep movsb
    mov dword [rbx + TABLE.lock], 0
.out:
    add rsp, 8
    pop rbp
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; new_challenge(): 32 random bytes as base64url in `challenge` -> 0 | -errno
new_challenge:
    push rbx
    sub rsp, 48
    mov rdi, rsp
    mov esi, 32
    call random_bytes
    test rax, rax
    js .out
    lea rdi, [challenge]
    mov rsi, rsp
    mov edx, 32
    mov ecx, B64_URL | B64_NOPAD
    call b64_encode
    xor eax, eax
.out:
    add rsp, 48
    pop rbx
    ret

; ------------------------------------------------------------------ helpers --

; note(source, len, msg, len): an info line naming the signed-in user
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
    mov rsi, rbx
    mov rdx, r12
    call log_begin
    mov rdi, r13
    mov rsi, r14
    call log_msg
    lea rdi, [k_user]
    mov esi, k_user_len
    mov rdx, [user + USER.name]
    mov rcx, [user + USER.name_len]
    call log_kv
    call log_end
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

%macro NOTE 2
    lea rdi, [%1]
    mov esi, %1_len
    lea rdx, [%2]
    mov ecx, %2_len
    call note
%endmacro

; reply_user(): the signed-in user, as these routes return it
reply_user:
    sub rsp, 8
    mov rdi, [user + USER.id]
    mov rsi, [user + USER.id_len]
    call user_json
    add rsp, 8
    test rax, rax
    jz api_internal
    mov rsi, rax
    mov edi, 200
    jmp reply_json_db

; totp_allowed() -> 1 | 0 with the reply made: signed in, and TOTP is on
totp_allowed:
    sub rsp, 8
    call auth_require
    add rsp, 8
    test eax, eax
    jz .out
    cmp qword [st_mfa_totp_enabled], 0
    jne .out
    sub rsp, 8
    mov edi, 1054
    call api_error
    add rsp, 8
    xor eax, eax
.out:
    ret

; passkeys_on() -> 1 | 0
FUNC passkeys_on
    xor eax, eax
    cmp qword [st_mfa_passkeys_enabled], 0
    je .out
    cmp qword [st_mfa_passkeys_rp_id + 8], 0
    je .out
    cmp qword [st_mfa_passkeys_origin + 8], 0
    je .out
    mov eax, 1
.out:
    ret

; passkeys_configured() -> 1 | 0 with 9002 replied
passkeys_configured:
    call passkeys_on
    test eax, eax
    jnz .out
    sub rsp, 8
    mov edi, 9002
    call api_error
    add rsp, 8
    xor eax, eax
.out:
    ret

; passkey_allowed() -> 1 | 0 with the reply made: signed in, and passkeys are on
passkey_allowed:
    sub rsp, 8
    call auth_require
    add rsp, 8
    test eax, eax
    jnz passkeys_configured
    ret

; utf16_units(ptr, len) -> a JavaScript string's length
utf16_units:
    xor eax, eax
.byte:
    test rsi, rsi
    jz .out
    movzx ecx, byte [rdi]
    inc rdi
    dec rsi
    mov edx, ecx
    and edx, 0xc0
    cmp edx, 0x80
    je .byte
    inc eax
    cmp ecx, 0xf0
    jb .byte
    inc eax
    jmp .byte
.out:
    ret

; code_of(object) -> rax = the six characters of "code" | 0 when the schema
; refuses them, rdx = the bytes
code_of:
    push rbx
    push r12
    sub rsp, 8
    lea rsi, [k_code]
    mov edx, k_code_len
    call json_string
    cmp rax, -1
    je .bad
    test rax, rax
    jz .bad
    mov rbx, rax
    mov r12, rdx
    mov rdi, rax
    mov rsi, rdx
    call utf16_units
    cmp eax, 6
    jne .bad
    mov rax, rbx
    mov rdx, r12
    jmp .out
.bad:
    xor eax, eax
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; --------------------------------------------------------------------- TOTP --

; uri_part(sb, ptr, len): encodeURIComponent, but ':' stays
uri_part:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    lea r13, [rsi + rdx]
.part:
    mov r14, r12
.colon:
    cmp r14, r13
    jae .encode
    cmp byte [r14], ':'
    je .encode
    inc r14
    jmp .colon
.encode:
    mov rdi, rbx
    mov rsi, r12
    mov rdx, r14
    sub rdx, r12
    call pct_encode
    cmp r14, r13
    jae .out
    mov rdi, rbx
    mov esi, ':'
    call sb_putc
    lea r12, [r14 + 1]
    jmp .part
.out:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; totp_uri(sb, issuer, issuer_len, username, username_len, secret, secret_len
; on the stack): the otpauth address as otplib writes it
; Arguments: rdi = sb, rsi/rdx = issuer, rcx/r8 = username, r9 = secret (26
; characters of base32, its length in r10)
FUNC totp_uri
    push rbx
    push r12
    push r13
    push r14
    push r15
    push rbp
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi                    ; issuer
    mov r13, rdx
    mov r14, rcx                    ; username
    mov r15, r8
    mov rbp, r9                     ; secret
    mov [rsp], r10
    mov rdi, rbx
    SBL "otpauth://totp/"
    test r13, r13
    jz .account
    mov rdi, rbx
    mov rsi, r12
    mov rdx, r13
    call uri_part
    mov rdi, rbx
    SBL ":"
.account:
    mov rdi, rbx
    mov rsi, r14
    mov rdx, r15
    call uri_part
    mov rdi, rbx
    SBL "?secret="
    mov rsi, rbp
    mov rdx, [rsp]
    call sb_put
    test r13, r13
    jz .out
    SBL "&issuer="
    mov rsi, r12
    mov rdx, r13
    call pct_encode
.out:
    add rsp, 8
    pop rbp
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; totp_enrolment(out_secret) -> rax = the QR code of a new secret as a data URL
; | 0, rdx = its length. The secret's 26 characters go to out_secret.
FUNC totp_enrolment
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 40
    mov rbx, rdi                    ; the secret
    mov rdi, rsp
    mov esi, SECRET_BYTES
    call random_bytes
    test rax, rax
    js .bad
    mov rdi, rbx
    mov rsi, rsp
    mov edx, SECRET_BYTES
    call b32_encode
    mov rdi, rbx
    call totp_qr
    jmp .out
.bad:
    xor eax, eax
.out:
    add rsp, 40
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; totp_qr(secret) -> rax = the QR code that enrols this 26-character secret, as
; a data URL | 0, rdx = its length
FUNC totp_qr
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov rbx, rdi

    mov rax, [st_mfa_totp_issuer + 8]
    add rax, [user + USER.name_len]
    lea rax, [rax + rax * 8]        ; every byte may be escaped, twice for the issuer
    lea rdi, [rax + 256]
    call sb_new
    mov r12, rax
    mov rdi, rax
    mov rsi, [st_mfa_totp_issuer]
    mov rdx, [st_mfa_totp_issuer + 8]
    mov rcx, [user + USER.name]
    mov r8, [user + USER.name_len]
    mov r9, rbx
    mov r10d, 26
    call totp_uri

    mov rdi, [r12 + SB.ptr]
    mov rsi, [r12 + SB.len]
    call qr_encode
    test rax, rax
    jz .bad                         ; too long for any QR code
    mov r13, rax                    ; modules a side
    imul rdi, rax, 12
    imul rdi, r13
    add rdi, 512
    call sb_new
    mov r14, rax
    mov rdi, rax
    call qr_svg

    mov rax, [r14 + SB.len]
    lea rax, [rax + rax * 2]
    shr rax, 1                      ; more than the 4/3 base64 takes
    lea rdi, [rax + 64]
    call ralloc
    mov r12, rax
    mov rdi, rax
    lea rsi, [svg_prefix]
    mov edx, svg_prefix_len
    call mem_copy
    mov rdi, rax
    mov rsi, [r14 + SB.ptr]
    mov rdx, [r14 + SB.len]
    xor ecx, ecx
    call b64_encode
    lea rdx, [rax + svg_prefix_len]
    mov rax, r12
    jmp .out
.bad:
    xor eax, eax
.out:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; totp_state() -> rax = the signed-in user's secret | 0 when there is none,
; rdx = its length, or rax = -1 after a failure
FUNC totp_state
    sub rsp, 8
    DBP 0, [user + USER.id], [user + USER.id_len]
    DBCALL db_exec, sql_totp_state, 1
    add rsp, 8
    test rax, rax
    jnz .bad
    xor eax, eax
    xor edx, edx
    mov rcx, [db_q + PGQ.first]
    test rcx, rcx
    jz .out
    mov rax, [rcx + ROW_CELLS]
    mov rdx, [rcx + ROW_CELLS + 8]
    test rdx, rdx
    jnz .out
    xor eax, eax                    ; an empty secret is none
.out:
    ret
.bad:
    mov rax, -1
    ret

; GET /api/user/mfa/totp
FUNC api_totp_get
    push rbx
    push r12
    sub rsp, 40
    call totp_allowed
    test eax, eax
    jz .out
    RATE 20, 5, 1, 1, .out
    call totp_state
    cmp rax, -1
    je .failed
    test rax, rax
    jz .new
    mov edi, 200
    lea rsi, [body_enabled]
    mov edx, body_enabled_len
    call reply_json
    jmp .out
.new:
    mov rdi, rsp
    call totp_enrolment
    test rax, rax
    jz .failed
    mov rbx, rax
    mov r12, rdx
    NOTE log_totp, msg_secret
    lea rdi, [r12 + 128]
    call sb_new
    push rax
    push rax
    mov rdi, rax
    SBL `{"secret":"`
    lea rsi, [rsp + 16]
    mov edx, 26
    call sb_put
    SBL `","qrcode":"`
    SBM rbx, r12
    SBL `"}`
    pop rax
    pop rax
    mov rsi, [rax + SB.ptr]
    mov rdx, [rax + SB.len]
    mov edi, 200
    call reply_json
    jmp .out
.failed:
    call api_internal
.out:
    add rsp, 40
    pop r12
    pop rbx
    ret

; POST /api/user/mfa/totp {code, secret}
FUNC api_totp_post
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 64 + 16                ; the decoded secret
    call read_json
    test rax, rax
    jz .out
    mov rbx, rax
    mov rdi, rax
    call code_of
    test rax, rax
    jz .schema
    mov r12, rax                    ; code
    mov r13, rdx
    mov rdi, rbx
    lea rsi, [k_secret]
    mov edx, k_secret_len
    call json_string
    cmp rax, -1
    je .schema
    test rax, rax
    jz .schema
    mov r14, rax                    ; secret
    mov r15, rdx
    call totp_allowed
    test eax, eax
    jz .out
    call totp_state
    cmp rax, -1
    je .failed
    test rax, rax
    jnz .already

    ; a secret otplib would not take is no valid code's
    mov rdi, rsp
    mov rsi, r14
    mov rdx, r15
    mov ecx, SECRET_MAX
    call b32_decode
    cmp rax, SECRET_MIN
    jl .wrong
    mov rdi, r12
    mov rsi, r13
    mov rdx, r14
    mov rcx, r15
    call totp_verify
    test eax, eax
    jz .wrong

    DBP 0, r14, r15
    DBP 1, [user + USER.id], [user + USER.id_len]
    DBCALL db_exec, sql_totp_enable, 2
    test rax, rax
    jnz .failed
    cmp qword [db_q + PGQ.nrows], 0
    je .already
    NOTE log_totp, msg_enabled
    call reply_user
    jmp .out
.already:
    mov edi, 1069
    call api_error
    jmp .out
.wrong:
    mov edi, 1045
    call api_error
    jmp .out
.schema:
    mov edi, 1000
    call api_error
    jmp .out
.failed:
    call api_internal
.out:
    add rsp, 64 + 16
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; DELETE /api/user/mfa/totp {code}
FUNC api_totp_delete
    push rbx
    push r12
    push r13
    call read_json
    test rax, rax
    jz .out
    mov rdi, rax
    call code_of
    test rax, rax
    jz .schema
    mov r12, rax
    mov r13, rdx
    call totp_allowed
    test eax, eax
    jz .out
    call totp_state
    cmp rax, -1
    je .failed
    test rax, rax
    jz .none
    mov rdi, r12
    mov rsi, r13
    mov rcx, rdx
    mov rdx, rax
    call totp_verify
    test eax, eax
    jz .wrong
    DBP 0, [user + USER.id], [user + USER.id_len]
    DBCALL db_exec, sql_totp_disable, 1
    test rax, rax
    jnz .failed
    NOTE log_totp, msg_disabled
    call reply_user
    jmp .out
.none:
    mov edi, 1053
    call api_error
    jmp .out
.wrong:
    mov edi, 1045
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

; ----------------------------------------------------------------- passkeys --

; GET /api/user/mfa/passkey
FUNC api_passkeys_get
    sub rsp, 8
    call passkey_allowed
    test eax, eax
    jz .out
    DBP 0, [user + USER.id], [user + USER.id_len]
    DBCALL db_text, sql_passkeys, 1
    test rax, rax
    jle .failed
    mov rsi, rax
    mov edi, 200
    call reply_json_db
.out:
    add rsp, 8
    ret
.failed:
    add rsp, 8
    jmp api_internal

; registration_options() -> rax = the options' JSON | 0, rdx = its length
; For the signed-in user, with the challenge they already have if it still runs.
FUNC registration_options
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rdi, [reg_table]
    mov rsi, [user + USER.id]
    mov rdx, [user + USER.id_len]
    lea rcx, [challenge]
    call cache_get
    test eax, eax
    jnz .have
    call new_challenge
    test rax, rax
    jnz .bad
    mov rdi, [reg_table]
    mov rsi, [user + USER.id]
    mov rdx, [user + USER.id_len]
    lea rcx, [challenge]
    call cache_put
.have:
    DBP 0, [user + USER.id], [user + USER.id_len]
    DBCALL db_text, sql_exclude, 1
    test rax, rax
    jle .bad
    ; PostgreSQL spaces its JSON; write it again without
    mov r13, rax
    mov r14, rdx
    mov rdi, [req_arena]
    mov rsi, rax
    call json_parse
    test rax, rax
    js .bad
    mov r15, rax

    mov rax, [st_mfa_passkeys_rp_id + 8]
    add rax, [user + USER.name_len]
    imul rax, rax, 6
    lea rdi, [rax + r14 + 1024]
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBL `{"challenge":"`
    lea rsi, [challenge]
    mov edx, CHALLENGE_LEN
    call sb_put
    SBL `","rp":{"name":"Zipline","id":"`
    mov rsi, [st_mfa_passkeys_rp_id]
    mov rdx, [st_mfa_passkeys_rp_id + 8]
    call json_escape
    SBL `"},"user":{"id":"`
    mov rdi, [user + USER.id_len]
    add rdi, rdi
    add rdi, 8
    call ralloc
    mov r12, rax
    mov rdi, rax
    mov rsi, [user + USER.id]
    mov rdx, [user + USER.id_len]
    mov ecx, B64_URL | B64_NOPAD
    call b64_encode
    mov rdi, rbx
    mov rsi, r12
    mov rdx, rax
    call sb_put
    SBL `","name":"`
    mov rsi, [user + USER.name]
    mov rdx, [user + USER.name_len]
    call json_escape
    ; upstream also offers ML-DSA-44 (-48), which is not verified here
    SBL `","displayName":""},"pubKeyCredParams":[{"alg":-35,"type":"public-key"},{"alg":-8,"type":"public-key"},{"alg":-7,"type":"public-key"},{"alg":-257,"type":"public-key"}],"timeout":60000,"attestation":"none","excludeCredentials":`
    mov rsi, r15
    call json_write
    SBL `,"authenticatorSelection":{"userVerification":"preferred","residentKey":"preferred","requireResidentKey":false},"extensions":{"credProps":true},"hints":[]}`
    cmp qword [rbx + SB.overflow], 0
    jne .bad
    mov rax, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    jmp .out
.bad:
    xor eax, eax
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; GET /api/user/mfa/passkey/options
FUNC api_passkey_options
    sub rsp, 8
    call passkey_allowed
    test eax, eax
    jz .out
    RATE 21, 1, 1, 1, .out
    call registration_options
    test rax, rax
    jz .failed
    mov rsi, rax
    mov edi, 200
    call reply_json
.out:
    add rsp, 8
    ret
.failed:
    add rsp, 8
    jmp api_internal

; passkey_register(response node, name, name_len) -> 0 done | an API error code
; | -1 after a failure
; Checks the browser's credential against the signed-in user's challenge.
FUNC passkey_register
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, WA_size + 72
%define ST WA_size                  ; after it: the challenge
    mov r12, rdi                    ; response
    mov r13, rsi                    ; name
    mov r14, rdx
    mov rdi, rsp
    mov ecx, WA_size / 8
    xor eax, eax
    rep stosq

    mov rdi, [reg_table]
    mov rsi, [user + USER.id]
    mov rdx, [user + USER.id_len]
    lea rcx, [rsp + ST]
    call cache_take
    test eax, eax
    jz .timed_out

    mov rax, [req_arena]
    mov [rsp + WA.arena], rax
    mov [rsp + WA.response], r12
    lea rax, [rsp + ST]
    mov [rsp + WA.challenge], rax
    mov qword [rsp + WA.challenge + 8], CHALLENGE_LEN
    mov rax, [st_mfa_passkeys_rp_id]
    mov [rsp + WA.rpid], rax
    mov rax, [st_mfa_passkeys_rp_id + 8]
    mov [rsp + WA.rpid + 8], rax
    mov rax, [st_mfa_passkeys_origin]
    mov [rsp + WA.origin], rax
    mov rax, [st_mfa_passkeys_origin + 8]
    mov [rsp + WA.origin + 8], rax
    mov rdi, rsp
    call wa_register
    cmp rax, WA_REFUSED
    je .refused
    test rax, rax
    jnz .error

    ; the key in standard base64, and the user handle that was offered
    mov rdi, [rsp + WA.pubkey + 8]
    add rdi, rdi
    add rdi, 16
    call ralloc
    mov r15, rax
    mov rdi, rax
    mov rsi, [rsp + WA.pubkey]
    mov rdx, [rsp + WA.pubkey + 8]
    xor ecx, ecx
    call b64_encode
    DBP 5, r15, rax
    mov rdi, [user + USER.id_len]
    add rdi, rdi
    add rdi, 8
    call ralloc
    mov r15, rax
    mov rdi, rax
    mov rsi, [user + USER.id]
    mov rdx, [user + USER.id_len]
    mov ecx, B64_URL | B64_NOPAD
    call b64_encode
    DBP 3, r15, rax

    lea rdi, [number]
    mov rsi, [rsp + WA.new_counter]
    call fmt_u64
    lea rcx, [number]
    sub rax, rcx
    DBP 6, rcx, rax

    xor r15d, r15d                  ; the transports, as the browser named them
    xor ebx, ebx
    mov rax, [rsp + WA.transports]
    test rax, rax
    jz .transports
    cmp qword [rax + JSON.type], J_ARRAY
    jne .transports
    mov rbx, [rax + JSON.child]
.strings:                           ; only an array of strings reads back
    test rbx, rbx
    jz .write
    cmp qword [rbx + JSON.type], J_STRING
    jne .transports
    mov rbx, [rbx + JSON.next]
    jmp .strings
.write:
    mov edi, 4096
    call sb_new
    mov rbx, rax
    mov rdi, rax
    mov rsi, [rsp + WA.transports]
    call json_write
    cmp qword [rbx + SB.overflow], 0
    jne .transports
    mov r15, [rbx + SB.ptr]
    mov rbx, [rbx + SB.len]
.transports:
    DBP 7, r15, rbx

    lea rdi, [new_id]
    call make_cuid
    lea rax, [new_id]
    DBP 0, rax, 24
    DBP 1, [user + USER.id], [user + USER.id_len]
    DBP 2, r13, r14
    DBP 4, [rsp + WA.id], [rsp + WA.id + 8]
    lea rax, [s_single]
    mov ecx, s_single_len
    cmp qword [rsp + WA.multi], 0
    je .device
    lea rax, [s_multi]
    mov ecx, s_multi_len
.device:
    DBP 8, rax, rcx
    mov rax, [rsp + WA.backed]
    add al, '0'
    mov [number + 31], al
    lea rax, [number + 31]
    DBP 9, rax, 1
    DBCALL db_exec, sql_passkey_new, 10
    test rax, rax
    jnz .failed
    NOTE log_passkey, msg_created
    xor eax, eax
    jmp .out
.timed_out:
    mov eax, 1048
    jmp .out
.refused:
    mov eax, 1050
    jmp .out
.error:
    NOTE log_passkey, msg_reg_error
    mov eax, 1049
    jmp .out
.failed:
    mov rax, -1
.out:
    add rsp, WA_size + 72
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
%undef ST

; finish(code): the reply for what passkey_register and friends return
finish:
    test rax, rax
    jz reply_user
    js api_internal
    mov rdi, rax
    jmp api_error

; POST /api/user/mfa/passkey {response, name}
FUNC api_passkey_post
    push rbx
    push r12
    push r13
    call read_json
    test rax, rax
    jz .out
    mov rbx, rax
    mov rdi, rax
    lea rsi, [k_name]
    mov edx, k_name_len
    call json_trimmed
    cmp rax, 0
    je .schema
    cmp rax, -1
    je .schema
    mov r12, rax
    mov r13, rdx
    mov rdi, rbx
    lea rsi, [k_response]
    mov edx, k_response_len
    call json_get
    test rax, rax
    jz .schema
    mov rbx, rax
    call passkey_allowed
    test eax, eax
    jz .out
    RATE 22, 1, 1, 1, .out
    mov rdi, rbx
    mov rsi, r12
    mov rdx, r13
    call passkey_register
    call finish
    jmp .out
.schema:
    mov edi, 1000
    call api_error
.out:
    pop r13
    pop r12
    pop rbx
    ret

; passkey_remove(id, len) -> 0 | 1070 | -1: one of the signed-in user's
FUNC passkey_remove
    sub rsp, 8
    DBP 1, rdi, rsi
    DBP 0, [user + USER.id], [user + USER.id_len]
    DBCALL db_exec, sql_passkey_drop, 2
    test rax, rax
    jnz .failed
    mov eax, 1070
    cmp qword [db_q + PGQ.nrows], 0
    je .out
    NOTE log_passkey, msg_deleted
    xor eax, eax
.out:
    add rsp, 8
    ret
.failed:
    mov rax, -1
    add rsp, 8
    ret

; DELETE /api/user/mfa/passkey {id}
FUNC api_passkey_delete
    push rbx
    push r12
    push r13
    call read_json
    test rax, rax
    jz .out
    mov rdi, rax
    lea rsi, [k_id]
    mov edx, k_id_len
    call json_string
    cmp rax, -1
    je .schema
    test rax, rax
    jz .schema
    mov r12, rax
    mov r13, rdx
    call passkey_allowed
    test eax, eax
    jz .out
    mov rdi, r12
    mov rsi, r13
    call passkey_remove
    call finish
    jmp .out
.schema:
    mov edi, 1000
    call api_error
.out:
    pop r13
    pop r12
    pop rbx
    ret

; ------------------------------------------------------------- signing in ----

; challenge_cookie() -> rax = the decoded webauthn-challenge-id | 0, rdx
challenge_cookie:
    push rbx
    push r12
    push r13
    lea rdi, [cookie_challenge]
    mov esi, cookie_challenge_len
    call get_cookie
    test rax, rax
    jz .none
    test rdx, rdx
    jz .none
    cmp rdx, 512
    ja .none
    mov rbx, rax
    mov r12, rdx
    mov rdi, rdx
    call ralloc
    mov r13, rax
    mov rdi, rax
    mov rsi, rbx
    mov rdx, r12
    xor ecx, ecx
    call pct_decode
    test rax, rax
    jle .none
    mov rdx, rax
    mov rax, r13
    jmp .out
.none:
    xor eax, eax
    xor edx, edx
.out:
    pop r13
    pop r12
    pop rbx
    ret

; set_challenge_cookie(id, len): two minutes, as upstream sets it
set_challenge_cookie:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    lea rdi, [rsi + rsi * 2 + 256]
    call sb_new
    mov r13, rax
    mov rdi, rax
    SBL "webauthn-challenge-id="
    mov rsi, rbx
    mov rdx, r12
    call pct_encode
    SBL "; Expires="
    call time_now_ms
    xor edx, edx
    mov ecx, 1000
    div rcx
    lea rsi, [rax + 120]
    mov rdi, r13
    call time_fmt_http
    SBL "; HttpOnly"
    cmp qword [st_return_https], 0
    je .insecure
    SBL "; Secure"
.insecure:
    SBL "; SameSite=Lax"
    lea rdi, [h_set_cookie]
    mov esi, h_set_cookie_len
    mov rdx, [r13 + SB.ptr]
    mov rcx, [r13 + SB.len]
    call res_header
    pop r13
    pop r12
    pop rbx
    ret

; authentication_options() -> rax = {"id":..,"options":..} | 0, rdx = length
; The challenge the browser's cookie names while it runs, or a new one with its
; cookie.
FUNC authentication_options
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 96                     ; a new id
    call challenge_cookie
    test rax, rax
    jz .new
    mov r12, rax
    mov r13, rdx
    mov rdi, [auth_table]
    mov rsi, rax
    lea rcx, [challenge]
    call cache_get
    test eax, eax
    jnz .write
.new:
    call new_challenge
    test rax, rax
    jnz .bad
    mov rdi, rsp
    call token_create
    test rax, rax
    js .bad
    mov r12, rsp
    mov r13, rax
    mov rdi, r12
    mov rsi, r13
    call set_challenge_cookie
    mov rdi, [auth_table]
    mov rsi, r12
    mov rdx, r13
    lea rcx, [challenge]
    call cache_put
.write:
    mov rax, [st_mfa_passkeys_rp_id + 8]
    add rax, r13
    imul rax, rax, 6
    lea rdi, [rax + 256]
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBL `{"id":"`
    mov rsi, r12
    mov rdx, r13
    call json_escape
    SBL `","options":{"rpId":"`
    mov rsi, [st_mfa_passkeys_rp_id]
    mov rdx, [st_mfa_passkeys_rp_id + 8]
    call json_escape
    SBL `","challenge":"`
    lea rsi, [challenge]
    mov edx, CHALLENGE_LEN
    call sb_put
    SBL `","timeout":60000,"userVerification":"preferred"}}`
    mov rax, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    jmp .out
.bad:
    xor eax, eax
.out:
    add rsp, 96
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; GET /api/auth/webauthn/options
FUNC api_webauthn_options
    sub rsp, 8
    call passkeys_configured
    test eax, eax
    jz .out
    RATE 23, 20, 1, 0, .out
    call authentication_options
    test rax, rax
    jz .failed
    mov rsi, rax
    mov edi, 200
    call reply_json
.out:
    add rsp, 8
    ret
.failed:
    add rsp, 8
    jmp api_internal

struc SIGNIN
    .wa       resb WA_size
    .value    resb 48             ; the challenge
    .row      resq 1
    .user_id  resq 2
    .passkey  resq 2
    .cookie   resq 2
    .pad      resq 2
endstruc

; passkey_used() -> 0 | -errno: after passkey_signin, once the user has been read
passkey_used:
    sub rsp, 8
    lea rdi, [number]
    mov rsi, [used_counter]
    call fmt_u64
    lea rcx, [number]
    sub rax, rcx
    DBP 0, rcx, rax
    lea rax, [used_id]
    DBP 1, rax, [used_len]
    DBCALL db_exec, sql_passkey_used, 2
    add rsp, 8
    ret

; passkey_signin(response node) -> 0 signed in | an API error code | -1
; client_valid must have run. On success the session cookie is set and
; `user`.id names who signed in.
FUNC passkey_signin
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, SIGNIN_size
    mov r12, rdi                    ; response
    mov rdi, rsp
    mov ecx, SIGNIN_size / 8
    xor eax, eax
    rep stosq

    call challenge_cookie
    test rax, rax
    jz .no_cookie
    mov [rsp + SIGNIN.cookie], rax
    mov [rsp + SIGNIN.cookie + 8], rdx
    ; JavaScript's !response
    test r12, r12
    jz .no_payload
    mov rax, [r12 + JSON.type]
    cmp rax, J_NULL
    je .no_payload
    cmp rax, J_FALSE
    je .no_payload
    cmp rax, J_STRING
    jne .payload
    cmp qword [r12 + JSON.len], 0
    je .no_payload
.payload:
    mov rdi, [auth_table]
    mov rsi, [rsp + SIGNIN.cookie]
    mov rdx, [rsp + SIGNIN.cookie + 8]
    lea rcx, [rsp + SIGNIN.value]
    call cache_get
    test eax, eax
    jz .timed_out

    mov rdi, r12
    lea rsi, [k_id]
    mov edx, k_id_len
    call json_string
    cmp rax, -1
    je .unknown
    test rax, rax
    jz .unknown
    DBP 0, rax, rdx
    DBCALL db_exec, sql_passkey_by_cred, 1
    test rax, rax
    jnz .failed
    mov rbx, [db_q + PGQ.first]
    test rbx, rbx
    jz .unknown
    ; a registration that does not read has nothing to check against
    mov rax, [rbx + ROW_CELLS + 3 * CELL_SIZE]
    test rax, rax
    jz .legacy
    cmp byte [rax], '1'
    jne .legacy
    mov [rsp + SIGNIN.row], rbx
    mov rax, [rbx + ROW_CELLS]
    mov [rsp + SIGNIN.passkey], rax
    mov rax, [rbx + ROW_CELLS + 8]
    mov [rsp + SIGNIN.passkey + 8], rax
    mov rax, [rbx + ROW_CELLS + CELL_SIZE]
    mov [rsp + SIGNIN.user_id], rax
    mov rax, [rbx + ROW_CELLS + CELL_SIZE + 8]
    mov [rsp + SIGNIN.user_id + 8], rax

    ; once a challenge is checked against, it is spent
    mov rdi, [auth_table]
    mov rsi, [rsp + SIGNIN.cookie]
    mov rdx, [rsp + SIGNIN.cookie + 8]
    lea rcx, [rsp + SIGNIN.value]
    call cache_take
    test eax, eax
    jz .timed_out

    ; the stored key and counter
    mov rbx, [rsp + SIGNIN.row]
    mov r13, [rbx + ROW_CELLS + 4 * CELL_SIZE]
    mov r14, [rbx + ROW_CELLS + 4 * CELL_SIZE + 8]
    lea rdi, [r14 + 8]
    call ralloc
    mov r15, rax
    mov rdi, rax
    mov rsi, r13
    mov rdx, r14
    call b64_decode
    test rax, rax
    js .error
    mov [rsp + SIGNIN.wa + WA.key], r15
    mov [rsp + SIGNIN.wa + WA.key + 8], rax
    mov rbx, [rsp + SIGNIN.row]
    mov rsi, [rbx + ROW_CELLS + 5 * CELL_SIZE]
    mov rcx, [rbx + ROW_CELLS + 5 * CELL_SIZE + 8]
    xor eax, eax
.counter:
    test rcx, rcx
    jz .counted
    movzx edx, byte [rsi]
    sub edx, '0'
    imul rax, rax, 10
    add rax, rdx
    inc rsi
    dec rcx
    jmp .counter
.counted:
    mov [rsp + SIGNIN.wa + WA.counter], rax

    mov rax, [req_arena]
    mov [rsp + SIGNIN.wa + WA.arena], rax
    mov [rsp + SIGNIN.wa + WA.response], r12
    lea rax, [rsp + SIGNIN.value]
    mov [rsp + SIGNIN.wa + WA.challenge], rax
    mov qword [rsp + SIGNIN.wa + WA.challenge + 8], CHALLENGE_LEN
    mov rax, [st_mfa_passkeys_rp_id]
    mov [rsp + SIGNIN.wa + WA.rpid], rax
    mov rax, [st_mfa_passkeys_rp_id + 8]
    mov [rsp + SIGNIN.wa + WA.rpid + 8], rax
    mov rax, [st_mfa_passkeys_origin]
    mov [rsp + SIGNIN.wa + WA.origin], rax
    mov rax, [st_mfa_passkeys_origin + 8]
    mov [rsp + SIGNIN.wa + WA.origin + 8], rax
    lea rdi, [rsp + SIGNIN.wa]
    call wa_authenticate
    cmp rax, WA_REFUSED
    je .refused
    test rax, rax
    jnz .error

    mov rax, [rsp + SIGNIN.user_id]
    mov [user + USER.id], rax
    mov rax, [rsp + SIGNIN.user_id + 8]
    mov [user + USER.id_len], rax
    mov rax, [rsp + SIGNIN.wa + WA.new_counter]
    mov [used_counter], rax
    mov rdi, [rsp + SIGNIN.passkey + 8]
    mov rsi, [rsp + SIGNIN.passkey]
    cmp rdi, 64
    ja .failed
    mov [used_len], rdi
    lea rdi, [used_id]
    mov rdx, [used_len]
    call mem_copy
    xor eax, eax
    jmp .out
.no_cookie:
    mov eax, 1046
    jmp .out
.no_payload:
    mov eax, 1047
    jmp .out
.timed_out:
    mov eax, 1048
    jmp .out
.legacy:
    mov eax, 1060
    jmp .out
.error:
    xor edi, edi
    lea rsi, [log_webauthn]
    mov edx, log_webauthn_len
    call log_begin
    lea rdi, [msg_auth_error]
    mov esi, msg_auth_error_len
    call log_msg
    call log_end
    mov eax, 1051
    jmp .out
.refused:
.unknown:
    xor edi, edi
    lea rsi, [log_webauthn]
    mov edx, log_webauthn_len
    call log_begin
    lea rdi, [msg_invalid]
    mov esi, msg_invalid_len
    call log_msg
    call log_end
    mov eax, 1052
    jmp .out
.failed:
    mov rax, -1
.out:
    add rsp, SIGNIN_size
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; POST /api/auth/webauthn {response}
FUNC api_webauthn_post
    push rbx
    push r12
    push r13
    call client_valid
    test eax, eax
    jz .schema
    call read_json
    test rax, rax
    jz .out
    mov rdi, rax
    lea rsi, [k_response]
    mov edx, k_response_len
    call json_get
    test rax, rax
    jz .schema
    mov rbx, rax
    call passkeys_configured
    test eax, eax
    jz .out
    RATE 24, 10, 1, 0, .out
    mov rdi, rbx
    call passkey_signin
    test rax, rax
    js .failed
    jnz .refused
    ; the user as it was before this session, as upstream returns it
    mov rdi, [user + USER.id]
    mov rsi, [user + USER.id_len]
    call user_json
    test rax, rax
    jz .failed
    mov r12, rax
    mov r13, rdx
    mov rdi, [user + USER.id]
    mov rsi, [user + USER.id_len]
    call session_start
    test rax, rax
    jnz .failed
    call passkey_used
    test rax, rax
    jnz .failed
    lea rdi, [r13 + 32]
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBL `{"user":`
    SBM r12, r13
    SBL `}`
    mov rsi, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    mov edi, 200
    call reply_json_db
    jmp .out
.refused:
    mov rdi, rax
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
