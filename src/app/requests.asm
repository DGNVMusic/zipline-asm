; What a visitor does with a file request (src/server/routes/api/file-request):
; look at it, and turn its password into a token.

%include "macros.inc"
%include "structs.inc"
%include "db.inc"
%include "app.inc"
%include "http.inc"

extern ep_grant, api_request_details
extern http_header, read_json, json_get, api_error, api_internal
extern reply_json, res_header, ralloc, sb_new, sb_put, sb_putc, mem_copy, utf8_valid
extern db_exec, db_text, db_q, db_params
extern password_verify, access_ok, access_token_for, fmt_u64
extern auth_require, get_cookie, query_get, response, pct_encode, sanitize_filename, stored_path
extern zip_new, zip_add, zip_has, zip_count, zip_reply, mem_eq_nocase
extern st_return_https, st_features_file_requests, user

%define PASSWORD_MAX 256            ; characters
%define TOKEN_MS     (2 * 60 * 60 * 1000)
%define F_ID         0
%define F_PASSWORD   1
%define F_SHOWS      2
%define F_OPEN       3

; the columns of sql_context
%define C_OWNER      0
%define C_FOLDER     1
%define C_OPEN       2
%define C_PASSWORD   3
%define C_OPTIONS    4
%define C_INFO       5

section .rodata
LSTR h_token, "x-zipline-file-request-token"
LSTR h_set_cookie, "set-cookie"
LSTR k_password, "password"
global type_file_request, type_file_request_len
LSTR type_file_request, "fileRequest"

SQL sql_request_id, `SELECT "id" FROM "FileRequest" WHERE "id" = $1 OR "vanity" = $1 LIMIT 1`
SQL sql_unlock, `SELECT r."id", r."password", r."showReceivedFiles", (r."enabled" `, \
    `AND (r."expiresAt" IS NULL OR r."expiresAt" > now()) AND (r."maxFiles" IS NULL OR `, \
    `(SELECT count(*) FROM "File" x WHERE x."fileRequestId" = r."id") < r."maxFiles") `, \
    `AND (r."closeAtBytes" IS NULL OR (SELECT COALESCE(sum(x."size"), 0) FROM "File" x `, \
    `WHERE x."fileRequestId" = r."id") < r."closeAtBytes")) FROM "FileRequest" r `, \
    `WHERE r."id" = $1 OR r."vanity" = $1 LIMIT 1`

SQL sql_context, `SELECT "userId", "folderId", "enabled" AND ("expiresAt" IS NULL OR "expiresAt" > now()), `, \
    `COALESCE("password", ''), "allowUploadOptions", "allowUploaderInfo" FROM "FileRequest" WHERE "id" = $1`
SQL sql_hold, `SELECT "enabled" AND ("expiresAt" IS NULL OR "expiresAt" > now()) FROM "FileRequest" `, \
    `WHERE "id" = $1 FOR UPDATE`
; a row when the request takes this file: $2 its type, $3 its name as sent
SQL sql_takes, `SELECT 1 FROM "FileRequest" r, LATERAL (SELECT lower(btrim(split_part(`, \
    `COALESCE(NULLIF($2, ''), 'application/octet-stream'), ';', 1))) AS mime, CASE WHEN position('.' in $3) > 0 `, \
    `THEN lower(regexp_replace($3, '^.*[.]', '')) ELSE '' END AS ext) f WHERE r."id" = $1 AND (`, \
    `cardinality(r."allowedTypes") = 0 OR EXISTS (SELECT 1 FROM unnest(r."allowedTypes") a WHERE `, \
    `CASE WHEN position('/' in a) = 0 THEN a = f.ext WHEN right(a, 2) = '/*' `, \
    `THEN starts_with(f.mime, left(a, -1)) ELSE a = f.mime END))`
; a row when $2 files of $3 bytes together are too many
SQL sql_over, `SELECT 1 FROM "FileRequest" r, LATERAL (SELECT count(*) AS n, COALESCE(sum(f."size"), 0) AS used `, \
    `FROM "File" f WHERE f."fileRequestId" = r."id" AND f."userId" = r."userId") u WHERE r."id" = $1 AND (`, \
    `u.n + $2::bigint > r."maxFiles" OR u.used >= LEAST(r."maxBytes", r."closeAtBytes") `, \
    `OR u.used + $3::bigint > LEAST(r."maxBytes", r."closeAtBytes"))`
