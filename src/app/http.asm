; What a request handler needs: the request's parts, scratch memory and replies.
; One request is handled at a time per process, so these are globals.

%include "macros.inc"
%include "structs.inc"
%include "http.inc"
%include "app.inc"

extern request, response, res_header
extern arena_alloc, sb_init, sb_put, sb_put_u64, sb_putc
extern mem_eq, mem_eq_nocase, pct_decode, json_escape, json_parse, json_write
extern body_read, body_left, json_get, trim

section .rodata
global type_json, type_json_len, type_text, type_text_len, type_html, type_html_len
type_json: db "application/json; charset=utf-8"
type_json_len equ $ - type_json
type_text: db "text/plain; charset=utf-8"
type_text_len equ $ - type_text
type_html: db "text/html; charset=utf-8"
type_html_len equ $ - type_html

LSTR h_location, "location"
LSTR p_api, "/api/"
LSTR h_content_type, "content-type"
LSTR mime_json, "application/json"

; code, message (src/lib/api/errors.ts)
%macro ERR 2
    %strlen %%n %2
    dw %1, %%n
    db %2
%endmacro
errors:
    ERR 1000, "Invalid request schema"
    ERR 1001, "Invalid upload options"
    ERR 1002, "Invalid partial upload"
    ERR 1003, "Partial upload token is invalid"
    ERR 1004, "Partial upload was not detected"
    ERR 1005, "Partial uploads only support one file field"
    ERR 1006, "File extension is not allowed"
    ERR 1007, "Invalid characters in filename"
    ERR 1008, "Invalid characters in original filename"
    ERR 1009, "Invalid filename"
    ERR 1010, "Unrecognized file mimetype"
    ERR 1011, "File already in folder"
    ERR 1012, "File not in folder"
    ERR 1013, "File ID is required"
    ERR 1014, "File with this name already exists"
    ERR 1015, "A folder cannot be its own parent"
    ERR 1016, "Cannot move folder into one of its descendants"
    ERR 1019, "Invalid action"
    ERR 1020, "Cannot PATCH without an action"
    ERR 1021, "Cannot delete current session, use log out instead."
    ERR 1022, "Invalid settings update"
    ERR 1023, "Invalid setup, no settings found. Run the setup process again before exporting data."
    ERR 1024, "Export is not completed"
    ERR 1025, "No files to export"
    ERR 1026, "No files found for the given request"
    ERR 1027, "No files were deleted."
    ERR 1028, "No files were updated."
    ERR 1029, "No ID provided"
    ERR 1030, "No providers to delete"
    ERR 1031, "Session not found in logged in sessions"
    ERR 1032, "Invalid tag specified"
    ERR 1033, "Cannot create tag with the same name"
    ERR 1034, "Tag name already exists"
    ERR 1035, "Invalid invite code"
    ERR 1036, "Invites aren't enabled"
    ERR 1037, "User registration is disabled"
    ERR 1038, "Username already exists"
    ERR 1039, "Username is taken"
    ERR 1040, "A user with this username already exists"
    ERR 1041, "Vanity already exists"
    ERR 1042, "Vanity already taken"
    ERR 1043, "You can't delete your last OAuth provider without a password"
    ERR 1044, "Invalid username or password"
    ERR 1045, "Invalid code"
    ERR 1046, "Missing WebAuthn challenge ID"
    ERR 1047, "Missing WebAuthn payload"
    ERR 1048, "Passkey registration timed out, try again later"
    ERR 1049, "Error verifying passkey registration"
    ERR 1050, "Could not verify passkey registration"
    ERR 1051, "Error verifying passkey authentication"
    ERR 1052, "Could not verify passkey authentication"
    ERR 1053, "You don't have TOTP enabled"
    ERR 1054, "TOTP is disabled"
    ERR 1055, "Password must be a string"
    ERR 1056, "The 'maxBytes' value is required"
    ERR 1057, "The 'maxFiles' value is required"
    ERR 1058, "From date must be before to date"
    ERR 1059, "From date must be in the past"
    ERR 1060, "Passkey has legacy registration data and cannot be used"
    ERR 1061, "Invalid multipart/form-data request"
    ERR 1062, "No files in multipart/form-data request"
    ERR 1063, "Already linked to this OAuth provider"
    ERR 1064, "Invalid OAuth state parameter"
    ERR 1065, "Invalid MIME type"
    ERR 1066, "Current password is incorrect"
    ERR 1067, "Current password is required to set a new password"
    ERR 1068, "Couldn't find current password for this account"
    ERR 1069, "TOTP is already enabled"
    ERR 1070, "You don't own this passkey"
    ERR 1073, "File request is closed"
    ERR 1074, "File request limit exceeded"
    ERR 1075, "File type is not accepted by this request"
    ERR 2000, "Invalid login session"
    ERR 2001, "Invalid token"
    ERR 2002, "Not logged in"
    ERR 2003, "OAuth provider is not configured (or misconfigured)"
    ERR 2004, "Invalid login steps (cookie relying on token)"
    ERR 3000, "Admin only"
    ERR 3001, "Metrics are disabled"
    ERR 3002, "Folder is not open"
    ERR 3003, "Parent folder does not belong to you"
    ERR 3004, "Password protected"
    ERR 3005, "Incorrect password"
    ERR 3006, "Target folder not found"
    ERR 3007, "You cannot assign this role"
    ERR 3008, "You cannot create this role"
    ERR 3009, "You cannot delete this user"
    ERR 3010, "You cannot delete yourself"
    ERR 3011, "You do not own this folder"
    ERR 3012, "Shortening this URL would exceed your quota of X URLs"
    ERR 3013, "You don't have permission to delete the selected files"
    ERR 3014, "You don't have permission to modify the selected files"
    ERR 3015, "Not super admin"
    ERR 3016, "OAuth registration is disabled"
    ERR 3017, "OAuth login is not allowed for this account"
    ERR 3018, "Invalid access token provided."
    ERR 3019, "You cannot modify this user"
    ERR 3020, "File requests are disabled"
    ERR 4000, "File not found"
    ERR 4001, "Folder not found"
    ERR 4002, "Folder or file not found"
    ERR 4003, "Folder or related records not found during deletion"
    ERR 4004, "Invite not found"
    ERR 4005, "Invite not found through ID or code"
    ERR 4006, "No files were moved."
    ERR 4007, "Parent folder not found"
    ERR 4008, "Target folder not found"
    ERR 4009, "User not found"
    ERR 4010, "No settings table found"
    ERR 4011, "Thumbnails task not found"
    ERR 4012, "File request not found"
    ERR 5000, "File size exceeds the configured limit"
    ERR 5001, "File is too large"
    ERR 5002, "Storage quota exceeded"
    ERR 6000, "Failed to delete invite"
    ERR 6001, "Failed to check for updates"
    ERR 6002, "Failed to rename file in datasource"
    ERR 6003, "There was an error during a healthcheck"
    ERR 6004, "Failed to fetch OAuth access token"
    ERR 6005, "No access token in OAuth response"
    ERR 6006, "No refresh token in OAuth response"
    ERR 6007, "Failed to fetch OAuth user"
    ERR 6008, "OAuth provider request failed"
    ERR 6009, "Couldn't create user via OAuth profile"
    ERR 6010, "The username is already taken by another account"
    ERR 9000, "Internal Server Error"      ; as upstream's catch-all handler
    ERR 9001, "Forbidden"
    ERR 9002, "Not found"
    ERR 9004, "Internal server error"
    ERR 9005, "Database operation failed"
    dw 0, 0

