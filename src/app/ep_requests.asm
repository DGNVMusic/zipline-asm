; The owner's side of file requests (src/server/routes/api/user/file-requests).

%include "macros.inc"
%include "structs.inc"
%include "endpoint.inc"

extern endpoint_run, json_get, parse_iso_date, parse_u64, sb_new, sb_putc, sb_put_pad
extern time_fmt_iso

%define LAST_MS 253402300799999         ; the end of the year 9999

section .rodata
LSTR k_expires, "expiresAt"

section .text

; verify_expiry(root): b.expiresAt, a time as text or in milliseconds, becomes
; canonical text; anything else becomes false, which the statements refuse
verify_expiry:
    push rbx
    push r12
    push r13
    test rdi, rdi
    jz .out
    lea rsi, [k_expires]
    mov edx, k_expires_len
    call json_get
    test rax, rax
    jz .out
    mov rbx, rax
    mov rax, [rbx + JSON.type]
    cmp rax, J_NULL
    je .out
    mov rdi, [rbx + JSON.ptr]
    mov rsi, [rbx + JSON.len]
    cmp rax, J_STRING
    je .text
    cmp rax, J_NUMBER
    jne .bad
    call parse_u64
    jmp .parsed
.text:
    call parse_iso_date
.parsed:
    test rax, rax
    js .bad
    mov rcx, LAST_MS
    cmp rax, rcx
    ja .bad
    xor edx, edx
    mov ecx, 1000
    div rcx
    mov r13, rdx                    ; milliseconds
    mov r12, rax                    ; seconds
    mov edi, 40
    call sb_new
    mov rdi, rax
    push rax
    push rax
    mov rsi, r12
    call time_fmt_iso
    mov esi, '.'
    call sb_putc
    pop rdi
    push rdi
    mov rsi, r13
    mov edx, 3
    call sb_put_pad
    pop rdi
    push rdi
    mov esi, 'Z'
    call sb_putc
    pop rax
    pop rcx
    mov rcx, [rax + SB.ptr]
    mov [rbx + JSON.ptr], rcx
    mov rcx, [rax + SB.len]
    mov [rbx + JSON.len], rcx
    mov qword [rbx + JSON.type], J_STRING
    jmp .out
.bad:
    mov qword [rbx + JSON.type], J_FALSE
.out:
    xor eax, eax
    pop r13
    pop r12
    pop rbx
    ret

; the request in the row r, as its owner sees it
%define REQUEST_OF_R `jsonb_build_object('id', r."id", `, \
    `'createdAt', `, TS_OPEN, `r."createdAt"`, TS_CLOSE, `, 'updatedAt', `, TS_OPEN, `r."updatedAt"`, TS_CLOSE, \
    `, 'name', r."name", 'vanity', r."vanity", 'description', r."description", 'enabled', r."enabled", `, \
    `'showReceivedFiles', r."showReceivedFiles", 'allowUploaderInfo', r."allowUploaderInfo", `, \
    `'allowUploadOptions', r."allowUploadOptions", 'discordPreviewMode', r."discordPreviewMode", `, \
    `'discordComponentEmbed', r."discordComponentEmbed", `, \
    `'expiresAt', `, TS_OPEN, `r."expiresAt"`, TS_CLOSE, `, 'maxFiles', r."maxFiles", `, \
    `'maxBytes', r."maxBytes", 'closeAtBytes', r."closeAtBytes", 'allowedTypes', r."allowedTypes", `, \
    `'tagIds', r."tagIds", 'folderId', r."folderId", 'passwordProtected', r."password" IS NOT NULL, `, \
    `'receivedFiles', (SELECT count(*) FROM "File" f WHERE f."fileRequestId" = r."id"), `, \
    `'receivedBytes', (SELECT COALESCE(sum(f."size"), 0) FROM "File" f WHERE f."fileRequestId" = r."id"), `, \
    `'folderName', (SELECT d."name" FROM "Folder" d WHERE d."id" = r."folderId"))`
%define ONE_REQUEST(id) `SELECT `, REQUEST_OF_R, `::text FROM "FileRequest" r WHERE r."id" = `, id