SQL sql_owned_request, `SELECT "id", "userId", "name" FROM "FileRequest" WHERE "id" = $1 AND "userId" = $2`
SQL sql_export_request, `SELECT "id", "userId", "name", "showReceivedFiles", COALESCE("password", '') `, \
    `FROM "FileRequest" WHERE "id" = $1 OR "vanity" = $1 LIMIT 1`
; $3: the owner asks, who gets everything
SQL sql_export_files, `SELECT f."id", f."name", COALESCE(f."originalName", '') FROM "File" f `, \
    `WHERE f."fileRequestId" = $1 AND f."userId" = $2 AND f."id" NOT IN (SELECT i."metadata"->'file'->>'id' `, \
    `FROM "IncompleteFile" i WHERE i."userId" = $2 AND i."status" <> 'COMPLETE') AND ($3::boolean OR `, \
    `(f."password" IS NULL AND f."maxViews" IS NULL AND (f."deletesAt" IS NULL OR f."deletesAt" > now()))) `, \
    `ORDER BY f."createdAt" DESC, f."id" DESC`
SQL sql_tags, `INSERT INTO "_FileToTag" ("A", "B") SELECT $2, t."id" FROM "FileRequest" r `, \
    `JOIN "Tag" t ON t."id" = ANY(r."tagIds") AND t."userId" = r."userId" WHERE r."id" = $1 `, \
    `ON CONFLICT DO NOTHING`

LSTR uploader, "[file request upload]"
LSTR h_disposition, "content-disposition"
LSTR q_token, "token"
LSTR thumbnail_prefix, ".thumbnail"

section .bss align=8
; the file request an upload is going into (fr_on is 0 for none)
global fr_on, fr_id, fr_folder, fr_options, fr_info
fr_on:      resq 1
fr_id:      resq 2
fr_folder:  resq 2              ; pointer 0: none
fr_options: resq 1              ; 1: the uploader may choose the options
fr_info:    resq 1              ; 1: their name and note are kept
fr_number:  resb 32
fr_number2: resb 32

section .text

; storable(ptr, len) -> eax = 1 when the database can hold it: UTF-8, no NUL
FUNC storable
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    call utf8_valid
    test eax, eax
    jz .out
    xor ecx, ecx
.byte:
    cmp rcx, r12
    jae .yes
    cmp byte [rbx + rcx], 0
    je .no
    inc rcx
    jmp .byte
.no:
    xor eax, eax
    jmp .out
.yes:
    mov eax, 1
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; api_request_public(param, len): GET /api/file-request/:id
; A token from the password lets the reply include the received files.
FUNC api_request_public
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    mov qword [ep_grant + 8], 0
    lea rdi, [h_token]
    mov esi, h_token_len
    call http_header
    test rax, rax
    jz .run
    test rdx, rdx
    jz .run
    mov r14, rax
    mov r15, rdx
    mov rdi, r12
    mov rsi, r13
    call storable
    test eax, eax
    jz .run
    DBP 0, r12, r13
    DBCALL db_text, sql_request_id, 1
    test rax, rax
    jle .run                        ; no such request, or the endpoint will say what broke
    mov rbx, rax
    mov r9, rdx                     ; the id's length
    push r9
    push r9
    lea rdi, [r9 + 8]
    call ralloc
    mov rdi, rax
    mov rsi, rbx
    mov rbx, rax
    mov rdx, [rsp]
    call mem_copy
    mov rdi, r14
    mov rsi, r15
    lea rdx, [type_file_request]
    mov ecx, type_file_request_len
    mov r8, rbx
    mov r9, [rsp]
    call access_ok
    pop r9
    pop rcx
    test eax, eax
    jz .run
    mov [ep_grant], rbx
    mov [ep_grant + 8], r9