%define OVERRIDES_MAX 16

section .bss
global req_arena, req_query, req_query_len, body_override, status_override, error_extra
error_extra:    resq 2          ; (pointer, length): the next error's "issues"
status_override: resq 1        ; for the next error, instead of the code's own
; A dashboard form reuses the API handlers: these stand in for the request's
; JSON body and x-zipline-* headers.
body_override:  resq 2          ; pointer 0: the request's own body
override_count: resq 1
overrides:      resb OVERRIDES_MAX * HDR_size
req_arena:     resq 1           ; ARENA*
req_query:     resq 1           ; after '?', still encoded
req_query_len: resq 1

section .text

; ralloc(size) -> pointer. Only for sizes the client cannot inflate past the
; arena: running out traps, and the master replaces the worker.
FUNC ralloc
    mov rsi, rdi
    mov rdi, [req_arena]
    call arena_alloc
    test rax, rax
    js .full
    ret
.full:
    ud2

; sb_new(capacity) -> a string builder in the request arena
FUNC sb_new
    push rbx
    push r12
    sub rsp, 8
    mov r12, rdi
    lea rdi, [rdi + SB_size]
    call ralloc
    mov rbx, rax
    mov rdi, rax
    lea rsi, [rax + SB_size]
    mov rdx, r12
    call sb_init
    mov rax, rbx
    add rsp, 8
    pop r12
    pop rbx
    ret

