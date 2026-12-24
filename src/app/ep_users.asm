; Users, invites and registration (src/server/routes/api/users, .../auth).

%include "macros.inc"
%include "structs.inc"
%include "endpoint.inc"
%include "db.inc"
%include "crypto.inc"

extern endpoint_run, user_json, session_start, sb_new, sb_put
extern st_default_avatar, read_file, b64_encode, db_exec, db_params, ralloc

%define QUOTA_OF_U `(SELECT json_build_object('id', q."id", 'createdAt', `, TS_OPEN, `q."createdAt"`, TS_CLOSE, \
    `, 'updatedAt', `, TS_OPEN, `q."updatedAt"`, TS_CLOSE, `, 'filesQuota', q."filesQuota", `, \
    `'maxBytes', q."maxBytes", 'maxFiles', q."maxFiles", 'maxUrls', q."maxUrls", 'userId', q."userId") `, \
    `FROM "UserQuota" q WHERE q."userId" = u."id")`

; the user in row u as upstream summarises one
%define SUMMARY_OF_U `'id', u."id", 'username', u."username", 'createdAt', `, TS_OPEN, `u."createdAt"`, TS_CLOSE, \
    `, 'updatedAt', `, TS_OPEN, `u."updatedAt"`, TS_CLOSE, `, 'role', u."role", 'view', `, VIEW_OF_U, \
    `, 'quota', `, QUOTA_OF_U

%define SUMMARY(id) `SELECT json_build_object(`, SUMMARY_OF_U, `)::text FROM "User" u WHERE u."id" = `, id

; the role of the user in the path, or NULL
%define THEIR_ROLE `(SELECT "role"::text FROM "User" WHERE "id" = `, P, `)`
%define ROLE_WORDS `('USER', 'ADMIN', 'SUPERADMIN')`
%define BAD_ROLE `SELECT 1000 WHERE `, B("role"), ` NOT IN `, ROLE_WORDS

; 4009 when there is no such user, `code` when the caller does not outrank them
%macro TARGET 1
    CHECK `SELECT 4009 WHERE NOT EXISTS (SELECT 1 FROM "User" WHERE "id" = `, P, `)`
    CHECK %1, ` WHERE NOT `, OUTRANKS(THEIR_ROLE)
%endmacro

; ------------------------------------------------------------------ users ---

ENDPOINT api_users_list, A_ADMIN
    QUERY "noincl"
    CHECK `SELECT 1000 WHERE COALESCE(`, Q("noincl"), `, 'false') NOT IN ('true', 'false')`
    REPLY `SELECT COALESCE(json_agg(json_build_object(`, SUMMARY_OF_U, \
        `, 'avatar', u."avatar") ORDER BY u."createdAt"), '[]'::json)::text FROM "User" u `, \
        `WHERE `, OUTRANKS(`u."role"::text`), ` AND (COALESCE(`, Q("noincl"), `, 'false') <> 'true' `, \
        `OR u."id" <> `, ME, `)`
END_ENDPOINT

ENDPOINT api_users_create, A_ADMIN | X_ID | X_HASH | X_TOKEN | RL(1), "user created"
    FIELD "username", T_STR | F_REQ | F_TRIM | F_NONEMPTY
    FIELD "password", T_STR | F_REQ | F_TRIM | F_NONEMPTY
    FIELD "avatar", T_STR
    FIELD "role", T_STR
    CHECK BAD_ROLE
    CHECK `SELECT 1040 WHERE EXISTS (SELECT 1 FROM "User" WHERE "username" = `, B("username"), `)`
    CHECK `SELECT 3008 WHERE NOT `, OUTRANKS({`COALESCE(`, B("role"), `, 'USER')`})
    EXEC `INSERT INTO "User" ("id", "updatedAt", "username", "password", "role", "avatar", "token") VALUES (`, \
        NEW_ID, `, now(), `, B("username"), `, $1::jsonb->>'hash', COALESCE(`, B("role"), `, 'USER')::"Role", `, \
        `NULLIF(`, B("avatar"), `, ''), $1::jsonb->>'token')`
    REPLY SUMMARY(NEW_ID)
    CALL_AFTER default_avatar
END_ENDPOINT

ENDPOINT api_user_one, A_ADMIN
    CHECK `SELECT 4009 WHERE NOT `, OUTRANKS({`COALESCE(`, THEIR_ROLE, `, 'SUPERADMIN')`})
    REPLY SUMMARY(P)