.run:
    mov rdi, r12
    mov rsi, r13
    call api_request_details
    mov qword [ep_grant + 8], 0
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; request_token(id, len) -> rax = a token that opens it | 0, rdx = length
FUNC request_token
    mov rdx, rdi
    mov rcx, rsi
    lea rdi, [type_file_request]
    mov esi, type_file_request_len
    mov r8d, TOKEN_MS
    jmp access_token_for

; request_cookie(sb, id, len, token, len): the Set-Cookie value upstream sends
FUNC request_cookie
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    mov r15, r8
    SBL "zipline_file_request_"
    SBM r12, r13
    SBL "="
    SBM r14, r15
    SBL "; Max-Age=7200; Path=/api/file-request; HttpOnly; SameSite=Strict"
    cmp qword [st_return_https], 0
    je .out
    SBL "; Secure"
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; unlock_request(param, len, password, len) -> rax = a token | 0 with ecx the
; error: 4012, 1073, 3005 or 9000; rdx = token length, r8/r9 = the request's id
FUNC unlock_request
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdx                    ; password
    mov r13, rcx
    mov rbx, rdi
    mov r14, rsi
    call storable
    mov ecx, 4012
    test eax, eax
    jz .failed
    DBP 0, rbx, r14
    DBCALL db_exec, sql_unlock, 1
    mov ecx, 9000
    test rax, rax
    jnz .failed
    mov rbx, [db_q + PGQ.first]
    mov ecx, 4012
    test rbx, rbx
    jz .failed
    ; a request that neither takes files nor shows any
    mov ecx, 1073
    mov rax, [rbx + ROW_CELLS + F_SHOWS * CELL_SIZE]
    cmp byte [rax], 't'
    je .check
    mov rax, [rbx + ROW_CELLS + F_OPEN * CELL_SIZE]
    cmp byte [rax], 't'
    jne .failed
.check:
    mov ecx, 3005
    mov r14, [rbx + ROW_CELLS + F_PASSWORD * CELL_SIZE]
    mov r15, [rbx + ROW_CELLS + F_PASSWORD * CELL_SIZE + 8]
    test r14, r14
    jz .failed
    test r15, r15
    jz .failed
    mov rdi, r12
    mov rsi, r13
    mov rdx, r14
    mov rcx, r15
    call password_verify
    mov ecx, 9000
    test rax, rax
    js .failed
    mov ecx, 3005
    jz .failed
    mov r14, [rbx + ROW_CELLS + F_ID * CELL_SIZE]
    mov r15, [rbx + ROW_CELLS + F_ID * CELL_SIZE + 8]
    mov rdi, r14
    mov rsi, r15
    call request_token
    mov ecx, 9000
    test rax, rax
    jz .failed
    mov r8, r14
    mov r9, r15
    jmp .out
.failed:
    xor eax, eax
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; api_request_password(param, len): POST /api/file-request/:id {password}
FUNC api_request_password
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    call read_json
    test rax, rax
    jz .out
    cmp qword [rax + JSON.type], J_OBJECT
    jne .schema
    mov rdi, rax
    lea rsi, [k_password]
    mov edx, k_password_len
    call json_get
    test rax, rax
    jz .schema
    cmp qword [rax + JSON.type], J_STRING
    jne .schema
    mov r14, [rax + JSON.ptr]
    mov r15, [rax + JSON.len]
    xor ecx, ecx                    ; byte
    xor edx, edx                    ; characters
.length:
    cmp rcx, r15
    jae .measured
    mov al, [r14 + rcx]
    inc rcx
    and al, 0xc0
    cmp al, 0x80
    je .length
    inc edx
    cmp edx, PASSWORD_MAX
    jbe .length
    jmp .schema
.measured:
    RATE 9, 10, 1, 0, .out
    mov rdi, r12
    mov rsi, r13
    mov rdx, r14
    mov rcx, r15
    call unlock_request
    test rax, rax
    jz .error
    mov r12, rax                    ; token
    mov r13, rdx
    mov r14, r8                     ; id
    mov r15, r9

    lea rdi, [r13 + r15 + 256]
    call sb_new
    mov rbx, rax
    mov rdi, rax
    mov rsi, r14
    mov rdx, r15
    mov rcx, r12
    mov r8, r13
    call request_cookie
    lea rdi, [h_set_cookie]
    mov esi, h_set_cookie_len
    mov rdx, [rbx + SB.ptr]
    mov rcx, [rbx + SB.len]
    call res_header

    lea rdi, [r13 + 32]
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBL `{"token":"`
    SBM r12, r13                    ; hex and dots
    SBL `"}`
    mov edi, 200
    mov rsi, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    call reply_json
    jmp .out