; http_reset(): forget the last request's overrides
extern ds_reset

FUNC http_reset
    mov qword [status_override], 0
    mov qword [error_extra], 0
    mov qword [body_override], 0
    mov qword [override_count], 0
    jmp ds_reset                    ; copies the last request fetched from S3

; http_override(name, name_len, value, value_len): a header the handlers will
; see. The strings must live as long as the request.
FUNC http_override
    mov rax, [override_count]
    cmp rax, OVERRIDES_MAX
    jae .out
    inc qword [override_count]
    imul rax, rax, HDR_size
    lea r8, [overrides]
    add r8, rax
    mov [r8 + HDR.name_ptr], rdi
    mov [r8 + HDR.name_len], rsi
    mov [r8 + HDR.val_ptr], rdx
    mov [r8 + HDR.val_len], rcx
.out:
    ret

; http_header(name, len) -> rax = value | 0, rdx = length   (first one wins)
FUNC http_header
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov r12, rdi
    mov r13, rsi
    xor r14d, r14d
.override:
    cmp r14, [override_count]
    jae .real
    imul rbx, r14, HDR_size
    lea rax, [overrides]
    add rbx, rax
    mov rdi, [rbx + HDR.name_ptr]
    mov rsi, [rbx + HDR.name_len]
    mov rdx, r12
    mov rcx, r13
    call mem_eq_nocase
    test eax, eax
    jnz .found
    inc r14
    jmp .override
.real:
    xor r14d, r14d
.next:
    cmp r14, [request + REQ.header_count]
    jae .none
    imul rbx, r14, HDR_size
    lea rax, [request + REQ.headers]
    add rbx, rax
    mov rdi, [rbx + HDR.name_ptr]
    mov rsi, [rbx + HDR.name_len]
    mov rdx, r12
    mov rcx, r13
    call mem_eq_nocase
    test eax, eax
    jnz .found
    inc r14
    jmp .next
.found:
    mov rax, [rbx + HDR.val_ptr]
    mov rdx, [rbx + HDR.val_len]
    jmp .out
.none:
    xor eax, eax
    xor edx, edx
.out:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; form_get(data, data_len, name, name_len) -> rax = decoded value | 0, rdx
; application/x-www-form-urlencoded; the first field of that name counts.
FUNC form_get
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov rbx, rdi                ; cursor
    lea r12, [rdi + rsi]        ; end
    mov r13, rdx
    mov r14, rcx
.pair:
    cmp rbx, r12
    jae .none
    mov r15, rbx                ; end of this pair
.scan:
    cmp r15, r12
    jae .scanned
    cmp byte [r15], '&'
    je .scanned
    inc r15
    jmp .scan
.scanned:
    mov rbp, rbx                ; end of the name
.equals:
    cmp rbp, r15
    jae .named
    cmp byte [rbp], '='
    je .named
    inc rbp
    jmp .equals