END_ENDPOINT

; the quota a PATCH asks for
%define QUOTA `($1::jsonb->'b'->'quota')`
%define QT(k) `($1::jsonb->'b'->'quota'->>'`, k, `')`
%define QHAS(k) `($1::jsonb->'b'->'quota' ? '`, k, `')`
%define QTYPE(k) `jsonb_typeof($1::jsonb->'b'->'quota'->'`, k, `')`
; bytes(maxBytes) > 0
%define HAS_BYTES `(CASE WHEN `, QT("maxBytes"), ` ~* '^[+-]?[0-9]+([.][0-9]+)? *[kmgtp]?b$' THEN `, \
    QT("maxBytes"), ` !~ '^-' AND `, QT("maxBytes"), ` ~ '^[^a-zA-Z]*[1-9]' ELSE `, \
    QT("maxBytes"), ` ~ '^[[:space:]]*[+]?0*[1-9]' END)`
%define NEW_MAX_FILES `CASE WHEN `, QT("filesType"), ` = 'BY_FILES' THEN (`, QT("maxFiles"), `)::integer END`
%define NEW_MAX_BYTES `CASE WHEN `, QT("filesType"), ` = 'BY_BYTES' AND `, HAS_BYTES, ` THEN `, QT("maxBytes"), ` END`
%define NEW_MAX_URLS `(`, QT("maxUrls"), `)::integer`
%define NEW_QUOTA_TYPE `(CASE WHEN `, QT("filesType"), ` = 'BY_FILES' THEN 'BY_FILES' ELSE 'BY_BYTES' END)::"UserFilesQuota"`

ENDPOINT api_user_edit, A_ADMIN | X_ID | X_HASH, "another user updated"
    FIELD "username", T_STR | F_TRIM | F_NONEMPTY
    FIELD "password", T_STR | F_TRIM | F_NONEMPTY
    FIELD "avatar", T_STR
    FIELD "role", T_STR
    FIELD "quota", T_OBJ
    CHECK BAD_ROLE
    CHECK `SELECT 1000 WHERE `, B("avatar"), ` !~ '^[A-Za-z][A-Za-z0-9+.-]*:'`
    CHECK `SELECT 1000 WHERE (`, QHAS("filesType"), ` AND COALESCE(`, QT("filesType"), \
        `, '') NOT IN ('BY_BYTES', 'BY_FILES', 'NONE')) OR `, QTYPE("maxFiles"), ` NOT IN ('number', 'null') OR `, \
        QTYPE("maxUrls"), ` NOT IN ('number', 'null') OR `, QTYPE("maxBytes"), ` NOT IN ('string', 'null') OR `, \
        QT("maxBytes"), ` = '' OR (`, QTYPE("maxFiles"), ` = 'number' AND (`, QT("maxFiles"), `)::numeric < 1) `, \
        `OR (`, QTYPE("maxUrls"), ` = 'number' AND (`, QT("maxUrls"), `)::numeric < 1)`
    CHECK `SELECT 4009 WHERE NOT EXISTS (SELECT 1 FROM "User" WHERE "id" = `, P, `)`
    CHECK `SELECT 3019 WHERE NOT `, OUTRANKS(THEIR_ROLE)
    CHECK `SELECT 3007 WHERE `, HAS("role"), ` AND NOT `, OUTRANKS(B("role"))
    CHECK `SELECT CASE WHEN `, QT("filesType"), ` = 'BY_BYTES' AND NOT `, QHAS("maxBytes"), ` THEN 1056 `, \
        `WHEN `, QT("filesType"), ` = 'BY_FILES' AND NOT `, QHAS("maxFiles"), ` THEN 1057 END`
    ; the type and its limits change together; the URL limit every time
    EXEC `INSERT INTO "UserQuota" AS old ("id", "updatedAt", "userId", "filesQuota", "maxFiles", "maxBytes", "maxUrls") `, \
        `SELECT `, NEW_ID, `, now(), `, P, `, `, NEW_QUOTA_TYPE, `, `, NEW_MAX_FILES, `, `, NEW_MAX_BYTES, `, `, \
        NEW_MAX_URLS, ` WHERE `, QUOTA, ` IS NOT NULL ON CONFLICT ("userId") DO UPDATE SET `, \
        `"filesQuota" = CASE WHEN `, QHAS("filesType"), ` THEN EXCLUDED."filesQuota" ELSE old."filesQuota" END, `, \
        `"maxFiles" = CASE WHEN `, QHAS("filesType"), ` THEN EXCLUDED."maxFiles" ELSE old."maxFiles" END, `, \
        `"maxBytes" = CASE WHEN `, QHAS("filesType"), ` THEN EXCLUDED."maxBytes" ELSE old."maxBytes" END, `, \
        `"maxUrls" = EXCLUDED."maxUrls", "updatedAt" = now()`
    EXEC `UPDATE "User" SET "username" = COALESCE(`, B("username"), `, "username"), `, \
        `"password" = COALESCE($1::jsonb->>'hash', "password"), "role" = COALESCE(`, B("role"), \
        `::"Role", "role"), "avatar" = COALESCE(NULLIF(`, B("avatar"), `, ''), "avatar"), "updatedAt" = now() `, \
        `WHERE "id" = `, P, ` AND (`, HAS("username"), ` OR `, HAS("password"), ` OR `, HAS("role"), \
        ` OR `, HAS("avatar"), `)`
    EXEC `DELETE FROM "UserSession" WHERE "userId" = `, P, ` AND `, HAS("password")
    REPLY SUMMARY(P)