.error:
    cmp ecx, 9000
    je .internal
    mov edi, ecx
    call api_error
    jmp .out
.schema:
    mov edi, 1000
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

; keep(ptr, len) -> rax = a copy that outlives the next query, rdx = len
keep:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    lea rdi, [rsi + 8]
    call ralloc
    mov rdi, rax
    mov rsi, rbx
    mov rbx, rax
    mov rdx, r12
    call mem_copy
    mov rax, rbx
    mov rdx, r12
    add rsp, 8
    pop r12
    pop rbx
    ret

; fr_load(id, len) -> 1 | 0 with the error replied
; Who the upload belongs to and what it may choose. From here the "signed-in
; user" is the request's owner, with no role.
FUNC fr_load
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    mov edi, 3020
    cmp qword [st_features_file_requests], 0
    je .error
    mov rdi, r12
    mov rsi, r13
    call storable
    mov edi, 4012
    test eax, eax
    jz .error
    DBP 0, r12, r13
    DBCALL db_exec, sql_context, 1
    test rax, rax
    jnz .internal
    mov rbx, [db_q + PGQ.first]
    mov edi, 4012
    test rbx, rbx
    jz .error
    mov edi, 1073
    mov rax, [rbx + ROW_CELLS + C_OPEN * CELL_SIZE]
    cmp byte [rax], 't'
    jne .error
    cmp qword [rbx + ROW_CELLS + C_PASSWORD * CELL_SIZE + 8], 0
    je .open
    lea rdi, [h_token]
    mov esi, h_token_len
    call http_header
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [type_file_request]
    mov ecx, type_file_request_len
    mov r8, r12
    mov r9, r13
    call access_ok                  ; an absent token is refused
    mov edi, 3004
    test eax, eax
    jz .error
    ; the query buffers may have been used for the token
    DBP 0, r12, r13
    DBCALL db_exec, sql_context, 1
    test rax, rax
    jnz .internal
    mov rbx, [db_q + PGQ.first]
    test rbx, rbx
    jz .internal
.open:
    mov rdi, r12
    mov rsi, r13
    call keep
    mov [fr_id], rax
    mov [fr_id + 8], rdx
    xor eax, eax
    mov [fr_folder], rax
    mov [fr_folder + 8], rax
    mov rdi, [rbx + ROW_CELLS + C_FOLDER * CELL_SIZE]
    test rdi, rdi
    jz .no_folder
    mov rsi, [rbx + ROW_CELLS + C_FOLDER * CELL_SIZE + 8]
    call keep
    mov [fr_folder], rax
    mov [fr_folder + 8], rdx
.no_folder:
    xor ecx, ecx
    mov rax, [rbx + ROW_CELLS + C_OPTIONS * CELL_SIZE]
    cmp byte [rax], 't'
    sete cl
    mov [fr_options], rcx
    xor ecx, ecx
    mov rax, [rbx + ROW_CELLS + C_INFO * CELL_SIZE]
    cmp byte [rax], 't'
    sete cl
    mov [fr_info], rcx
    mov rdi, [rbx + ROW_CELLS + C_OWNER * CELL_SIZE]
    mov rsi, [rbx + ROW_CELLS + C_OWNER * CELL_SIZE + 8]
    call keep
    mov [user + USER.id], rax
    mov [user + USER.id_len], rdx
    lea rax, [uploader]
    mov [user + USER.name], rax
    mov qword [user + USER.name_len], uploader_len
    mov qword [user + USER.role], ROLE_USER
    mov qword [fr_on], 1
    mov eax, 1
    jmp .out
.internal:
    call api_internal
    xor eax, eax
    jmp .out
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