.named:
    mov rdi, rbx
    mov rsi, rbp
    sub rsi, rbx
    mov rdx, r13
    mov rcx, r14
    call mem_eq
    test eax, eax
    jz .next_pair
    cmp rbp, r15
    je .have_value
    inc rbp                     ; past '='
.have_value:
    mov rdi, r15
    sub rdi, rbp
    inc rdi
    call ralloc
    mov rbx, rax
    mov rdi, rax
    mov rsi, rbp
    mov rdx, r15
    sub rdx, rbp
    mov ecx, 1
    call pct_decode
    test rax, rax
    js .none
    mov rdx, rax
    mov rax, rbx
    jmp .out
.next_pair:
    lea rbx, [r15 + 1]
    jmp .pair
.none:
    xor eax, eax
    xor edx, edx
.out:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; query_get(name, len) -> rax = value | 0, rdx
FUNC query_get
    mov rdx, rdi
    mov rcx, rsi
    mov rdi, [req_query]
    mov rsi, [req_query_len]
    jmp form_get

; reply(status, type, type_len, body, body_len)
FUNC reply
    mov [response + RES.status], rdi
    mov [response + RES.ctype_ptr], rsi
    mov [response + RES.ctype_len], rdx
    mov [response + RES.body_ptr], rcx
    mov [response + RES.body_len], r8
    ret

; reply_json / reply_text / reply_html(status, body, len)
%macro REPLY_TYPE 1
FUNC reply_%1
    mov r8, rdx
    mov rcx, rsi
    lea rsi, [type_%1]
    mov edx, type_%1_len
    jmp reply
%endmacro
REPLY_TYPE json
REPLY_TYPE text
REPLY_TYPE html

; reply_json_db(status, text, len): PostgreSQL's JSON, written out compactly
FUNC reply_json_db
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    cmp r13, 1 << 20            ; a long list is sent as PostgreSQL wrote it
    ja .as_is
    mov rdi, [req_arena]
    call json_parse
    test rax, rax
    js .as_is
    push rax
    lea rdi, [r13 + r13 + 64]
    call sb_new
    mov rdi, rax
    pop rsi
    push rax
    call json_write
    pop rax
    cmp qword [rax + SB.overflow], 0
    jne .as_is
    mov r12, [rax + SB.ptr]
    mov r13, [rax + SB.len]
.as_is:
    mov rdi, rbx
    mov rsi, r12
    mov rdx, r13
    call reply_json
    pop r13
    pop r12
    pop rbx
    ret

; api_error_msg(code, message, len)
;   {"error":"E<code>: <message>","code":<code>,"statusCode":<status>}
; The status follows ApiError.codeToHttpStatus. message 0 = the default.
FUNC api_error_msg
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi                ; code
    mov r12, rsi
    mov r13, rdx
    test r12, r12
    jnz .have_message
    lea rax, [errors]
.find:
    movzx ecx, word [rax]
    movzx edx, word [rax + 2]
    test ecx, ecx
    jz .unknown
    cmp rcx, rbx
    je .found
    lea rax, [rax + rdx + 4]
    jmp .find
.found:
    lea r12, [rax + 4]
    mov r13, rdx
    jmp .have_message
.unknown:
    lea r12, [rax]
    xor r13d, r13d
.have_message:
    mov r15d, 400               ; status
    cmp rbx, 9001
    jb .by_range
    mov r15d, 403
    je .status_known
    mov r15d, 404
    cmp rbx, 9002
    je .status_known
    mov r15d, 500
    jmp .status_known
.by_range:
    cmp rbx, 9000
    je .status_known
    mov r15d, 401
    cmp rbx, 3000
    jb .below_3000
    mov r15d, 403
    cmp rbx, 4000
    jb .status_known
    mov r15d, 404
    cmp rbx, 5000
    jb .status_known
    mov r15d, 413
    cmp rbx, 6000
    jb .status_known
    mov r15d, 500
    jmp .status_known
