; PATCH /api/user: username and password (src/server/routes/api/user/index.ts).
; avatar, quick links and view settings. Discord layouts in the view settings are
; not implemented yet: only null.

%include "macros.inc"
%include "structs.inc"
%include "db.inc"
%include "app.inc"

extern auth_require, user, user_json, api_error, api_internal, reply_json
extern read_json, json_get, json_string, json_trimmed, json_escape, sb_new, sb_put
extern password_hash, password_verify
extern db_exec, db_script, db_q, db_params
extern log_begin, log_msg, log_kv, log_end
extern body_left, body_override, json_write

section .rodata
LSTR log_name, "api"
LSTR msg_updated, "user updated their profile"
LSTR k_user, "user"
LSTR k_username, "username"
LSTR k_password, "password"
LSTR k_current, "currentPassword"
LSTR k_avatar, "avatar"
LSTR k_links, "quickLinks"
LSTR k_view, "view"

SQL sql_taken, `SELECT 1 FROM "User" WHERE "username" = $1 LIMIT 1`
SQL sql_password, `SELECT "password" FROM "User" WHERE "id" = $1`
SQL sql_update, `UPDATE "User" SET "username" = COALESCE($2, "username"), `, \
    `"password" = COALESCE($3, "password"), "updatedAt" = now() WHERE "id" = $1`
SQL sql_drop_others, `DELETE FROM "UserSession" WHERE "userId" = $1 AND "id" <> $2`
; $1 is the whole body from here on
%define B(k) `($1::jsonb->'`, k, `')`
%define BOOL_OK(k) `COALESCE(jsonb_typeof($1::jsonb->'view'->'`, k, `') = 'boolean', true)`
%define TEXT_OK(k) `COALESCE(jsonb_typeof($1::jsonb->'view'->'`, k, `') IN ('string', 'null'), true)`
%define LINKS `(CASE WHEN jsonb_typeof($1::jsonb->'quickLinks') = 'array' `, \
    `THEN $1::jsonb->'quickLinks' ELSE '[]'::jsonb END)`
SQL sql_valid, `SELECT CASE WHEN NOT (`, \
    `COALESCE(jsonb_typeof(`, B("avatar"), `) IN ('string', 'null'), true) `, \
    `AND COALESCE(jsonb_typeof(`, B("quickLinks"), `) = 'array', true) `, \
    `AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(`, LINKS, `) e WHERE jsonb_typeof(e) <> 'string' `, \
    `OR e #>> '{}' NOT IN ('uploadFile','uploadText','files','folders','urls','metrics','settings',`, \
    `'administrator','users','invites','serverActions','serverSettings')) `, \
    `AND (SELECT count(*) = count(DISTINCT e) FROM jsonb_array_elements(`, LINKS, `) e) `, \
    `AND COALESCE(jsonb_typeof(`, B("view"), `) = 'object', true) `, \
    `AND `, BOOL_OK("enabled"), ` AND `, BOOL_OK("disableTextFiles"), ` AND `, BOOL_OK("embed"), \
    ` AND `, BOOL_OK("embedMediaOnly"), ` AND `, BOOL_OK("showMimetype"), ` AND `, BOOL_OK("showTags"), \
    ` AND `, BOOL_OK("showFolder"), ` AND `, TEXT_OK("content"), ` AND `, TEXT_OK("embedTitle"), \
    ` AND `, TEXT_OK("embedDescription"), ` AND `, TEXT_OK("embedColor"), ` AND `, TEXT_OK("embedSiteName"), \
    ` AND COALESCE($1::jsonb->'view'->>'align' IN ('left', 'center', 'right'), NOT COALESCE(`, \
    `$1::jsonb->'view' ? 'align', false))) THEN 1 `, \
    `WHEN COALESCE(jsonb_typeof($1::jsonb->'view'->'discordComponentEmbed') <> 'null', false) THEN 2 `, \
    `ELSE 0 END`

%define NEW_VIEW `($2::jsonb->'view')`
%define MERGED `(`, VIEW_OF_U, ` || `, NEW_VIEW, `)`
; an embed layout turns the classic embed off
%define EMBED `(NOT COALESCE(`, MERGED, `->'discordComponentEmbed'->>'enabled' = 'true', false) `, \
    `AND COALESCE(`, MERGED, `->>'embed' = 'true', false))`