; fr_hold() -> 0 | the error: inside the upload's transaction, the request is
; locked and must still be open
FUNC fr_hold
    sub rsp, 8
    DBP 0, [fr_id], [fr_id + 8]
    DBCALL db_exec, sql_hold, 1
    test rax, rax
    jnz .internal
    mov rax, [db_q + PGQ.first]
    test rax, rax
    jz .closed
    mov rax, [rax + ROW_CELLS]
    cmp byte [rax], 't'
    jne .closed
    xor eax, eax
    jmp .out
.closed:
    mov eax, 1073
    jmp .out
.internal:
    mov eax, 9000
.out:
    add rsp, 8
    ret

; fr_takes(type, len, name, len) -> 0 | the error
FUNC fr_takes
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    mov rdi, rdx
    mov rsi, rcx
    call storable
    test eax, eax
    jnz .named
    xor r14d, r14d                  ; an unreadable name has no extension
.named:
    DBP 0, [fr_id], [fr_id + 8]
    DBP 1, rbx, r12
    DBP 2, r13, r14
    DBCALL db_exec, sql_takes, 3
    test rax, rax
    jnz .internal
    xor eax, eax
    cmp qword [db_q + PGQ.nrows], 0
    jne .out
    mov eax, 1075
    jmp .out
.internal:
    mov eax, 9000
.out:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; fr_room(files, bytes) -> 0 | the error
FUNC fr_room
    push rbx
    push r12
    sub rsp, 8
    mov r12, rsi
    mov rsi, rdi
    lea rdi, [fr_number]
    call fmt_u64
    lea rcx, [fr_number]
    sub rax, rcx
    DBP 1, rcx, rax
    lea rdi, [fr_number2]
    mov rsi, r12
    call fmt_u64
    lea rcx, [fr_number2]
    sub rax, rcx
    DBP 2, rcx, rax
    DBP 0, [fr_id], [fr_id + 8]
    DBCALL db_exec, sql_over, 3
    test rax, rax
    jnz .internal
    xor eax, eax
    cmp qword [db_q + PGQ.nrows], 0
    je .out
    mov eax, 1074
    jmp .out
.internal:
    mov eax, 9000
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; fr_tag(file_id, len) -> 0 | -errno: the request's tags for a new file
FUNC fr_tag
    sub rsp, 8
    DBP 1, rdi, rsi
    DBP 0, [fr_id], [fr_id + 8]
    DBCALL db_exec, sql_tags, 2
    add rsp, 8
    ret

; ----------------------------------------------------------------- exports ---

; export_disposition(name, len): the Content-Disposition of "<name>.zip"
FUNC export_disposition
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi                    ; name
    mov r13, rsi
    lea rdi, [rsi + rsi * 4 + 160]
    call sb_new
    mov rbx, rax
    ; "<name>.zip" first, as it is
    lea rdi, [r13 + 8]
    call ralloc
    mov r14, rax
    mov rdi, rax
    mov rsi, r12
    mov rdx, r13
    call mem_copy
    mov dword [rax], '.zip'
    add r13, 4
    mov rdi, rbx
    SBL 'attachment; filename="'
    ; the plain name: anything else becomes "_", once for each UTF-16 unit
    xor r15d, r15d
.byte:
    cmp r15, r13
    jae .plain_done
    movzx eax, byte [r14 + r15]
    inc r15
    mov rdi, rbx
    cmp eax, 0x80
    jb .ascii
    cmp eax, 0xc0
    jb .byte                        ; inside a character
    cmp eax, 0xf0
    jb .replace
    mov esi, '_'
    call sb_putc
    mov rdi, rbx
    jmp .replace
.ascii:
    cmp eax, 0x20
    jb .replace
    cmp eax, 0x7f
    je .replace
    cmp eax, '"'
    je .replace
    cmp eax, '\'
    je .replace
    mov esi, eax
    call sb_putc
    jmp .byte
.replace:
    mov esi, '_'
    call sb_putc
    jmp .byte
