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

; The columns upstream returns for a file, without "password" and "url".
%define FILE_FIELDS `'id', f."id", 'createdAt', `, TS_OPEN, `f."createdAt"`, TS_CLOSE, \
    `, 'updatedAt', `, TS_OPEN, `f."updatedAt"`, TS_CLOSE, \
    `, 'deletesAt', `, TS_OPEN, `f."deletesAt"`, TS_CLOSE, \
    `, 'name', f."name", 'originalName', f."originalName", 'size', f."size", 'type', f."type", `, \
    `'views', f."views", 'maxViews', f."maxViews", 'favorite', f."favorite", 'anonymous', f."anonymous", `, \
    `'uploaderName', f."uploaderName", 'uploaderNote', f."uploaderNote", `, \
    `'discordPreviewMode', f."discordPreviewMode", 'discordComponentEmbed', f."discordComponentEmbed", `, \
    `'folderId', f."folderId", `, \
    `'thumbnail', (SELECT json_build_object('path', t."path") FROM "Thumbnail" t WHERE t."fileId" = f."id" LIMIT 1), `, \
    `'tags', COALESCE((SELECT json_agg(json_build_object('id', g."id", 'createdAt', `, TS_OPEN, `g."createdAt"`, TS_CLOSE, \
    `, 'updatedAt', `, TS_OPEN, `g."updatedAt"`, TS_CLOSE, \
    `, 'name', g."name", 'color', g."color")) FROM "_FileToTag" ft JOIN "Tag" g ON g."id" = ft."B" `, \
    `WHERE ft."A" = f."id"), '[]'::json)`

; The columns upstream returns for a short URL, without "password".
%define URL_FIELDS `'id', "id", 'createdAt', `, TS_OPEN, `"createdAt"`, TS_CLOSE, `, 'updatedAt', `, TS_OPEN, `"updatedAt"`, TS_CLOSE, `, 'code', "code", 'vanity', "vanity", 'destination', "destination", 'views', "views", 'maxViews', "maxViews", 'enabled', "enabled", 'discordPreviewMode', "discordPreviewMode", 'discordComponentEmbed', "discordComponentEmbed", 'userId', "userId"`

; the user of the CTE "u", as webhooks report it
%define HOOK_USER `(SELECT json_build_object('id', "id", 'username', "username", 'createdAt', `, TS_OPEN, `"createdAt"`, TS_CLOSE, `, 'updatedAt', `, TS_OPEN, `"updatedAt"`, TS_CLOSE, `, 'role', "role") FROM u)`

; the view settings of the user row u, without members upstream does not know
%define VIEW_OF_U `COALESCE((SELECT jsonb_object_agg(key, value) FROM jsonb_each(u."view") WHERE key IN `, \
    `('enabled','disableTextFiles','align','showMimetype','showTags','showFolder','content','embed',`, \
    `'embedMediaOnly','embedTitle','embedDescription','embedColor','embedSiteName','discordComponentEmbed')), '{}')`

; RATE route, seconds, max, by_user, out: answer 429 and leave when over the
; limit (app/ratelimit.asm). Clobbers what a call does.
%macro RATE 5
    mov edi, %1
    mov esi, %2
    mov edx, %3
    mov ecx, %4
    call rate_check
    test eax, eax
    jz %5
%endmacro
%ifndef RATELIMIT_SOURCE
extern rate_check
%endif

%define ROLE_USER       0
%define ROLE_ADMIN      1
%define ROLE_SUPERADMIN 2

%endif