.below_3000:
    cmp rbx, 2000
    jae .status_known
    mov r15d, 400
.status_known:
    cmp qword [status_override], 0
    je .status_final
    mov r15, [status_override]
    mov qword [status_override], 0
.status_final:
    imul rdi, r13, 6
    add rdi, 128
    cmp qword [error_extra], 0
    je .room
    add rdi, [error_extra + 8]
.room:
    call sb_new
    mov r14, rax
    mov rdi, rax
    SBL `{"error":"E`
    mov rsi, rbx
    call sb_put_u64
    SBL ": "
    mov rsi, r12
    mov rdx, r13
    call json_escape
    SBL `","code":`
    mov rsi, rbx
    call sb_put_u64
    SBL `,"statusCode":`
    mov rsi, r15
    call sb_put_u64
    cmp qword [error_extra], 0
    je .closed
    SBL `,"issues":`
    SBM [error_extra], [error_extra + 8]
    mov qword [error_extra], 0
.closed:
    SBL "}"
    mov rdi, r15
    mov rsi, [r14 + SB.ptr]
    mov rdx, [r14 + SB.len]
    call reply_json
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; api_error(code): with the default message
FUNC api_error
    xor esi, esi
    xor edx, edx
    jmp api_error_msg

; api_internal(): upstream's answer to an unexpected failure
FUNC api_internal
    mov edi, 9000
    call api_error
    mov qword [response + RES.status], 500
    mov rsi, [response + RES.body_ptr]
    mov rdx, [response + RES.body_len]
    ; the body says 400 by the table: rewrite the last digits
    mov word [rsi + rdx - 4], "50"
    ret

; plain_error(status, message, len): {"error":"message","statusCode":status}
FUNC plain_error
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    imul rdi, r13, 6
    add rdi, 64
    call sb_new
    mov rdi, rax
    push rax
    SBL `{"error":"`
    mov rsi, r12
    mov rdx, r13
    call json_escape
    SBL `","statusCode":`
    mov rsi, rbx
    call sb_put_u64
    SBL "}"
    pop rax
    mov rdi, rbx
    mov rsi, [rax + SB.ptr]
    mov rdx, [rax + SB.len]
    call reply_json
    pop r13
    pop r12
    pop rbx
    ret

; reply_redirect(status, location, len)
FUNC reply_redirect
    push rbx
    mov rbx, rdi
    mov rcx, rdx
    mov rdx, rsi
    lea rdi, [h_location]
    mov esi, h_location_len
    call res_header
    mov [response + RES.status], rbx
    mov qword [response + RES.ctype_len], 0
    mov qword [response + RES.body_len], 0
    pop rbx
    ret

; not_found(): the API's JSON shape under /api/, plain text elsewhere
FUNC not_found
    push rbx
    cmp qword [request + REQ.path_len], p_api_len
    jb .plain
    mov rdi, [request + REQ.target_ptr]
    mov esi, p_api_len
    lea rdx, [p_api]
    mov ecx, p_api_len
    call mem_eq
    test eax, eax
    jz .plain
    mov rdi, [request + REQ.target_len]
    imul rdi, rdi, 6
    add rdi, 256
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBL `{"message":"Route `
    mov rsi, [request + REQ.method_ptr]     ; token characters only
    mov rdx, [request + REQ.method_len]
    call sb_put
    SBL ":"
    mov rsi, [request + REQ.target_ptr]
    mov rdx, [request + REQ.target_len]
    call json_escape
    SBL ` not found","error":"Not Found","statusCode":404}`
    mov edi, 404
    mov rsi, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    call reply_json
    pop rbx
    ret
.plain:
    mov edi, 404
    STRING rsi, edx, "Not Found"
    call reply_text
    pop rbx
    ret

; read_body(limit) -> rax = bytes, rdx = length | rax = 0 with the error replied
; The whole body, for the small JSON and form requests.
FUNC read_body
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov r12, [body_left]
    cmp r12, rdi
    ja .too_large
    lea rdi, [r12 + 16]
    call ralloc
    mov rbx, rax
    xor r13d, r13d