.plain_done:
    mov rdi, rbx
    SBL `"; filename*=UTF-8''`
    mov rsi, r14
    mov rdx, r13
    call pct_encode
    lea rdi, [h_disposition]
    mov esi, h_disposition_len
    mov rdx, [rbx + SB.ptr]
    mov rcx, [rbx + SB.len]
    call res_header
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

%macro KEEP_CELL 3                  ; into [rsp + %1], from column %2 of row %3
    mov rdi, [%3 + ROW_CELLS + (%2) * CELL_SIZE]
    mov rsi, [%3 + ROW_CELLS + (%2) * CELL_SIZE + 8]
    call keep
    mov [rsp + %1], rax
    mov [rsp + %1 + 8], rdx
%endmacro

struc XP
    .id     resq 2
    .owner  resq 2
    .name   resq 2
    .all    resq 1                  ; the owner asks
    .pad    resq 1
endstruc

; send_export(xp): the reply is a ZIP of what the request received
send_export:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    DBP 0, [rbx + XP.id], [rbx + XP.id + 8]
    DBP 1, [rbx + XP.owner], [rbx + XP.owner + 8]
    DBPS 2, "f"
    cmp qword [rbx + XP.all], 0
    je .query
    DBPS 2, "t"
.query:
    DBCALL db_exec, sql_export_files, 3
    test rax, rax
    jnz .internal
    mov r12, [db_q + PGQ.first]
    mov rdi, [db_q + PGQ.nrows]
    call zip_new
    mov r13, rax
.file:
    test r12, r12
    jz .done
    mov r14, [r12 + ROW_CELLS + CELL_SIZE]          ; the stored name
    mov r15, [r12 + ROW_CELLS + CELL_SIZE + 8]
    cmp r15, thumbnail_prefix_len
    jb .named
    mov rdi, r14
    mov esi, thumbnail_prefix_len
    lea rdx, [thumbnail_prefix]
    mov ecx, thumbnail_prefix_len
    call mem_eq_nocase
    test eax, eax
    jnz .next
.named:
    mov rdi, r14
    mov rsi, r15
    call stored_path
    push rax                        ; the path
    push rax
    mov rdi, [r12 + ROW_CELLS + 2 * CELL_SIZE]      ; the original name, if usable
    mov rsi, [r12 + ROW_CELLS + 2 * CELL_SIZE + 8]
    call sanitize_filename
    test eax, eax
    jz .unique
    mov r14, [r12 + ROW_CELLS + 2 * CELL_SIZE]
    mov r15, [r12 + ROW_CELLS + 2 * CELL_SIZE + 8]
.unique:
    mov rdi, r13
    mov rsi, r14
    mov rdx, r15
    call zip_has
    test eax, eax
    jz .add
    ; "<id>_<name>", until it is new
    mov rax, [r12 + ROW_CELLS + 8]
    lea rdi, [r15 + rax + 8]
    call ralloc
    push rax
    push rax
    mov rdi, rax
    mov rsi, [r12 + ROW_CELLS]
    mov rdx, [r12 + ROW_CELLS + 8]
    call mem_copy
    mov byte [rax], '_'
    lea rdi, [rax + 1]
    mov rsi, r14
    mov rdx, r15
    call mem_copy
    pop r14
    pop rcx
    sub rax, r14
    mov r15, rax
    jmp .unique
.add:
    pop rsi
    pop rcx
    mov rdi, r13
    mov rdx, r14
    mov rcx, r15
    call zip_add
.next:
    mov r12, [r12 + ROW_NEXT]
    jmp .file
.done:
    mov rdi, r13
    call zip_count
    test rax, rax
    jz .nothing
    mov rdi, [rbx + XP.name]
    mov rsi, [rbx + XP.name + 8]
    call export_disposition
    mov rdi, r13
    call zip_reply
    jmp .out
.nothing:
    mov edi, 1025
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