END_ENDPOINT

%define WIPE `COALESCE((`, B("delete"), `)::boolean, false)`

ENDPOINT api_user_remove, A_ADMIN, "another user deleted"
    FIELD "delete", T_BOOL
    CHECK `SELECT 4009 WHERE NOT EXISTS (SELECT 1 FROM "User" WHERE "id" = `, P, `)`
    CHECK `SELECT 3010 WHERE `, P, ` = `, ME
    CHECK `SELECT 3009 WHERE NOT `, OUTRANKS(THEIR_ROLE)
    UNLINK `DELETE FROM "File" WHERE "userId" = `, P, ` AND `, WIPE, ` RETURNING "name"`
    EXEC `DELETE FROM "Url" WHERE "userId" = `, P, ` AND `, WIPE
    EXEC `DELETE FROM "OAuthProvider" WHERE "userId" = `, P
    REPLY SUMMARY(P)
    EXEC `DELETE FROM "User" WHERE "id" = `, P
END_ENDPOINT

ENDPOINT api_user_tags, A_ADMIN
    CHECK `SELECT 9002 WHERE NOT `, OUTRANKS({`COALESCE(`, THEIR_ROLE, `, 'SUPERADMIN')`})
    REPLY `SELECT COALESCE(json_agg(json_build_object('id', g."id", 'createdAt', `, TS_OPEN, `g."createdAt"`, TS_CLOSE, \
        `, 'updatedAt', `, TS_OPEN, `g."updatedAt"`, TS_CLOSE, `, 'name', g."name", 'color', g."color", `, \
        `'files', COALESCE((SELECT json_agg(json_build_object('id', x."A")) FROM "_FileToTag" x `, \
        `WHERE x."B" = g."id"), '[]'::json)) ORDER BY g."createdAt"), '[]'::json)::text `, \
        `FROM "Tag" g WHERE g."userId" = `, P
END_ENDPOINT

; ---------------------------------------------------------------- invites ---

%define INVITE_OF_I `'id', i."id", 'createdAt', `, TS_OPEN, `i."createdAt"`, TS_CLOSE, \
    `, 'updatedAt', `, TS_OPEN, `i."updatedAt"`, TS_CLOSE, `, 'expiresAt', `, TS_OPEN, `i."expiresAt"`, TS_CLOSE, \
    `, 'code', i."code", 'uses', i."uses", 'maxUses', i."maxUses", 'inviterId', i."inviterId", `, \
    `'inviter', (SELECT json_build_object('username', u."username", 'id', u."id", 'role', u."role") `, \
    `FROM "User" u WHERE u."id" = i."inviterId")`
%define ONE_INVITE `SELECT json_build_object(`, INVITE_OF_I, `)::text FROM "Invite" i WHERE `