.read:
    cmp r13, r12
    jae .done
    lea rdi, [rbx + r13]
    mov rsi, r12
    sub rsi, r13
    call body_read
    test rax, rax
    jle .failed
    add r13, rax
    jmp .read
.done:
    mov byte [rbx + r13], 0
    mov rax, rbx
    mov rdx, r13
    jmp .out
.failed:
    mov edi, 400
    STRING rsi, edx, "Bad Request"
    call plain_error
    jmp .none
.too_large:
    mov edi, 413
    STRING rsi, edx, "Request body is too large"
    call plain_error
.none:
    xor eax, eax
    xor edx, edx
.out:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; content_type_is(type, len) -> 1 when the request's media type is this one
FUNC content_type_is
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    lea rdi, [h_content_type]
    mov esi, h_content_type_len
    call http_header
    xor r13d, r13d
    test rax, rax
    jz .out
    cmp rdx, r12
    jb .out
    je .compare
    cmp byte [rax + r12], ';'
    je .compare
    cmp byte [rax + r12], ' '
    jne .out
.compare:
    mov rdi, rax
    mov rsi, r12
    mov rdx, rbx
    mov rcx, r12
    call mem_eq_nocase
    mov r13d, eax
.out:
    mov eax, r13d
    pop r13
    pop r12
    pop rbx
    ret

; read_json() -> rax = the body's JSON object | 0 with the error replied
FUNC read_json
    push rbx
    mov rax, [body_override]
    test rax, rax
    jz .from_request
    mov rsi, rax
    mov rdx, [body_override + 8]
    jmp .parse
.from_request:
    lea rdi, [mime_json]
    mov esi, mime_json_len
    call content_type_is
    test eax, eax
    jnz .json
    cmp qword [body_left], 0
    je .schema
    mov edi, 415
    STRING rsi, edx, "Unsupported Media Type"
    call plain_error
    jmp .none
.json:
    cmp qword [body_left], 0
    jne .read
    mov edi, 400
    STRING rsi, edx, "Body cannot be empty when content-type is set to 'application/json'"
    call plain_error
    jmp .none
.read:
    mov edi, 1 << 20
    call read_body
    test rax, rax
    jz .none
    mov rsi, rax
.parse:
    mov rdi, [req_arena]
    call json_parse
    test rax, rax
    js .invalid
    cmp qword [rax + JSON.type], J_OBJECT
    jne .schema
    jmp .out
.invalid:
    cmp rax, -ENOMEM
    je .too_large
    mov edi, 400
    STRING rsi, edx, "Body is not valid JSON but content-type is set to 'application/json'"
    call plain_error
    jmp .none
.too_large:
    mov edi, 413
    STRING rsi, edx, "Request body is too large"
    call plain_error
    jmp .none
.schema:
    mov edi, 1000
    call api_error
.none:
    xor eax, eax
.out:
    pop rbx
    ret

; json_string(object, name, len) -> rax = bytes | 0 absent | -1 not a string
FUNC json_string
    sub rsp, 8
    call json_get
    add rsp, 8
    xor edx, edx
    test rax, rax
    jz .out
    cmp qword [rax + JSON.type], J_STRING
    jne .wrong
    mov rdx, [rax + JSON.len]
    mov rax, [rax + JSON.ptr]
.out:
    ret
.wrong:
    mov rax, -1
    ret

; json_trimmed(object, name, len) -> rax = trimmed bytes | 0 absent
;                                    | -1 not a string, or empty once trimmed
FUNC json_trimmed
    sub rsp, 8
    call json_string
    add rsp, 8
    cmp rax, 0
    je .out
    cmp rax, -1
    je .out
    mov rdi, rax
    mov rsi, rdx
    sub rsp, 8
    call trim
    add rsp, 8
    test rdx, rdx
    jnz .out
    mov rax, -1
.out:
    ret