SQL sql_profile, `UPDATE "User" u SET `, \
    `"avatar" = CASE WHEN $2::jsonb ? 'avatar' THEN NULLIF($2::jsonb->>'avatar', '') ELSE u."avatar" END, `, \
    `"quickLinks" = COALESCE($2::jsonb->'quickLinks', u."quickLinks"), `, \
    `"view" = CASE WHEN NOT $2::jsonb ? 'view' THEN u."view" ELSE `, VIEW_OF_U, \
    ` || COALESCE((SELECT jsonb_object_agg(key, CASE `, \
    `WHEN key IN ('content','embedTitle','embedDescription','embedColor','embedSiteName') `, \
    `THEN to_jsonb(NULLIF(value #>> '{}', '')) `, \
    `WHEN key = 'embedMediaOnly' THEN to_jsonb(NOT `, EMBED, ` AND value = 'true'::jsonb) `, \
    `ELSE value END) FROM jsonb_each(`, NEW_VIEW, `) WHERE key IN `, \
    `('enabled','disableTextFiles','align','showMimetype','showTags','showFolder','content',`, \
    `'embedMediaOnly','embedTitle','embedDescription','embedColor','embedSiteName',`, \
    `'discordComponentEmbed')), '{}') || CASE WHEN `, NEW_VIEW, ` ? 'embed' OR `, NEW_VIEW, \
    ` ? 'discordComponentEmbed' THEN jsonb_build_object('embed', `, EMBED, `) ELSE '{}' END END, `, \
    `"updatedAt" = now() WHERE u."id" = $1`
SQL sql_begin, `BEGIN`
SQL sql_commit, `COMMIT`
SQL sql_rollback, `ROLLBACK`

struc PF
    .name     resq 2          ; pointer 0: unchanged
    .password resq 2
    .current  resq 2
    .hash     resb 128
    .json     resq 2          ; the body, when it changes the profile
    .extra    resq 1
    .pad      resq 1
endstruc

section .text

; PRESENT key: note that the profile changes
%macro PRESENT 1
    mov rdi, rbx
    lea rsi, [%1]
    mov edx, %1_len
    call json_get
    test rax, rax
    setnz al
    movzx eax, al
    or [rsp + PF.extra], rax
%endmacro

; OPTIONAL key, slot: a string that is not empty once trimmed
%macro OPTIONAL 2
    mov rdi, rbx
    lea rsi, [%1]
    mov edx, %1_len
    call json_trimmed
    cmp rax, -1
    je .schema
    mov [rsp + %2], rax
    mov [rsp + %2 + 8], rdx
%endmacro

FUNC api_user_patch
    push rbx
    push r12
    push r13
    sub rsp, PF_size
    mov rdi, rsp
    mov ecx, PF_size / 8
    xor eax, eax
    rep stosq
    call auth_require
    test eax, eax
    jz .out
    mov r12, [body_left]
    cmp qword [body_override], 0
    je .length
    mov r12, [body_override + 8]
.length:
    call read_json
    test rax, rax
    jz .out
    mov rbx, rax
    OPTIONAL k_username, PF.name
    OPTIONAL k_password, PF.password
    mov rdi, rbx
    lea rsi, [k_current]
    mov edx, k_current_len
    call json_string
    cmp rax, -1
    je .schema
    mov [rsp + PF.current], rax
    mov [rsp + PF.current + 8], rdx
    PRESENT k_avatar
    PRESENT k_links
    PRESENT k_view
    cmp qword [rsp + PF.extra], 0
    je .checked
    lea rdi, [r12 + r12 * 2]
    lea rdi, [rdi + rdi + 64]       ; every byte might be escaped
    call sb_new
    mov r13, rax
    mov rdi, rax
    mov rsi, rbx
    call json_write
    cmp qword [r13 + SB.overflow], 0
    jne .schema
    mov rax, [r13 + SB.ptr]
    mov [rsp + PF.json], rax
    mov rax, [r13 + SB.len]
    mov [rsp + PF.json + 8], rax
    DBP 0, [rsp + PF.json], [rsp + PF.json + 8]
    DBCALL db_exec, sql_valid, 1
    test rax, rax
    jnz .internal
    mov rax, [db_q + PGQ.first]
    mov rax, [rax + ROW_CELLS]
    cmp byte [rax], '1'
    je .schema
    cmp byte [rax], '2'
    je .unsupported