%define SWITCHED_ON `SELECT 3020 WHERE `, CFG("fileRequests"), ` = 0`
%define OWN_REQUEST `SELECT 4012 WHERE NOT EXISTS (SELECT 1 FROM "FileRequest" WHERE "id" = `, P, \
    ` AND "userId" = `, ME, `)`
%define OF_CURRENT(column) `(SELECT r."`, column, `" FROM "FileRequest" r WHERE r."id" = `, P, `)`

; allowedTypes: split at commas, trimmed, lower case, without a leading dot, once each
%define TYPES `(SELECT COALESCE(array_agg(g.t ORDER BY g.seen), '{}'::text[]) FROM (`, \
    `SELECT n.t, min(ARRAY[a.i, s.j]) AS seen FROM jsonb_array_elements_text(`, B_J("allowedTypes"), \
    `) WITH ORDINALITY a(v, i), unnest(string_to_array(a.v, ',')) WITH ORDINALITY s(part, j), `, \
    `LATERAL (SELECT regexp_replace(lower(btrim(s.part, E' \t\r\n')), '^[.]', '') AS t) n `, \
    `WHERE n.t <> '' GROUP BY n.t) g)`
%define OWN_TAGS `(SELECT COALESCE(array_agg(g."id"), '{}'::text[]) FROM "Tag" g `, \
    `WHERE g."userId" = `, ME, ` AND g."id" IN `, B_LIST("tagIds"), `)`

; a whole number from 1 to the limit, when one is given
%define BAD_COUNT(k, limit) `SELECT 1000 WHERE (`, B(k), `)::numeric % 1 <> 0 OR (`, B(k), \
    `)::numeric < 1 OR (`, B(k), `)::numeric > `, limit

; what the body must look like, whatever the request holds now
%macro SHAPE 0
    CHECK `SELECT 1000 WHERE length(`, B("name"), `) > 120 OR length(`, B("vanity"), `) > 100 `, \
        `OR length(`, B("description"), `) > 2000 OR length(`, B("password"), `) > 256`
    CHECK `SELECT 1000 WHERE `, B("vanity"), ` !~ '^[a-zA-Z0-9_-]*$' OR `, \
        B("discordPreviewMode"), ` NOT IN ('default', 'components', 'none')`
    ; component layouts are not implemented
    CHECK `SELECT 1000 WHERE `, B("discordPreviewMode"), ` = 'components' OR jsonb_typeof(`, \
        B_J("discordComponentEmbed"), `) <> 'null'`
    CHECK `SELECT 1000 WHERE jsonb_array_length(`, B_J("tagIds"), `) > 50 OR jsonb_array_length(`, \
        B_J("allowedTypes"), `) > 50 OR EXISTS (SELECT 1 FROM jsonb_array_elements_text(`, \
        B_J("allowedTypes"), `) x WHERE length(x) > 120)`
    CHECK `SELECT 1000 WHERE cardinality(`, TYPES, `) > 50 OR EXISTS (SELECT 1 FROM unnest(`, TYPES, \
        `) t WHERE t !~ '^[a-z0-9][a-z0-9+_-]*$' AND t !~ '^[a-z0-9][a-z0-9.+-]*/([*]|[a-z0-9][a-z0-9.+-]*)$')`
    CHECK BAD_COUNT("maxFiles", "1000")
    CHECK BAD_COUNT("maxBytes", "9007199254740991")
    CHECK BAD_COUNT("closeAtBytes", "9007199254740991")
    CHECK `SELECT 1000 WHERE jsonb_typeof(`, B_J("expiresAt"), `) = 'boolean'`
%endmacro

