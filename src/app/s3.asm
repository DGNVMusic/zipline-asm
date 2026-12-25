; The S3 datasource (upstream's lib/datasource/S3.ts): signed requests over the
; HTTP client.
;
; The server serves and archives files from descriptors and paths, so an object
; is fetched into a temporary file first. ds_reset removes what the last request
; left behind.

%include "macros.inc"
%include "structs.inc"
%include "crypto.inc"
%include "client.inc"
%include "s3.inc"

extern hc_new, hc_connect, hc_request, hc_write, hc_response, hc_header, hc_read
extern net_error, net_error_len
extern sigv4_sign, sha256_desc, hash_init, hash_update, hash_final, hex_encode
extern sb_init, sb_put, sb_putc, sb_put_u64, sb_put_pad, fmt_u64, parse_u64
extern mem_copy, mem_eq, find_byte, time_now, time_civil, random_chars, ralloc
extern st_temp_dir
extern log_begin, log_msg, log_kv, log_kv_u64, log_end

%define URL_CAP     8192
%define PATH_CAP    4096
%define HEAD_CAP    6144
%define QUERY_CAP   4096
%define KEY_MAX     1024            ; S3's limit
%define IO_CAP      65536
%define REPLY_CAP   65536
%define XML_CAP     (4 << 20)       ; a page of a listing, or a list of parts
%define TIMEOUT     120
%define SINGLE_MAX  (25 << 20)      ; larger files go up in parts
%define PART_MIN    (5 << 20)
%define PARTS_MAX   10000

%define BODY_NONE   0
%define BODY_MEMORY 1
%define BODY_FILE   2

section .rodata
LSTR log_name, "s3"
LSTR m_get, "GET"
LSTR m_put, "PUT"
LSTR m_head, "HEAD"
LSTR m_post, "POST"
LSTR m_delete, "DELETE"
LSTR s_scheme, "://"
LSTR s_s3, "s3"
LSTR s_default_host, "https://s3."
LSTR s_amazon, ".amazonaws.com"
LSTR s_unsigned_query, "uploads="
LSTR h_content_length, "content-length"
LSTR h_etag, "etag"
LSTR t_contents, "<Contents>"
LSTR t_contents_end, "</Contents>"
LSTR t_key, "<Key>"
LSTR t_size, "<Size>"
LSTR t_truncated, "<IsTruncated>"
LSTR t_token, "<NextContinuationToken>"
LSTR t_upload_id, "<UploadId>"
LSTR t_error, "<Error>"
LSTR t_etag, "<ETag>"
LSTR t_code, "<Code>"
LSTR v_true, "true"
LSTR e_amp, "amp;"
LSTR e_lt, "lt;"
LSTR e_gt, "gt;"
LSTR e_quot, "quot;"
LSTR e_apos, "apos;"
LSTR m_failed, "a request to the bucket failed"
LSTR m_multipart, "multipart upload failed, retrying with a single request"
LSTR m_access, "there was an error while testing access, zipline will now exit"
LSTR k_action, "action"
LSTR k_key, "key"
LSTR k_status, "status"
LSTR k_code, "code"
LSTR k_reason, "reason"
LSTR s_temp_name, "/s3-"
LSTR s_check_suffix, "-zipline"

section .data
align 8
global ds_s3
ds_s3:          dq 0                ; 1 when files live in a bucket
global s3_access, s3_secret, s3_region, s3_bucket, s3_endpoint, s3_path_style, s3_subdir
s3_access:      dq 0, 0
s3_secret:      dq 0, 0
s3_region:      dq 0, 0
s3_bucket:      dq 0, 0
s3_endpoint:    dq 0, 0
s3_path_style:  dq 0
s3_subdir:      dq 0, 0

section .bss align=16
client:     resq 1
; the request being made
r_method:   resq 2
r_name:     resq 2                  ; the object, relative to the subdirectory
r_object:   resq 1                  ; 0: the bucket itself
r_query:    resq 2
r_type:     resq 2
r_copy:     resq 2
r_range:    resq 2
r_kind:     resq 1
r_body:     resq 2                  ; memory
r_fd:       resq 1                  ; file
r_offset:   resq 1
r_length:   resq 1
sig:        resb SIGV4_size
sb_url:     resb 32
sb_path:    resb 32
sb_host:    resb 32
sb_canon:   resb 32
sb_signed:  resb 32
sb_send:    resb 32
sb_query:   resb 32
sb_key:     resb 32
sb_extra:   resb 32
url:        resb URL_CAP
path:       resb PATH_CAP
host:       resb 1024
canon:      resb HEAD_CAP
signed:     resb 256
send:       resb HEAD_CAP
query:      resb QUERY_CAP
key:        resb KEY_MAX * 2        ; with the subdirectory
extra:      resb PATH_CAP           ; the copy source, or a range
dt:         resb DT_size
date:       resb 32
sb_date:    resb 32
payload:    resb 64
signature:  resb 64
digest:     resb 32
hashctx:    resb HASHCTX_size
io:         resb IO_CAP
reply:      resb REPLY_CAP
reply_len:  resq 1
xml:        resb XML_CAP
listed:     resb KEY_MAX * 2
token:      resb QUERY_CAP
token_len:  resq 1
upload_id:  resb 1024
upload_len: resq 1
etag:       resb 256
etag_len:   resq 1
statbuf:    resb 160
temp_next:  resq 1
temp_low:   resq 1
temp:       resb 4096
sb_temp:    resb 32
random:     resb 24

section .text

%macro SBL 1+
section .rodata
%%s: db %1
%%e:
section .text
    lea rsi, [%%s]
    mov edx, %%e - %%s
    call sb_put
%endmacro

; SBV sb_register_is_rdi, (pointer, length) at a label
%macro SBV 1
    mov rsi, [%1]
    mov rdx, [%1 + 8]
    call sb_put
%endmacro

%macro INIT 3
    lea rdi, [%1]
    lea rsi, [%2]
    mov edx, %3
    call sb_init
%endmacro

; encode(sb, ptr, len, keep_slash): the URI encoding signatures are made over.
; rdi survives.
encode:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov rbx, rsi
    lea r12, [rsi + rdx]
    mov r14, rcx
.next:
    cmp rbx, r12
    jae .out
    movzx r13d, byte [rbx]
    inc rbx
    mov eax, r13d
    cmp al, '-'
    je .keep
    cmp al, '.'
    je .keep
    cmp al, '_'
    je .keep
    cmp al, '~'
    je .keep
    cmp al, '/'
    jne .alnum
    test r14, r14
    jnz .keep
    jmp .escape
.alnum:
    lea ecx, [rax - '0']
    cmp ecx, 9
    jbe .keep
    or eax, 32
    sub eax, 'a'
    cmp eax, 25
    jbe .keep
.escape:
    mov esi, '%'
    call sb_putc
    mov esi, r13d
    shr esi, 4
    call .hex
    mov esi, r13d
    and esi, 15
    call .hex
    jmp .next
.keep:
    mov esi, r13d
    call sb_putc
    jmp .next
.out:
    add rsp, 8
    pop r14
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

; full_key(name, len): the subdirectory and the name, in `key`
full_key:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    INIT sb_key, key, KEY_MAX * 2
    lea rdi, [sb_key]
    mov rdx, [s3_subdir + 8]
    test rdx, rdx
    jz .name
    mov rsi, [s3_subdir]
    call sb_put
    mov rax, [s3_subdir]
    add rax, [s3_subdir + 8]
    cmp byte [rax - 1], '/'
    je .name
    mov esi, '/'
    call sb_putc
.name:
    mov rsi, rbx
    mov rdx, r12
    call sb_put
    add rsp, 8
    pop r12
    pop rbx
    ret

; ---------------------------------------------------------------- the request ---

; request(method, len, name, len): a fresh one for that object (name pointer 0
; for the bucket itself)
request:
    mov [r_method], rdi
    mov [r_method + 8], rsi
    mov [r_name], rdx
    mov [r_name + 8], rcx
    mov qword [r_object], 0
    test rdx, rdx
    jz .bucket
    mov qword [r_object], 1
.bucket:
    mov qword [r_query + 8], 0
    mov qword [r_type + 8], 0
    mov qword [r_copy + 8], 0
    mov qword [r_range + 8], 0
    mov qword [r_kind], BODY_NONE
    ret

%macro REQUEST 3                    ; method, name pointer, name length
    mov rdx, %2
    mov rcx, %3
    lea rdi, [%1]
    mov esi, %1_len
    call request
%endmacro

; hash_body() -> 0 | -errno: `payload`, the hex SHA-256 of what will be sent
hash_body:
    push rbx
    push r12
    sub rsp, 8
    lea rdi, [hashctx]
    lea rsi, [sha256_desc]
    call hash_init
    cmp qword [r_kind], BODY_MEMORY
    jne .file
    lea rdi, [hashctx]
    mov rsi, [r_body]
    mov rdx, [r_body + 8]
    call hash_update
    jmp .done
.file:
    cmp qword [r_kind], BODY_FILE
    jne .done
    xor ebx, ebx
.chunk:
    mov rdx, [r_length]
    sub rdx, rbx
    jz .done
    mov eax, IO_CAP
    cmp rdx, rax
    cmova rdx, rax
    mov rdi, [r_fd]
    lea rsi, [io]
    mov r10, [r_offset]
    add r10, rbx
    SYSCALL SYS_pread64
    test rax, rax
    js .out
    jz .short
    mov r12, rax
    lea rdi, [hashctx]
    lea rsi, [io]
    mov rdx, rax
    call hash_update
    add rbx, r12
    jmp .chunk
.short:
    mov rax, -EIO
    jmp .out
.done:
    lea rdi, [hashctx]
    lea rsi, [digest]
    call hash_final
    lea rdi, [payload]
    lea rsi, [digest]
    mov edx, 32
    call hex_encode
    xor eax, eax
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; now(): `date` = YYYYMMDDTHHMMSSZ
now:
    sub rsp, 8
    call time_now
    mov rdi, rax
    lea rsi, [dt]
    call time_civil
    INIT sb_date, date, 32
    lea rdi, [sb_date]
%macro PAD 2
    mov rsi, [dt + DT.%1]
    mov edx, %2
    call sb_put_pad
%endmacro
    PAD year, 4
    PAD month, 2
    PAD day, 2
    mov esi, 'T'
    call sb_putc
    PAD hour, 2
    PAD min, 2
    PAD sec, 2
    mov esi, 'Z'
    call sb_putc
    add rsp, 8
    ret

; address(): `url`, the canonical `path` and the `host` the client will send
address:
    push rbx
    push r12
    push r13
    push r14
    push r15
    INIT sb_url, url, URL_CAP
    INIT sb_path, path, PATH_CAP
    INIT sb_host, host, 1024
    mov r12, [s3_endpoint]
    mov r13, [s3_endpoint + 8]
    test r13, r13
    jnz .endpoint
    INIT sb_temp, temp, 512
    lea rdi, [sb_temp]
    lea rsi, [s_default_host]
    mov edx, s_default_host_len
    call sb_put
    SBV s3_region
    lea rsi, [s_amazon]
    mov edx, s_amazon_len
    call sb_put
    lea r12, [temp]
    mov r13, [sb_temp + SB.len]
.endpoint:
    ; scheme "://" authority [prefix]
    xor ebx, ebx
.scheme:
    lea rax, [rbx + 3]
    cmp rax, r13
    ja .bad
    cmp byte [r12 + rbx], ':'
    je .found
    inc rbx
    jmp .scheme
.found:
    add rbx, 3                      ; past "://"
    mov r14, rbx                    ; the authority starts here
.authority:
    cmp rbx, r13
    jae .split
    cmp byte [r12 + rbx], '/'
    je .split
    inc rbx
    jmp .authority
.split:
    mov r15, rbx                    ; and ends here
    lea rdi, [sb_url]
    mov rsi, r12
    mov rdx, r14
    call sb_put
    cmp qword [s3_path_style], 0
    jne .authority_url
    SBV s3_bucket
    mov esi, '.'
    call sb_putc
    lea rdi, [sb_host]
    SBV s3_bucket
    mov esi, '.'
    call sb_putc
.authority_url:
    lea rdi, [sb_url]
    lea rsi, [r12 + r14]
    mov rdx, r15
    sub rdx, r14
    call sb_put
    ; the client leaves a default port out of Host
    mov rbx, r15
    sub rbx, r14                    ; authority length
    lea rax, [r12 + r15]
    cmp byte [r12 + 4], 's'
    je .https
    cmp byte [r12 + 4], 'S'
    je .https
    cmp rbx, 3
    jb .host
    cmp word [rax - 3], ':8'
    jne .host
    cmp byte [rax - 1], '0'
    jne .host
    sub rbx, 3
    jmp .host
.https:
    cmp rbx, 4
    jb .host
    cmp dword [rax - 4], ':443'
    jne .host
    sub rbx, 4
.host:
    lea rdi, [sb_host]
    lea rsi, [r12 + r14]
    mov rdx, rbx
    call sb_put
    ; the path: the endpoint's prefix, the bucket, the key
    mov rbx, r13
    sub rbx, r15                    ; prefix length
    jz .bucket
    cmp byte [r12 + r13 - 1], '/'
    jne .prefix
    dec rbx
.prefix:
    lea rdi, [sb_path]
    lea rsi, [r12 + r15]
    mov rdx, rbx
    call sb_put
.bucket:
    lea rdi, [sb_path]
    cmp qword [s3_path_style], 0
    je .key
    mov esi, '/'
    call sb_putc
    mov rsi, [s3_bucket]
    mov rdx, [s3_bucket + 8]
    xor ecx, ecx
    call encode
.key:
    mov esi, '/'
    call sb_putc
    cmp qword [r_object], 0
    je .assemble
    mov rdi, [r_name]
    mov rsi, [r_name + 8]
    call full_key
    lea rdi, [sb_path]
    lea rsi, [key]
    mov rdx, [sb_key + SB.len]
    mov ecx, 1
    call encode
.assemble:
    lea rdi, [sb_url]
    lea rsi, [path]
    mov rdx, [sb_path + SB.len]
    call sb_put
    cmp qword [r_query + 8], 0
    je .done
    mov esi, '?'
    call sb_putc
    SBV r_query
.done:
    mov rax, [sb_url + SB.overflow]
    or rax, [sb_path + SB.overflow]
    jnz .bad
    xor eax, eax
    jmp .out
.bad:
    mov rax, -EINVAL
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; sign(): the canonical headers, the signature, and the headers to `send`
sign:
    sub rsp, 8
    INIT sb_canon, canon, HEAD_CAP
    INIT sb_signed, signed, 256
    INIT sb_send, send, HEAD_CAP
    ; CANON condition, "name", value pointer, value length: signed and sent
%macro HEADER 2                     ; "name", label of (pointer, length)
    lea rdi, [sb_canon]
    SBL %1, ":"
    SBV %2
    mov esi, 10
    call sb_putc
    lea rdi, [sb_signed]
    SBL %1, ";"
    lea rdi, [sb_send]
    SBL %1, ": "
    SBV %2
    SBL 13, 10
%endmacro
    cmp qword [r_type + 8], 0
    je .host
    HEADER "content-type", r_type
.host:
    lea rdi, [sb_canon]             ; the client writes Host itself
    SBL "host:"
    lea rsi, [host]
    mov rdx, [sb_host + SB.len]
    call sb_put
    mov esi, 10
    call sb_putc
    lea rdi, [sb_signed]
    SBL "host;"
    cmp qword [r_range + 8], 0
    je .content
    HEADER "range", r_range
.content:
    lea rdi, [sb_canon]
    SBL "x-amz-content-sha256:"
    lea rsi, [payload]
    mov edx, 64
    call sb_put
    mov esi, 10
    call sb_putc
    lea rdi, [sb_signed]
    SBL "x-amz-content-sha256;"
    lea rdi, [sb_send]
    SBL "x-amz-content-sha256: "
    lea rsi, [payload]
    mov edx, 64
    call sb_put
    SBL 13, 10
    cmp qword [r_copy + 8], 0
    je .date
    HEADER "x-amz-copy-source", r_copy
.date:
    lea rdi, [sb_canon]
    SBL "x-amz-date:"
    lea rsi, [date]
    mov edx, 16
    call sb_put
    mov esi, 10
    call sb_putc
    lea rdi, [sb_signed]
    SBL "x-amz-date"
    lea rdi, [sb_send]
    SBL "x-amz-date: "
    lea rsi, [date]
    mov edx, 16
    call sb_put
    SBL 13, 10

%macro SIG_PAIR 3                   ; field, pointer, length
    mov rax, %2
    mov [sig + SIGV4.%1], rax
    mov rax, %3
    mov [sig + SIGV4.%1_len], rax
%endmacro
    SIG_PAIR method, [r_method], [r_method + 8]
    lea rcx, [path]
    SIG_PAIR path, rcx, [sb_path + SB.len]
    SIG_PAIR query, [r_query], [r_query + 8]
    lea rcx, [canon]
    SIG_PAIR headers, rcx, [sb_canon + SB.len]
    lea rcx, [signed]
    SIG_PAIR signed, rcx, [sb_signed + SB.len]
    lea rcx, [payload]
    SIG_PAIR payload, rcx, 64
    lea rax, [date]
    mov [sig + SIGV4.date], rax
    SIG_PAIR region, [s3_region], [s3_region + 8]
    lea rcx, [s_s3]
    SIG_PAIR service, rcx, s_s3_len
    SIG_PAIR secret, [s3_secret], [s3_secret + 8]
    lea rdi, [sig]
    lea rsi, [signature]
    call sigv4_sign
    test rax, rax
    jnz .bad

    lea rdi, [sb_send]
    SBL "Authorization: AWS4-HMAC-SHA256 Credential="
    SBV s3_access
    mov esi, '/'
    call sb_putc
    lea rsi, [date]
    mov edx, 8
    call sb_put
    mov esi, '/'
    call sb_putc
    SBV s3_region
    SBL "/s3/aws4_request, SignedHeaders="
    lea rsi, [signed]
    mov rdx, [sb_signed + SB.len]
    call sb_put
    SBL ", Signature="
    lea rsi, [signature]
    mov edx, 64
    call sb_put
    SBL 13, 10
    mov rax, [sb_send + SB.overflow]
    or rax, [sb_canon + SB.overflow]
    jnz .bad
    xor eax, eax
    jmp .out
.bad:
    mov rax, -EINVAL
.out:
    add rsp, 8
    ret

; transfer() -> status | -errno: sign and send; the answer's head is read
transfer:
    push rbx
    push r12
    push r13
    cmp qword [client], 0
    jne .have_client
    call hc_new
    test rax, rax
    js .out
    mov [client], rax
.have_client:
    mov rbx, [client]
    call hash_body
    test rax, rax
    jnz .out
    call now
    call address
    test rax, rax
    jnz .out
    call sign
    test rax, rax
    jnz .out
    mov rdi, rbx
    lea rsi, [url]
    mov rdx, [sb_url + SB.len]
    mov ecx, TIMEOUT
    call hc_connect
    test rax, rax
    js .out
    ; the length of the body, -1 when the method has none
    mov r9, -1
    mov rax, [r_method]
    cmp byte [rax], 'P'             ; PUT and POST
    jne .head
    xor r9d, r9d
    cmp qword [r_kind], BODY_MEMORY
    jne .file_length
    mov r9, [r_body + 8]
.file_length:
    cmp qword [r_kind], BODY_FILE
    jne .head
    mov r9, [r_length]
.head:
    mov rdi, rbx
    mov rsi, [r_method]
    mov rdx, [r_method + 8]
    lea rcx, [send]
    mov r8, [sb_send + SB.len]
    call hc_request
    test rax, rax
    js .out
    cmp qword [r_kind], BODY_MEMORY
    jne .file
    mov rdi, rbx
    mov rsi, [r_body]
    mov rdx, [r_body + 8]
    call hc_write
    jmp .response                   ; a refusal may arrive before the body ends
.file:
    cmp qword [r_kind], BODY_FILE
    jne .response
    xor r12d, r12d
.chunk:
    mov rdx, [r_length]
    sub rdx, r12
    jz .response
    mov eax, IO_CAP
    cmp rdx, rax
    cmova rdx, rax
    mov rdi, [r_fd]
    lea rsi, [io]
    mov r10, [r_offset]
    add r10, r12
    SYSCALL SYS_pread64
    test rax, rax
    jle .response
    mov r13, rax
    mov rdi, rbx
    lea rsi, [io]
    mov rdx, rax
    call hc_write
    test rax, rax
    js .response
    add r12, r13
    jmp .chunk
.response:
    mov rdi, rbx
    call hc_response
.out:
    pop r13
    pop r12
    pop rbx
    ret

; read_reply(buffer, capacity) -> the length of the whole body | -errno
read_reply:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    xor ebx, ebx
.more:
    mov rdx, r13
    sub rdx, rbx
    jz .large
    lea rsi, [r12 + rbx]
    mov rdi, [client]
    call hc_read
    test rax, rax
    js .out
    jz .done
    add rbx, rax
    jmp .more
.large:
    mov rax, -E2BIG
    jmp .out
.done:
    mov rax, rbx
.out:
    pop r13
    pop r12
    pop rbx
    ret

; exchange() -> status | -errno: transfer, then the body into `reply`
exchange:
    push rbx
    sub rsp, 0
    mov qword [reply_len], 0
    call transfer
    mov rbx, rax
    test rax, rax
    js .out
    lea rdi, [reply]
    mov esi, REPLY_CAP
    call read_reply
    test rax, rax
    js .out_error
    mov [reply_len], rax
.out:
    mov rax, rbx
    pop rbx
    ret
.out_error:
    pop rbx
    ret

; seek(from, end, needle, len) -> rax = just past the first match | 0
seek:
    mov r8, rsi
    sub r8, rcx
.at:
    cmp rdi, r8
    ja .none
    xor eax, eax
.compare:
    cmp rax, rcx
    jae .found
    mov r9b, [rdi + rax]
    cmp r9b, [rdx + rax]
    jne .next
    inc rax
    jmp .compare
.next:
    inc rdi
    jmp .at
.found:
    lea rax, [rdi + rcx]
    ret
.none:
    xor eax, eax
    ret

%macro SEEK 3                       ; from, end, tag
    mov rdi, %1
    mov rsi, %2
    lea rdx, [%3]
    mov ecx, %3_len
    call seek
%endmacro

; inner(start, end, out, capacity) -> rax = the length of the text up to the
; next '<', with XML's escapes undone
inner:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    xor r15d, r15d
.next:
    cmp rbx, r12
    jae .out
    cmp r15, r14
    jae .out
    mov al, [rbx]
    cmp al, '<'
    je .out
    inc rbx
    cmp al, '&'
    jne .put
%macro ENTITY 2
    mov rax, r12
    sub rax, rbx
    cmp rax, %1_len
    jb %%no
    mov rdi, rbx
    mov esi, %1_len
    lea rdx, [%1]
    mov ecx, %1_len
    call mem_eq
    test eax, eax
    jz %%no
    add rbx, %1_len
    mov al, %2
    jmp .put
%%no:
%endmacro
    ENTITY e_amp, '&'
    ENTITY e_lt, '<'
    ENTITY e_gt, '>'
    ENTITY e_quot, '"'
    ENTITY e_apos, "'"
    ; &#N; and &#xH; for control characters and the like
    mov al, '&'
    cmp rbx, r12
    jae .put
    cmp byte [rbx], '#'
    jne .put
    inc rbx
    xor ecx, ecx
    mov r8d, 10
    cmp rbx, r12
    jae .number
    cmp byte [rbx], 'x'
    jne .digit
    mov r8d, 16
    inc rbx
.digit:
    cmp rbx, r12
    jae .number
    movzx eax, byte [rbx]
    inc rbx
    cmp al, ';'
    je .number
    sub eax, '0'
    cmp eax, 9
    jbe .add
    add eax, '0'
    or eax, 32
    sub eax, 'a' - 10
.add:
    imul ecx, r8d
    add ecx, eax
    jmp .digit
.number:
    mov al, cl
.put:
    mov [r13 + r15], al
    inc r15
    jmp .next
.out:
    mov rax, r15
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; report(action, len, status): log what went wrong -> -ENOENT for a missing
; object, else -EREMOTEIO
report:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov edi, 2
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    lea rdi, [m_failed]
    mov esi, m_failed_len
    call log_msg
    lea rdi, [k_action]
    mov esi, k_action_len
    mov rdx, rbx
    mov rcx, r12
    call log_kv
    cmp qword [r_object], 0
    je .status
    lea rdi, [k_key]
    mov esi, k_key_len
    mov rdx, [r_name]
    mov rcx, [r_name + 8]
    call log_kv
.status:
    test r13, r13
    js .transport
    lea rdi, [k_status]
    mov esi, k_status_len
    mov rdx, r13
    call log_kv_u64
    lea rax, [reply]
    mov rbx, rax
    add rax, [reply_len]
    mov r12, rax
    SEEK rbx, r12, t_code
    test rax, rax
    jz .end
    mov rdi, rax
    mov rsi, r12
    lea rdx, [etag]
    mov ecx, 255
    call inner
    lea rdi, [k_code]
    mov esi, k_code_len
    lea rdx, [etag]
    mov rcx, rax
    call log_kv
    jmp .end
.transport:
    lea rdi, [k_reason]
    mov esi, k_reason_len
    mov rdx, [net_error]
    mov rcx, [net_error_len]
    call log_kv
.end:
    call log_end
    mov rax, -ENOENT
    cmp r13, 404
    je .out
    mov rax, -EREMOTEIO
.out:
    pop r13
    pop r12
    pop rbx
    ret

%macro REPORT 1                     ; action literal; the status is in rax
    mov rdx, rax
section .rodata
%%s: db %1
%%e:
section .text
    lea rdi, [%%s]
    mov esi, %%e - %%s
    call report
%endmacro

; ------------------------------------------------------------------ objects ----

; put_body(name, len, type, len) -> 0 | -errno: r_kind and its fields are set
; by the caller after request()
put_request:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdx
    mov r12, rcx
    mov rdx, rdi
    mov rcx, rsi
    lea rdi, [m_put]
    mov esi, m_put_len
    call request
    mov [r_type], rbx
    mov [r_type + 8], r12
    add rsp, 8
    pop r12
    pop rbx
    ret

; finish_put() -> 0 | -errno
finish_put:
    sub rsp, 8
    call exchange
    cmp rax, 200
    jne .failed
    xor eax, eax
    jmp .out
.failed:
    REPORT "putting object"
.out:
    add rsp, 8
    ret

; upload_query(part or 0): partNumber=N&uploadId=.. in `query`
upload_query:
    push rbx
    mov rbx, rdi
    INIT sb_query, query, QUERY_CAP
    lea rdi, [sb_query]
    test rbx, rbx
    jz .id
    SBL "partNumber="
    mov rsi, rbx
    call sb_put_u64
    mov esi, '&'
    call sb_putc
.id:
    SBL "uploadId="
    lea rsi, [upload_id]
    mov rdx, [upload_len]
    xor ecx, ecx
    call encode
    lea rax, [query]
    mov [r_query], rax
    mov rax, [sb_query + SB.len]
    mov [r_query + 8], rax
    pop rbx
    ret

; multipart(name, len, type, len) -> 0 | -errno: r_fd and r_length describe the
; file
multipart:
    push rbx
    push r12
    push r13
    push r14
    push r15
    push rbp
    sub rsp, 40                     ; [0] type, [8] its length, [24] part
    mov r12, rdi
    mov r13, rsi
    mov [rsp], rdx
    mov [rsp + 8], rcx
    mov r14, [r_length]             ; the file's size
    mov r15, [r_fd]

    lea rdi, [m_post]
    mov esi, m_post_len
    mov rdx, r12
    mov rcx, r13
    call request
    mov rax, [rsp]
    mov [r_type], rax
    mov rax, [rsp + 8]
    mov [r_type + 8], rax
    lea rax, [s_unsigned_query]
    mov [r_query], rax
    mov qword [r_query + 8], s_unsigned_query_len
    call exchange
    cmp rax, 200
    jne .failed_start
    lea rbx, [reply]
    mov rbp, rbx
    add rbp, [reply_len]
    SEEK rbx, rbp, t_upload_id
    test rax, rax
    jz .failed_start_reply
    mov rdi, rax
    mov rsi, rbp
    lea rdx, [upload_id]
    mov ecx, 1023
    call inner
    test rax, rax
    jz .failed_start_reply
    mov [upload_len], rax

    ; parts of 5 MiB, larger when there would be too many
    mov rax, r14
    add rax, PARTS_MAX - 1
    xor edx, edx
    mov ecx, PARTS_MAX
    div rcx
    mov ecx, PART_MIN
    cmp rax, rcx
    cmovb rax, rcx
    mov rbp, rax                    ; part size
    INIT sb_extra, xml, XML_CAP
    lea rdi, [sb_extra]
    SBL "<CompleteMultipartUpload>"
    xor ebx, ebx                    ; offset
    mov qword [rsp + 24], 0         ; part number
.part:
    cmp rbx, r14
    jae .complete
    inc qword [rsp + 24]
    lea rdi, [m_put]
    mov esi, m_put_len
    mov rdx, r12
    mov rcx, r13
    call request
    mov rdi, [rsp + 24]
    call upload_query
    mov qword [r_kind], BODY_FILE
    mov [r_fd], r15
    mov [r_offset], rbx
    mov rax, r14
    sub rax, rbx
    cmp rax, rbp
    cmova rax, rbp
    mov [r_length], rax
    add rbx, rax
    call exchange
    cmp rax, 200
    jne .failed_part
    mov rdi, [client]
    lea rsi, [h_etag]
    mov edx, h_etag_len
    call hc_header
    test rax, rax
    jz .failed_part_reply
    cmp rdx, 255
    ja .failed_part_reply
    mov [etag_len], rdx
    lea rdi, [etag]
    mov rsi, rax
    call mem_copy
    lea rdi, [sb_extra]
    SBL "<Part><PartNumber>"
    mov rsi, [rsp + 24]
    call sb_put_u64
    SBL "</PartNumber><ETag>"
    lea rsi, [etag]
    mov rdx, [etag_len]
    call sb_put
    SBL "</ETag></Part>"
    jmp .part

.complete:
    lea rdi, [sb_extra]
    SBL "</CompleteMultipartUpload>"
    lea rdi, [m_post]
    mov esi, m_post_len
    mov rdx, r12
    mov rcx, r13
    call request
    xor edi, edi
    call upload_query
    mov qword [r_kind], BODY_MEMORY
    lea rax, [xml]
    mov [r_body], rax
    mov rax, [sb_extra + SB.len]
    mov [r_body + 8], rax
    call exchange
    cmp rax, 200
    jne .failed_part
    ; a 200 can still carry an error
    lea rbx, [reply]
    mov rbp, rbx
    add rbp, [reply_len]
    SEEK rbx, rbp, t_error
    test rax, rax
    jnz .failed_part_reply
    xor eax, eax
    jmp .out

.failed_part_reply:
    mov eax, 200
.failed_part:
    REPORT "multipart upload"
    lea rdi, [m_delete]             ; abort it
    mov esi, m_delete_len
    mov rdx, r12
    mov rcx, r13
    mov rbx, rax
    call request
    xor edi, edi
    call upload_query
    call exchange
    mov rax, rbx
    jmp .out
.failed_start_reply:
    mov eax, 200
.failed_start:
    REPORT "starting a multipart upload"
.out:
    mov [r_fd], r15
    mov [r_length], r14
    add rsp, 40
    pop rbp
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ds_put(path, name, len, type, len) -> 0 | -errno: store the file at the C path
FUNC ds_put
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    mov r15, r8
    mov rsi, rdi
    mov edi, AT_FDCWD
    mov edx, O_RDONLY | O_CLOEXEC
    xor r10d, r10d
    SYSCALL SYS_openat
    test rax, rax
    js .out
    mov rbx, rax
    mov rdi, rax
    lea rsi, [statbuf]
    SYSCALL SYS_fstat
    test rax, rax
    js .close
    mov rax, [statbuf + 48]         ; st_size
    mov [r_length], rax
    mov [r_fd], rbx
    cmp rax, SINGLE_MAX
    jbe .single
    mov rdi, r12
    mov rsi, r13
    mov rdx, r14
    mov rcx, r15
    call multipart
    test rax, rax
    jz .close
    mov edi, 1
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    lea rdi, [m_multipart]
    mov esi, m_multipart_len
    call log_msg
    call log_end
.single:
    mov rdi, r12
    mov rsi, r13
    mov rdx, r14
    mov rcx, r15
    call put_request
    mov qword [r_kind], BODY_FILE
    mov [r_fd], rbx
    mov qword [r_offset], 0
    mov rax, [statbuf + 48]
    mov [r_length], rax
    call finish_put
.close:
    mov r12, rax
    mov rdi, rbx
    SYSCALL SYS_close
    mov rax, r12
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ds_size(name, len) -> the object's size | -errno
FUNC ds_size
    push rbx
    REQUEST m_head, rdi, rsi
    call exchange
    cmp rax, 200
    jne .failed
    mov rdi, [client]
    lea rsi, [h_content_length]
    mov edx, h_content_length_len
    call hc_header
    test rax, rax
    jz .unknown
    mov rdi, rax
    mov rsi, rdx
    call parse_u64
    test rax, rax
    js .unknown
    jmp .out
.unknown:
    mov eax, 200
.failed:
    cmp rax, 404                    ; missing is an answer, not a failure
    je .missing
    REPORT "getting object size"
    jmp .out
.missing:
    mov rax, -ENOENT
.out:
    pop rbx
    ret

; temp_path(): the next temporary file's C path in `temp`
temp_path:
    sub rsp, 8
    INIT sb_temp, temp, 4095
    lea rdi, [sb_temp]
    SBV st_temp_dir
    SBL "/s3-"
    push rdi
    push rdi
    SYSCALL SYS_getpid
    pop rdi
    pop rdi
    mov rsi, rax
    call sb_put_u64
    mov esi, '-'
    call sb_putc
    mov rsi, [temp_next]
    inc qword [temp_next]
    call sb_put_u64
    mov rax, [sb_temp + SB.len]
    lea rcx, [temp]
    mov byte [rcx + rax], 0
    add rsp, 8
    ret

; download(name, len, first, count) -> a descriptor on a temporary file with the
; object (count 0: all of it) | -errno. The file is at `temp`.
download:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15, rcx
    REQUEST m_get, r12, r13
    test r15, r15
    jz .send
    INIT sb_temp, extra, 128
    lea rdi, [sb_temp]
    SBL "bytes="
    mov rsi, r14
    call sb_put_u64
    mov esi, '-'
    call sb_putc
    lea rsi, [r14 + r15 - 1]
    call sb_put_u64
    lea rax, [extra]
    mov [r_range], rax
    mov rax, [sb_temp + SB.len]
    mov [r_range + 8], rax
.send:
    mov qword [reply_len], 0
    call transfer
    mov rbx, rax
    mov rcx, 200
    test r15, r15
    jz .expected
    mov rcx, 206
.expected:
    cmp rax, rcx
    jne .refused
    call temp_path
    mov edi, AT_FDCWD
    lea rsi, [temp]
    mov edx, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC
    mov r10d, 0o600
    SYSCALL SYS_openat
    test rax, rax
    js .out
    mov rbx, rax                    ; the file
    xor r12d, r12d                  ; bytes written
.more:
    mov rdi, [client]
    lea rsi, [io]
    mov edx, IO_CAP
    call hc_read
    test rax, rax
    js .broken
    jz .complete
    mov r13, rax
    add r12, rax
    lea r14, [io]
.write:
    mov rdi, rbx
    mov rsi, r14
    mov rdx, r13
    SYSCALL SYS_write
    cmp rax, -EINTR
    je .write
    test rax, rax
    jle .broken
    add r14, rax
    sub r13, rax
    jnz .write
    jmp .more
.complete:
    test r15, r15
    jz .done
    cmp r12, r15
    jne .broken
.done:
    mov rax, rbx
    jmp .out
.broken:
    mov rdi, rbx
    SYSCALL SYS_close
    mov edi, AT_FDCWD
    lea rsi, [temp]
    xor edx, edx
    SYSCALL SYS_unlinkat
    mov rax, -1                     ; a transport failure
    REPORT "getting object"
    jmp .out
.refused:
    test rax, rax
    js .report
    lea rdi, [reply]                ; the error document
    mov esi, REPLY_CAP
    call read_reply
    test rax, rax
    js .no_reply
    mov [reply_len], rax
.no_reply:
    mov rax, rbx
.report:
    REPORT "getting object"
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ds_open_range(name, len, first, count) -> a descriptor on those bytes, from
; offset 0 of it (count 0: the whole object) | -errno
FUNC ds_open_range
    push rbx
    call download
    test rax, rax
    js .out
    mov rbx, rax
    mov edi, AT_FDCWD               ; nothing but the descriptor keeps it
    lea rsi, [temp]
    xor edx, edx
    SYSCALL SYS_unlinkat
    mov rax, rbx
.out:
    pop rbx
    ret

; ds_path(name, len) -> the C path of a temporary copy | 0. It lasts until
; ds_reset.
FUNC ds_path
    push rbx
    push r12
    sub rsp, 8
    xor edx, edx
    xor ecx, ecx
    call download
    test rax, rax
    js .none
    mov rdi, rax
    SYSCALL SYS_close
    mov rbx, [sb_temp + SB.len]
    lea rdi, [rbx + 1]
    call ralloc
    mov r12, rax
    mov rdi, rax
    lea rsi, [temp]
    lea rdx, [rbx + 1]
    call mem_copy
    mov rax, r12
    jmp .out
.none:
    xor eax, eax
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; ds_reset(): remove the temporary copies of the request that is over
FUNC ds_reset
    push rbx
    mov rbx, [temp_low]
.next:
    cmp rbx, [temp_next]
    jae .done
    mov rax, [temp_next]
    mov [temp_low], rax             ; temp_path counts from temp_next
    push rax
    push rax
    mov [temp_next], rbx
    call temp_path
    pop rax
    pop rax
    mov [temp_next], rax
    mov edi, AT_FDCWD
    lea rsi, [temp]
    xor edx, edx
    SYSCALL SYS_unlinkat
    inc rbx
    jmp .next
.done:
    mov rax, [temp_next]
    mov [temp_low], rax
    pop rbx
    ret

; ds_delete(name, len) -> 0 | -errno; a missing object is deleted already
FUNC ds_delete
    sub rsp, 8
    REQUEST m_delete, rdi, rsi
    call exchange
    cmp rax, 204
    je .done
    cmp rax, 200
    je .done
    cmp rax, 404
    je .done
    REPORT "deleting object"
    jmp .out
.done:
    xor eax, eax
.out:
    add rsp, 8
    ret

; ds_rename(from, len, to, len) -> 0 | -errno, never overwriting
FUNC ds_rename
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
    call ds_size
    test rax, rax
    jns .exists
    cmp rax, -ENOENT
    jne .out

    ; x-amz-copy-source: bucket/key, each part encoded
    mov rdi, rbx
    mov rsi, r12
    call full_key
    INIT sb_extra, extra, PATH_CAP
    lea rdi, [sb_extra]
    mov rsi, [s3_bucket]
    mov rdx, [s3_bucket + 8]
    xor ecx, ecx
    call encode
    mov esi, '/'
    call sb_putc
    lea rsi, [key]
    mov rdx, [sb_key + SB.len]
    mov ecx, 1
    call encode
    REQUEST m_put, r13, r14
    lea rax, [extra]
    mov [r_copy], rax
    mov rax, [sb_extra + SB.len]
    mov [r_copy + 8], rax
    call exchange
    cmp rax, 200
    jne .failed
    lea r13, [reply]
    mov r14, r13
    add r14, [reply_len]
    SEEK r13, r14, t_etag
    test rax, rax
    jz .failed_reply
    mov rdi, rbx
    mov rsi, r12
    call ds_delete
    jmp .out
.failed_reply:
    mov eax, 200
.failed:
    REPORT "copying object"
    jmp .out
.exists:
    mov rax, -EEXIST
.out:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ds_list(prefix, len, routine, argument, flat) -> 0 | -errno
; routine(name, len, argument, size) for each object under the prefix. With
; flat 0 and no subdirectory, keys with a '/' are left out, as upstream lists.
; routine may delete what it is given.
FUNC ds_list
    push rbx
    push r12
    push r13
    push r14
    push r15
    push rbp
    sub rsp, 72                     ; [0] prefix, [8] len, [16] routine,
    mov [rsp], rdi                  ; [24] argument, [32] flat, [40] page end,
    mov [rsp + 8], rsi              ; [48] truncated, [56] key prefix length
    mov [rsp + 16], rdx
    mov [rsp + 24], rcx
    mov [rsp + 32], r8
    mov qword [token_len], 0
.page:
    ; the storage prefix, then the caller's
    mov rdi, [rsp]
    mov rsi, [rsp + 8]
    call full_key
    mov rax, [sb_key + SB.len]
    sub rax, [rsp + 8]
    mov [rsp + 56], rax
    INIT sb_query, query, QUERY_CAP
    lea rdi, [sb_query]
    cmp qword [token_len], 0
    je .delimiter
    SBL "continuation-token="
    lea rsi, [token]
    mov rdx, [token_len]
    xor ecx, ecx
    call encode
    mov esi, '&'
    call sb_putc
.delimiter:
    cmp qword [rsp + 32], 0
    jne .type
    cmp qword [s3_subdir + 8], 0
    jne .type
    SBL "delimiter=%2F&"
.type:
    SBL "list-type=2&prefix="
    lea rsi, [key]
    mov rdx, [sb_key + SB.len]
    xor ecx, ecx
    call encode
    lea rdi, [m_get]
    mov esi, m_get_len
    xor edx, edx
    xor ecx, ecx
    call request
    lea rax, [query]
    mov [r_query], rax
    mov rax, [sb_query + SB.len]
    mov [r_query + 8], rax
    mov qword [reply_len], 0
    call transfer
    cmp rax, 200
    jne .failed
    lea rdi, [xml]
    mov esi, XML_CAP
    call read_reply
    test rax, rax
    js .failed
    lea rbx, [xml]                  ; cursor
    lea rcx, [rbx + rax]
    mov [rsp + 40], rcx
    ; whether there is more, read before routine reuses the request buffers
    mov qword [rsp + 48], 0
    mov qword [token_len], 0
    SEEK rbx, [rsp + 40], t_truncated
    test rax, rax
    jz .contents
    cmp dword [rax], 'true'
    jne .contents
    mov qword [rsp + 48], 1
    SEEK rbx, [rsp + 40], t_token
    test rax, rax
    jz .invalid
    mov rdi, rax
    mov rsi, [rsp + 40]
    lea rdx, [token]
    mov ecx, 1024
    call inner
    test rax, rax
    jz .invalid
    mov [token_len], rax
.contents:
    SEEK rbx, [rsp + 40], t_contents
    test rax, rax
    jz .paged
    mov r12, rax                    ; inside one <Contents>
    SEEK r12, [rsp + 40], t_contents_end
    test rax, rax
    jz .invalid
    mov rbx, rax                    ; past it
    mov r13, rax
    SEEK r12, r13, t_key
    test rax, rax
    jz .invalid
    mov rdi, rax
    mov rsi, r13
    lea rdx, [listed]
    mov ecx, KEY_MAX * 2
    call inner
    mov r14, rax                    ; key length
    SEEK r12, r13, t_size
    test rax, rax
    jz .invalid
    mov r15, rax
    mov rbp, rax
.digits:
    cmp byte [rbp], '<'
    je .sized
    inc rbp
    jmp .digits
.sized:
    mov rdi, r15
    mov rsi, rbp
    sub rsi, r15
    call parse_u64
    test rax, rax
    js .invalid
    mov r15, rax                    ; size
    ; every key starts with the storage prefix
    mov rbp, [rsp + 56]
    cmp r14, rbp
    jb .invalid
    lea rdi, [listed]
    mov rsi, rbp
    lea rdx, [key]
    mov rcx, rbp
    call mem_eq
    test eax, eax
    jz .invalid
    lea rdi, [listed]
    add rdi, rbp
    mov rsi, r14
    sub rsi, rbp
    mov rdx, [rsp + 24]
    mov rcx, r15
    call [rsp + 16]
    ; `key` may have been rewritten by the routine
    mov rdi, [rsp]
    mov rsi, [rsp + 8]
    call full_key
    jmp .contents
.paged:
    cmp qword [rsp + 48], 0
    jne .page
    xor eax, eax
    jmp .out
.invalid:
    mov eax, 200
.failed:
    mov qword [r_object], 0
    REPORT "listing objects"
.out:
    add rsp, 72
    pop rbp
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; add_size(name, len, total, size)
add_size:
    add [rdx], rcx
    ret

; ds_total() -> the bytes under the subdirectory | -errno
FUNC ds_total
    sub rsp, 24
    mov qword [rsp], 0
    xor edi, edi
    xor esi, esi
    lea rdx, [add_size]
    mov rcx, rsp
    mov r8d, 1
    call ds_list
    test rax, rax
    js .out
    mov rax, [rsp]
.out:
    add rsp, 24
    ret

; ds_check() -> 0 | -errno: write, read and delete an object, as upstream does at
; start-up
FUNC ds_check
    push rbx
    lea rdi, [random]
    mov esi, 10
    call random_chars
    test rax, rax
    jnz .failed
    lea rax, [random + 10]
    mov rcx, [s_check_suffix]
    mov [rax], rcx
    lea rdi, [random]
    mov esi, 10 + s_check_suffix_len
    xor edx, edx
    xor ecx, ecx
    call put_request
    mov qword [r_kind], BODY_MEMORY
    lea rax, [random]
    mov [r_body], rax
    mov qword [r_body + 8], 10
    call finish_put
    test rax, rax
    jnz .failed
    lea rdi, [random]
    mov esi, 10 + s_check_suffix_len
    xor edx, edx
    xor ecx, ecx
    call ds_open_range
    test rax, rax
    js .failed
    mov rdi, rax
    SYSCALL SYS_close
    lea rdi, [random]
    mov esi, 10 + s_check_suffix_len
    call ds_delete
    test rax, rax
    jz .out
.failed:
    mov rbx, rax
    mov edi, 2
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    lea rdi, [m_access]
    mov esi, m_access_len
    call log_msg
    call log_end
    mov rax, rbx
.out:
    pop rbx
    ret