; api_request_export(id, len): GET /api/user/file-requests/:id/export
FUNC api_request_export
    push rbx
    push r12
    push r13
    sub rsp, XP_size
    mov r12, rdi
    mov r13, rsi
    call auth_require
    test eax, eax
    jz .out
    mov edi, 3020
    cmp qword [st_features_file_requests], 0
    je .error
    mov rdi, r12
    mov rsi, r13
    call storable
    mov edi, 4012
    test eax, eax
    jz .error
    DBP 0, r12, r13
    DBP 1, [user + USER.id], [user + USER.id_len]
    DBCALL db_exec, sql_owned_request, 2
    test rax, rax
    jnz .internal
    mov rbx, [db_q + PGQ.first]
    mov edi, 4012
    test rbx, rbx
    jz .error
    KEEP_CELL XP.id, 0, rbx
    KEEP_CELL XP.owner, 1, rbx
    KEEP_CELL XP.name, 2, rbx
    mov qword [rsp + XP.all], 1
    mov rdi, rsp
    call send_export
    jmp .out
.internal:
    call api_internal
    jmp .out
.error:
    call api_error
.out:
    add rsp, XP_size
    pop r13
    pop r12
    pop rbx
    ret

; signed_in_id(): fill `user` when the request carries a good sign-in, and
; leave no reply behind when it does not
signed_in_id:
    sub rsp, 8
    mov qword [user + USER.id_len], 0
    call auth_require
    test eax, eax
    jnz .out
    mov qword [user + USER.id_len], 0
    mov qword [response + RES.status], 200
    mov qword [response + RES.ctype_len], 0
    mov qword [response + RES.body_len], 0
.out:
    add rsp, 8
    ret

; api_request_public_export(param, len): GET /api/file-request/:id/export
; The owner gets everything; visitors what they may see, if they are shown any.
FUNC api_request_public_export
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, XP_size
    mov r12, rdi
    mov r13, rsi
    mov edi, 3020
    cmp qword [st_features_file_requests], 0
    je .error
    RATE 10, 10, 1, 0, .out
    mov rdi, r12
    mov rsi, r13
    call storable
    mov edi, 4012
    test eax, eax
    jz .error
    call signed_in_id
    DBP 0, r12, r13
    DBCALL db_exec, sql_export_request, 1
    test rax, rax
    jnz .internal
    mov rbx, [db_q + PGQ.first]
    mov edi, 4012
    test rbx, rbx
    jz .error
    KEEP_CELL XP.id, 0, rbx
    KEEP_CELL XP.owner, 1, rbx
    KEEP_CELL XP.name, 2, rbx
    mov qword [rsp + XP.all], 0
    mov rdi, [user + USER.id]
    mov rsi, [user + USER.id_len]
    test rsi, rsi
    jz .visitor
    mov rdx, [rsp + XP.owner]
    mov rcx, [rsp + XP.owner + 8]
    call mem_eq_nocase
    test eax, eax
    jz .visitor
    mov qword [rsp + XP.all], 1
    jmp .send
.visitor:
    mov rax, [rbx + ROW_CELLS + 3 * CELL_SIZE]
    mov edi, 9001
    cmp byte [rax], 't'
    jne .error
    cmp qword [rbx + ROW_CELLS + 4 * CELL_SIZE + 8], 0
    je .send
    ; a token: the cookie, or the header, or ?token=
    mov rdi, [rsp + XP.id + 8]
    add rdi, 64
    call sb_new
    mov r14, rax
    mov rdi, rax
    SBL "zipline_file_request_"
    SBM [rsp + XP.id], [rsp + XP.id + 8]
    mov rdi, [r14 + SB.ptr]
    mov rsi, [r14 + SB.len]
    call get_cookie
    test rax, rax
    jz .header
    test rdx, rdx
    jnz .token
.header:
    lea rdi, [h_token]
    mov esi, h_token_len
    call http_header
    test rax, rax
    jz .query
    test rdx, rdx
    jnz .token
.query:
    lea rdi, [q_token]
    mov esi, q_token_len
    call query_get
.token:
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [type_file_request]
    mov ecx, type_file_request_len
    mov r8, [rsp + XP.id]
    mov r9, [rsp + XP.id + 8]
    call access_ok
    mov edi, 3004
    test eax, eax
    jz .error
.send:
    mov rdi, rsp
    call send_export
    jmp .out
.internal:
    call api_internal
    jmp .out
.error:
    call api_error
.out:
    add rsp, XP_size
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