; what it must be, beside the request as it is now (none when creating)
%macro FITS 0
    CHECK `SELECT 1000, 'The storage closing size cannot exceed the storage limit.' WHERE `, \
        `(CASE WHEN `, HAS("closeAtBytes"), ` THEN (`, B("closeAtBytes"), `)::numeric ELSE `, \
        OF_CURRENT("closeAtBytes"), ` END) > (CASE WHEN `, HAS("maxBytes"), ` THEN (`, B("maxBytes"), \
        `)::numeric ELSE `, OF_CURRENT("maxBytes"), ` END)`
    CHECK `SELECT 1000, 'Expiration must be in the future.' WHERE (`, B("expiresAt"), \
        `)::timestamptz(3) <= now() AND (`, B("expiresAt"), `)::timestamptz(3) IS DISTINCT FROM `, \
        OF_CURRENT("expiresAt")
    CHECK `SELECT 4001 WHERE `, B("folderId"), ` IS NOT NULL AND NOT EXISTS (SELECT 1 FROM "Folder" `, \
        `WHERE "id" = `, B("folderId"), ` AND "userId" = `, ME, `)`
    ; a link may not be taken for another's id or vanity
    CHECK `SELECT 1042 WHERE `, B("vanity"), ` <> '' AND `, B("vanity"), ` IS DISTINCT FROM `, \
        OF_CURRENT("vanity"), ` AND EXISTS (SELECT 1 FROM "FileRequest" WHERE ("id" = `, B("vanity"), \
        ` OR "vanity" = `, B("vanity"), `) AND "id" <> `, P, `)`
%endmacro

%macro REQUEST_FIELDS 1             ; F_REQ on creation
    FIELD "name", T_STR | F_TRIM | F_NONEMPTY | %1
    FIELD "vanity", T_STR | F_NULL | F_TRIM
    FIELD "description", T_STR | F_NULL | F_TRIM
    FIELD "enabled", T_BOOL
    FIELD "showReceivedFiles", T_BOOL
    FIELD "allowUploaderInfo", T_BOOL
    FIELD "allowUploadOptions", T_BOOL
    FIELD "discordPreviewMode", T_STR
    FIELD "discordComponentEmbed", T_ANY
    FIELD "tagIds", T_STRARR
    FIELD "password", T_STR | F_NULL
    FIELD "expiresAt", T_ANY
    FIELD "maxFiles", T_NUM | F_NULL
    FIELD "maxBytes", T_NUM | F_NULL
    FIELD "closeAtBytes", T_NUM | F_NULL
    FIELD "allowedTypes", T_STRARR
    FIELD "folderId", T_STR | F_NULL | F_TRIM | F_NONEMPTY
    VERIFY verify_expiry
%endmacro

ENDPOINT api_requests_list, A_USER
    CHECK SWITCHED_ON
    REPLY `SELECT COALESCE(jsonb_agg(`, REQUEST_OF_R, ` ORDER BY r."createdAt" DESC), '[]'::jsonb)::text `, \
        `FROM "FileRequest" r WHERE r."userId" = `, ME
END_ENDPOINT

ENDPOINT api_requests_create, A_USER | X_ID | X_HASH, "file request created"
    REQUEST_FIELDS F_REQ
    SHAPE
    CHECK SWITCHED_ON
    FITS
    EXEC `INSERT INTO "FileRequest" ("id", "updatedAt", "name", "vanity", "description", "enabled", `, \
        `"showReceivedFiles", "allowUploaderInfo", "allowUploadOptions", "discordPreviewMode", `, \
        `"password", "expiresAt", "maxFiles", "maxBytes", "closeAtBytes", "allowedTypes", "tagIds", `, \
        `"folderId", "userId") VALUES (`, NEW_ID, `, now(), `, B("name"), `, NULLIF(`, B("vanity"), \
        `, ''), NULLIF(`, B("description"), `, ''), COALESCE((`, B("enabled"), `)::boolean, true), `, \
        `COALESCE((`, B("showReceivedFiles"), `)::boolean, false), COALESCE((`, B("allowUploaderInfo"), \
        `)::boolean, false), COALESCE((`, B("allowUploadOptions"), `)::boolean, true), COALESCE(`, \
        B("discordPreviewMode"), `, 'default'), `, J, `->>'hash', (`, B("expiresAt"), `)::timestamptz, (`, \
        B("maxFiles"), `)::numeric::integer, (`, B("maxBytes"), `)::numeric::bigint, (`, \
        B("closeAtBytes"), `)::numeric::bigint, `, TYPES, `, `, OWN_TAGS, `, `, B("folderId"), `, `, ME, `)`
    REPLY ONE_REQUEST(NEW_ID)