ENDPOINT api_invites_create, A_ADMIN | X_ID | X_CODE | X_EXPIRY | RL(1), "invite created"
    FIELD "expiresAt", T_STR | F_REQ
    FIELD "maxUses", T_NUM
    CHECK `SELECT 1000 WHERE (`, B("maxUses"), `)::numeric < 1`
    EXEC `INSERT INTO "Invite" ("id", "updatedAt", "expiresAt", "code", "maxUses", "inviterId") VALUES (`, \
        NEW_ID, `, now(), to_timestamp(($1::jsonb->>'expires')::bigint / 1000.0), $1::jsonb->>'code', `, \
        `(`, B("maxUses"), `)::integer, `, ME, `)`
    REPLY ONE_INVITE, `i."id" = `, NEW_ID
END_ENDPOINT

ENDPOINT api_invites_list, A_ADMIN
    REPLY `SELECT COALESCE(json_agg(json_build_object(`, INVITE_OF_I, `) ORDER BY i."createdAt"), `, \
        `'[]'::json)::text FROM "Invite" i WHERE $1::jsonb IS NOT NULL`
END_ENDPOINT

ENDPOINT api_invite_get, A_ADMIN
    CHECK `SELECT 4005 WHERE NOT EXISTS (SELECT 1 FROM "Invite" WHERE "id" = `, P, ` OR "code" = `, P, `)`
    REPLY ONE_INVITE, `i."id" = `, P, ` OR i."code" = `, P, ` LIMIT 1`
END_ENDPOINT

ENDPOINT api_invite_delete, A_ADMIN, "invite deleted"
    CHECK `SELECT 4004 WHERE NOT EXISTS (SELECT 1 FROM "Invite" WHERE "id" = `, P, `)`
    REPLY ONE_INVITE, `i."id" = `, P
    EXEC `DELETE FROM "Invite" WHERE "id" = `, P
END_ENDPOINT

%define THE_CODE `COALESCE(`, Q("code"), `, '')`
%define USABLE `("expiresAt" IS NULL OR "expiresAt" >= now()) AND (COALESCE("maxUses", 0) = 0 OR "uses" < "maxUses")`

ENDPOINT api_invite_web, A_NONE | RL(10)
    QUERY "code"
    CHECK `SELECT 9002 WHERE `, THE_CODE, ` <> '' AND (`, CFG("invites"), ` = 0 OR NOT EXISTS (`, \
        `SELECT 1 FROM "Invite" WHERE ("id" = `, THE_CODE, ` OR "code" = `, THE_CODE, `) AND `, USABLE, `))`
    REPLY `SELECT json_build_object('invite', (SELECT json_build_object('code', i."code", `, \
        `'maxUses', i."maxUses", 'uses', i."uses", 'inviter', (SELECT json_build_object('username', u."username") `, \
        `FROM "User" u WHERE u."id" = i."inviterId")) FROM "Invite" i WHERE `, THE_CODE, ` <> '' AND `, \
        `(i."id" = `, THE_CODE, ` OR i."code" = `, THE_CODE, `) LIMIT 1))::text`
END_ENDPOINT

; --------------------------------------------------------------- register ---

%define INVITED `(`, B("code"), ` IS NOT NULL)`
%define BY_CODE `("id" = `, B("code"), ` OR "code" = `, B("code"), `) AND ("expiresAt" IS NULL `, \
    `OR "expiresAt" > now()) AND ("maxUses" IS NULL OR "uses" < "maxUses")`

ENDPOINT api_register, A_NONE | X_ID | X_HASH | X_TOKEN | X_CLIENT | RL(5), "user registered"
    FIELD "username", T_STR | F_REQ | F_TRIM | F_NONEMPTY
    FIELD "password", T_STR | F_REQ | F_TRIM | F_NONEMPTY
    FIELD "code", T_STR | F_NONEMPTY
    CHECK `SELECT CASE WHEN `, INVITED, ` AND `, CFG("invites"), ` = 0 THEN 1036 `, \
        `WHEN NOT `, INVITED, ` AND `, CFG("registration"), ` = 0 THEN 1037 END`
    CHECK `SELECT 1039 WHERE EXISTS (SELECT 1 FROM "User" WHERE "username" = `, B("username"), `)`
    CHECK `SELECT 1035 WHERE `, INVITED, ` AND NOT EXISTS (SELECT 1 FROM "Invite" WHERE `, BY_CODE, ` FOR UPDATE)`
    EXEC `UPDATE "Invite" SET "uses" = "uses" + 1, "updatedAt" = now() WHERE `, INVITED, ` AND `, BY_CODE
    EXEC `INSERT INTO "User" ("id", "updatedAt", "username", "password", "role", "token") VALUES (`, \
        NEW_ID, `, now(), `, B("username"), `, $1::jsonb->>'hash', 'USER', $1::jsonb->>'token')`
    REPLY `SELECT '{}'::text WHERE $1::jsonb IS NOT NULL`
    CALL_AFTER registered