.checked:
    RATE 8, 1, 1, 1, .out

    cmp qword [rsp + PF.name], 0
    je .password
    DBP 0, [rsp + PF.name], [rsp + PF.name + 8]
    DBCALL db_exec, sql_taken, 1
    test rax, rax
    jnz .internal
    cmp qword [db_q + PGQ.nrows], 0
    jne .taken

.password:
    cmp qword [rsp + PF.password], 0
    je .update
    DBP 0, [user + USER.id], [user + USER.id_len]
    DBCALL db_exec, sql_password, 1
    test rax, rax
    jnz .internal
    mov r12, [db_q + PGQ.first]
    test r12, r12
    jz .no_password
    cmp qword [r12 + ROW_CELLS], 0
    je .hash                        ; an account without one (OAuth)
    cmp qword [rsp + PF.current], 0
    je .required
    cmp qword [rsp + PF.current + 8], 0
    je .required
    mov rdi, [rsp + PF.current]
    mov rsi, [rsp + PF.current + 8]
    mov rdx, [r12 + ROW_CELLS]
    mov rcx, [r12 + ROW_CELLS + 8]
    call password_verify
    cmp rax, 0
    jl .internal
    je .wrong
.hash:
    mov rdi, [rsp + PF.password]
    mov rsi, [rsp + PF.password + 8]
    lea rdx, [rsp + PF.hash]
    call password_hash
    test rax, rax
    js .internal
    mov [rsp + PF.password + 8], rax
    lea rax, [rsp + PF.hash]
    mov [rsp + PF.password], rax

.update:
    mov rax, [rsp + PF.name]
    or rax, [rsp + PF.password]
    or rax, [rsp + PF.extra]
    jz .reply
    lea rdi, [sql_begin]
    mov esi, sql_begin_len
    call db_script
    test rax, rax
    jnz .internal
    ; a new password signs every other session out
    cmp qword [rsp + PF.password], 0
    je .store
    DBP 0, [user + USER.id], [user + USER.id_len]
    DBPS 1, ""                      ; a token has no session: all of them go
    cmp qword [user + USER.session], 0
    je .drop
    DBP 1, [user + USER.session], [user + USER.session_len]
.drop:
    DBCALL db_exec, sql_drop_others, 2
    test rax, rax
    jnz .undo
.store:
    DBP 0, [user + USER.id], [user + USER.id_len]
    DBP 1, [rsp + PF.name], [rsp + PF.name + 8]
    DBP 2, [rsp + PF.password], [rsp + PF.password + 8]
    DBCALL db_exec, sql_update, 3
    test rax, rax
    jnz .undo
    cmp qword [rsp + PF.extra], 0
    je .stored
    DBP 0, [user + USER.id], [user + USER.id_len]
    DBP 1, [rsp + PF.json], [rsp + PF.json + 8]
    DBCALL db_exec, sql_profile, 2
    test rax, rax
    jnz .undo
.stored:
    lea rdi, [sql_commit]
    mov esi, sql_commit_len
    call db_script
    test rax, rax
    jnz .internal
    xor edi, edi
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    lea rdi, [msg_updated]
    mov esi, msg_updated_len
    call log_msg
    lea rdi, [k_user]
    mov esi, k_user_len
    mov rdx, [user + USER.name]
    mov rcx, [user + USER.name_len]
    call log_kv
    call log_end

.reply:
    mov rdi, [user + USER.id]
    mov rsi, [user + USER.id_len]
    call user_json
    test rax, rax
    jz .internal
    mov r12, rax
    mov r13, rdx
    lea rdi, [rdx + 64]
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBL `{"user":`
    SBM r12, r13
    SBL "}"
    mov edi, 200
    mov rsi, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    call reply_json
    jmp .out

.undo:
    lea rdi, [sql_rollback]
    mov esi, sql_rollback_len
    call db_script
    jmp .internal
.taken:
    mov edi, 1038
    jmp .error
.required:
    mov edi, 1067
    jmp .error
.wrong:
    mov edi, 1066
    jmp .error
.no_password:
    mov edi, 1068
    jmp .error
.unsupported:
    mov edi, 9002
    jmp .error
.schema:
    mov edi, 1000
.error:
    call api_error
    jmp .out
.internal:
    call api_internal
.out:
    add rsp, PF_size
    pop r13
    pop r12
    pop rbx
    ret