END_ENDPOINT

; SET_IF(member, column, value): the column changes when the member was sent
%define SET_IF(k, column, value) `"`, column, `" = CASE WHEN `, HAS(k), ` THEN `, value, \
    ` ELSE "`, column, `" END, `

ENDPOINT api_requests_patch, A_USER | X_HASH, "file request updated"
    REQUEST_FIELDS 0
    SHAPE
    CHECK SWITCHED_ON
    CHECK OWN_REQUEST
    FITS
    EXEC `UPDATE "FileRequest" SET `, \
        SET_IF("name", "name", B("name")), \
        SET_IF("vanity", "vanity", `NULLIF(($1::jsonb->'b'->>'vanity'), '')`), \
        SET_IF("description", "description", `NULLIF(($1::jsonb->'b'->>'description'), '')`), \
        SET_IF("enabled", "enabled", `($1::jsonb->'b'->>'enabled')::boolean`), \
        SET_IF("showReceivedFiles", "showReceivedFiles", `($1::jsonb->'b'->>'showReceivedFiles')::boolean`), \
        SET_IF("allowUploaderInfo", "allowUploaderInfo", `($1::jsonb->'b'->>'allowUploaderInfo')::boolean`), \
        SET_IF("allowUploadOptions", "allowUploadOptions", `($1::jsonb->'b'->>'allowUploadOptions')::boolean`), \
        SET_IF("discordPreviewMode", "discordPreviewMode", B("discordPreviewMode")), \
        SET_IF("discordComponentEmbed", "discordComponentEmbed", `NULL`), \
        SET_IF("password", "password", `$1::jsonb->>'hash'`), \
        SET_IF("expiresAt", "expiresAt", `($1::jsonb->'b'->>'expiresAt')::timestamptz`), \
        SET_IF("maxFiles", "maxFiles", `($1::jsonb->'b'->>'maxFiles')::numeric::integer`), \
        SET_IF("maxBytes", "maxBytes", `($1::jsonb->'b'->>'maxBytes')::numeric::bigint`), \
        SET_IF("closeAtBytes", "closeAtBytes", `($1::jsonb->'b'->>'closeAtBytes')::numeric::bigint`), \
        SET_IF("allowedTypes", "allowedTypes", TYPES), \
        SET_IF("tagIds", "tagIds", OWN_TAGS), \
        SET_IF("folderId", "folderId", B("folderId")), \
        `"updatedAt" = now() WHERE "id" = `, P, ` AND `, J, `->'b' <> '{}'::jsonb`
    REPLY ONE_REQUEST(P)
END_ENDPOINT

ENDPOINT api_requests_delete, A_USER, "file request deleted"
    CHECK SWITCHED_ON
    CHECK OWN_REQUEST
    EXEC `DELETE FROM "FileRequest" WHERE "id" = `, P
    REPLY OK_REPLY
END_ENDPOINT

; ------------------------------------------------------------- the public ---

; the request the path names, by id or vanity
%define THE_REQUEST `(SELECT * FROM "FileRequest" WHERE "id" = `, P, ` OR "vanity" = `, P, ` LIMIT 1)`
%define RECEIVED(r) `(SELECT count(*) FROM "File" x WHERE x."fileRequestId" = `, r, `."id")`
%define RECEIVED_BYTES(r) `(SELECT COALESCE(sum(x."size"), 0) FROM "File" x WHERE x."fileRequestId" = `, r, `."id")`
%define IS_OPEN(r) `(`, r, `."enabled" AND (`, r, `."expiresAt" IS NULL OR `, r, `."expiresAt" > now()) AND (`, \
    r, `."maxFiles" IS NULL OR `, RECEIVED(r), ` < `, r, `."maxFiles") AND (`, r, `."closeAtBytes" IS NULL OR `, \
    RECEIVED_BYTES(r), ` < `, r, `."closeAtBytes"))`