END_ENDPOINT

; registered(id, len) -> the reply {"user":...}, with the new session's cookie.
; The user is read before the session starts, as upstream returns it.
registered:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov r13, rdi
    mov r14, rsi
    call user_json
    test rax, rax
    jz .failed
    mov rbx, rax
    mov r12, rdx
    mov rdi, r13
    mov rsi, r14
    call session_start
    test rax, rax
    jnz .failed
    lea rdi, [r12 + 32]
    call sb_new
    mov r13, rax
    mov rdi, rax
    SBL `{"user":`
    SBM rbx, r12
    SBL `}`
    mov rax, [r13 + SB.ptr]
    mov rdx, [r13 + SB.len]
    jmp .out
.failed:
    xor eax, eax
    xor edx, edx
.out:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; default_avatar(id, len): give a new user the configured avatar, if there is
; one and it can be read; the reply stays as the statements made it
%define AVATAR_MAX (2 << 20)
section .rodata
SQL sql_set_avatar, `UPDATE "User" SET "avatar" = $2 WHERE "id" = $1`
section .text
default_avatar:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    cmp qword [st_default_avatar + 8], 0
    je .out
    mov edi, AVATAR_MAX
    call ralloc
    mov rbx, rax
    mov rdi, [st_default_avatar]
    mov rsi, rax
    mov edx, AVATAR_MAX
    call read_file
    test rax, rax
    jle .out
    push rax
    push rax
    lea rdi, [rax * 2 + 8]
    call ralloc
    mov rdi, rax
    mov rsi, rbx
    mov rbx, rax
    pop rdx
    pop rdx
    xor ecx, ecx
    call b64_encode
    push rax
    push rax
    DBP 0, r12, r13
    pop rax
    pop rax
    DBP 1, rbx, rax
    DBCALL db_exec, sql_set_avatar, 2
.out:
    xor eax, eax
    xor edx, edx
    pop r13
    pop r12
    pop rbx
    ret

; --------------------------------------------------------------- activity ---

; days: a whole number from 1 to 90, 14 by default
%define DAYS_TEXT `COALESCE(`, Q("days"), `, '14')`
%define DAYS `(`, DAYS_TEXT, `)::numeric::int`
%define TODAY `date_trunc('day', now() AT TIME ZONE 'UTC')`
%define ON_DAY(t) `(SELECT count(*) FROM `, t, ` x WHERE x."userId" = `, ME, \
    ` AND date_trunc('day', x."createdAt" AT TIME ZONE 'UTC') = day)`

ENDPOINT api_activity, A_USER
    QUERY "days"
    CHECK `SELECT 1000 WHERE CASE WHEN `, DAYS_TEXT, ` !~ '^ *[+]?[0-9]{1,9}([.]0*)? *$' THEN true `, \
        `ELSE (`, DAYS_TEXT, `)::numeric NOT BETWEEN 1 AND 90 END`
    REPLY `WITH d AS (SELECT day, `, ON_DAY(`"File"`), ` AS uploads, `, ON_DAY(`"UserSession"`), ` AS logins `, \
        `FROM generate_series(`, TODAY, ` - make_interval(days => `, DAYS, ` - 1), `, TODAY, \
        `, interval '1 day') AS day) SELECT json_build_object('days', `, DAYS, `, 'series', json_agg(`, \
        `json_build_object('date', to_char(day, 'YYYY-MM-DD"T"00:00:00.000"Z"'), 'uploads', uploads, `, \
        `'logins', logins) ORDER BY day), 'totals', json_build_object('uploads', sum(uploads), `, \
        `'logins', sum(logins)))::text FROM d`
END_ENDPOINT

ENDPOINT api_avatar, A_USER | X_TEXT
    CHECK `SELECT 9002 WHERE NOT EXISTS (SELECT 1 FROM "User" WHERE "id" = `, ME, \
        ` AND COALESCE("avatar", '') <> '')`
    REPLY `SELECT "avatar" FROM "User" WHERE "id" = `, ME
END_ENDPOINT