; what visitors are shown of the files of the request r
%define VISIBLE `f."fileRequestId" = r."id" AND f."userId" = r."userId" AND f."id" NOT IN (`, \
    `SELECT i."metadata"->'file'->>'id' FROM "IncompleteFile" i WHERE i."userId" = r."userId" `, \
    `AND i."status" <> 'COMPLETE') AND (f."deletesAt" IS NULL OR f."deletesAt" > now()) `, \
    `AND (f."maxViews" IS NULL OR f."views" < f."maxViews")`
%define VISIBLE_TOTAL `(SELECT count(*) FROM "File" f WHERE `, VISIBLE, `)`
%define MAY_SEE `r."showReceivedFiles" AND (r."password" IS NULL OR r."password" = '' `, \
    `OR r."id" IS NOT DISTINCT FROM `, J, `->>'grant')`

%define WHOLE(k) `COALESCE(`, Q(k), ` ~ '^ *[+]?0*[1-9][0-9]{0,8}([.]0*)? *$', true)`
%define PAGE `COALESCE(`, Q("page"), `::numeric::int, 1)`
%define PER_PAGE `COALESCE(`, Q("perpage"), `::numeric::int, 9)`

ENDPOINT api_request_details, A_NONE
    QUERY "page"
    QUERY "perpage"
    CHECK `SELECT 1000 WHERE NOT `, WHOLE("page"), ` OR NOT `, WHOLE("perpage")
    CHECK `SELECT 1000 WHERE `, PER_PAGE, ` > 50`
    CHECK SWITCHED_ON
    CHECK `SELECT 4012 WHERE NOT EXISTS (SELECT 1 FROM `, THE_REQUEST, ` r)`
    REPLY `SELECT (jsonb_build_object('id', r."id", 'vanity', r."vanity", 'name', r."name", `, \
        `'description', r."description", 'expiresAt', `, TS_OPEN, `r."expiresAt"`, TS_CLOSE, \
        `, 'maxFiles', r."maxFiles", 'maxBytes', r."maxBytes", 'closeAtBytes', r."closeAtBytes", `, \
        `'allowedTypes', r."allowedTypes", 'showReceivedFiles', r."showReceivedFiles", `, \
        `'allowUploaderInfo', r."allowUploaderInfo", 'allowUploadOptions', r."allowUploadOptions", `, \
        `'passwordProtected', COALESCE(r."password" <> '', false), 'receivedFiles', `, RECEIVED("r"), \
        `, 'receivedBytes', `, RECEIVED_BYTES("r"), `, 'open', `, IS_OPEN("r"), `) `, \
        `|| CASE WHEN `, MAY_SEE, ` THEN jsonb_build_object(`, \
        `'files', COALESCE((SELECT jsonb_agg((jsonb_build_object(`, FILE_FIELDS, \
        `, 'password', f."password" IS NOT NULL, 'url', `, FILE_URL, `) - 'tags') `, \
        `|| '{"folderId":null,"uploaderName":null,"uploaderNote":null}'::jsonb `, \
        `ORDER BY f."createdAt" DESC, f."id" DESC) `, \
        `FROM (SELECT * FROM "File" f WHERE `, VISIBLE, ` ORDER BY f."createdAt" DESC, f."id" DESC `, \
        `OFFSET (`, PAGE, ` - 1)::bigint * `, PER_PAGE, ` LIMIT `, PER_PAGE, `) f), '[]'::jsonb), `, \
        `'filesTotal', `, VISIBLE_TOTAL, `, 'filesPages', GREATEST(1, (`, VISIBLE_TOTAL, ` + `, PER_PAGE, \
        ` - 1) / `, PER_PAGE, `), 'canExport', EXISTS (SELECT 1 FROM "File" f WHERE `, VISIBLE, \
        ` AND f."password" IS NULL AND f."maxViews" IS NULL)) ELSE '{}'::jsonb END)::text `, \
        `FROM `, THE_REQUEST, ` r`
END_ENDPOINT
