; POST /api/upload (src/server/routes/api/upload/index.ts and
; src/lib/uploader/parseHeaders.ts).

%include "macros.inc"
%include "structs.inc"
%include "db.inc"
%include "app.inc"

extern auth_require, user, reply
extern http_header, content_type_is, ralloc, sb_new, reply_json
extern api_error, api_error_msg, api_internal
extern sb_put, sb_putc, sb_put_u64, sb_put_pad, json_escape
extern mem_eq, mem_eq_nocase, mem_copy, parse_u64, trim, pct_decode, pct_encode
extern parse_duration, parse_iso_date, parse_size, random_below, random_chars
extern make_cuid, time_now_ms, time_fmt_iso, fmt_u64
extern sanitize_filename, get_extension, stem_len, normalize_mime, mime_guess
extern format_name
extern mp_open, mp_data, mp_next, mp_filename, mp_type, mp_is_file, mp_name
extern mp_sink, http_override, write_all
extern password_hash
extern db_exec, db_text, db_script, db_q, db_params
extern log_begin, log_msg, log_kv, log_kv_u64, log_end
extern st_max_file_size, st_default_expiration, st_max_expiration
extern st_default_format, st_disabled_types, st_disabled_default, st_disabled_ext
extern st_assume_mimetypes, st_max_files, st_extensionless, st_files_route
extern st_urls_route, st_temp_dir, st_datasource_dir, st_return_https
extern st_default_domain

%define FILES_CAP   1000        ; per request
%define NAME_BYTES  255
%define MAX_INT32   0x7fffffff
%define ATTEMPTS    1000
%define DOMAIN_MAX  1024        ; a longer Host header is not one
%define TEXT_MAX    (4 << 20)   ; a text typed into the dashboard
%define FIELD_MAX   1024

struc FILE
    .filename resq 2            ; as sent
    .declared resq 2            ; the part's Content-Type
    .size     resq 1
    .tmp      resq 1            ; C path, 0 once it has been moved away
    .ext      resq 2
    .mime     resq 2
    .orig     resq 2
    .name     resq 2            ; the stored name
    .id       resq 1            ; 24 characters
    .assumed  resq 1
    .inserted resq 1
    .stored   resq 1
endstruc

section .rodata
LSTR log_name, "upload"
LSTR msg_uploaded, "file uploaded"
LSTR msg_compress, "image compression is not implemented yet, using the original"
LSTR msg_orphan, "could not remove the record of a file that was not stored"
LSTR msg_store, "could not store the file"
LSTR k_name, "name"
LSTR k_user, "user"
LSTR k_size, "size"
LSTR h_auth, "authorization"
LSTR h_request, "x-zipline-file-request"
LSTR h_type, "content-type"
LSTR h_host, "host"
LSTR h_range, "content-range"
LSTR h_deletes, "x-zipline-deletes-at"
LSTR h_format, "x-zipline-format"
LSTR h_ctype_opt, "x-zipline-image-compression-type"
LSTR h_cpercent, "x-zipline-image-compression-percent"
LSTR h_password, "x-zipline-password"
LSTR h_views, "x-zipline-max-views"
LSTR h_nojson, "x-zipline-no-json"
LSTR h_original, "x-zipline-original-name"
LSTR h_extless, "x-zipline-extensionless"
LSTR h_preview, "x-zipline-discord-preview-mode"
LSTR h_embed, "x-zipline-discord-component-embed"
LSTR h_folder, "x-zipline-folder"
LSTR h_filename, "x-zipline-filename"
LSTR h_extension, "x-zipline-file-extension"
LSTR h_domain, "x-zipline-domain"
LSTR v_never, "never"
LSTR v_date, "date="
LSTR v_true, "true"
LSTR v_components, "components"
LSTR v_none, "none"
LSTR v_random, "random"
LSTR v_uuid, "uuid"
LSTR v_date_format, "date"
LSTR v_name, "name"
LSTR v_gfycat, "gfycat"
LSTR v_words, "random-words"
LSTR v_jpg, "jpg"
LSTR v_jpeg, "jpeg"
LSTR v_png, "png"
LSTR v_webp, "webp"
LSTR v_jxl, "jxl"
LSTR octet_stream, "application/octet-stream"
LSTR text_plain, "text/plain"
LSTR thumbnail_prefix, ".thumbnail"
LSTR tmp_prefix, "/zipline_"
LSTR t_t, "t"
LSTR t_f, "f"
LSTR m_in_use, "file with the same name already exists"
LSTR m_invalid_name, "invalid file name"
LSTR m_reserved, "file name uses a reserved prefix"
LSTR m_bad_partial, "bad options, receieved: partial upload"
LSTR p_option, "x-zipline-"
LSTR f_text, "text"
LSTR f_ext, "ext"
LSTR v_txt, "txt"
LSTR text_stem, "text."

SQL sql_folder, `SELECT "userId" FROM "Folder" WHERE "id" = $1`
SQL sql_quota, `SELECT "filesQuota"::text, "maxBytes", "maxFiles" FROM "UserQuota" WHERE "userId" = $1`
SQL sql_usage, `SELECT count(*), coalesce(sum("size"), 0) FROM "File" WHERE "userId" = $1`
SQL sql_begin, `BEGIN`
SQL sql_commit, `COMMIT`
SQL sql_rollback, `ROLLBACK`
SQL sql_lock, `LOCK TABLE "File" IN SHARE ROW EXCLUSIVE MODE`
SQL sql_lock_user, `SELECT "id" FROM "User" WHERE "id" = $1 FOR UPDATE`
SQL sql_in_use, `SELECT 1 WHERE EXISTS (SELECT 1 FROM "File" WHERE "name" = $1 `, \
    `OR ($3::boolean AND position('.' in $1) = 0 AND split_part("name", '.', 1) = $1)) `, \
    `OR ($4::boolean AND EXISTS (SELECT 1 FROM "Url" WHERE "code" IN ($1, $2) OR "vanity" IN ($1, $2)))`
SQL sql_insert, `INSERT INTO "File" ("id", "updatedAt", "userId", "folderId", "name", "type", "size", `, \
    `"originalName", "password", "deletesAt", "maxViews", "discordPreviewMode") `, \
    `VALUES ($1, now(), $2, $3, $4, $5, $6, $7, $8, to_timestamp($9::float8 / 1000), $10, $11)`
SQL sql_delete, `DELETE FROM "File" WHERE "id" = $1`

section .bss align=8
; options from the request headers
o_deletes:   resq 1             ; 0 none, 1 "never", 2 a time
o_deletes_ms: resq 1
o_format:    resq 2
o_password:  resq 2             ; pointer 0: none
o_views:     resq 1             ; 0: unlimited
o_nojson:    resq 1
o_original:  resq 1
o_extless:   resq 1
o_compress:  resq 1
o_preview:   resq 2
o_folder:    resq 2
o_filename:  resq 2
o_ext:       resq 2
o_domain:    resq 2

global upload_form
upload_form: resq 1             ; 1: the dashboard's form, not an API client
text_ext:    resq 2             ; the "ext" field of the text form
files:       resq 1             ; FILE array
file_count:  resq 1
now_ms:      resq 1
pw_hash:     resb 128
pw_len:      resq 1
number:      resb 32
number2:     resb 32

section .text

; ---------------------------------------------------------------- options ---

; bad_option(header, header_len, message, message_len)
; 1001 "bad options[header]: message"
bad_option:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    lea rdi, [rsi + rcx + 64]
    call sb_new
    mov r15, rax
    mov rdi, rax
    SBL "bad options["
    SBM rbx, r12
    SBL "]: "
    SBM r13, r14
    mov edi, 1001
    mov rsi, [r15 + SB.ptr]
    mov rdx, [r15 + SB.len]
    call api_error_msg
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

%macro BAD 2+
    lea rdi, [%1]
    mov esi, %1_len
    STRING rdx, ecx, %2
    call bad_option
    jmp .failed
%endmacro

; GET header -> rax, rdx; jumps over `%2` when absent or empty (JS falsiness)
%macro HEADER 2
    lea rdi, [%1]
    mov esi, %1_len
    call http_header
    test rax, rax
    jz %2
    test rdx, rdx
    jz %2
%endmacro

; IS literal: ZF clear when (r12, r13) equals it
%macro IS 1
    mov rdi, r12
    mov rsi, r13
    lea rdx, [%1]
    mov ecx, %1_len
    call mem_eq
    test eax, eax
%endmacro

; latin1(ptr, len) -> rax = UTF-8, rdx: Node reads header bytes as Latin-1
latin1:
    cmp qword [upload_form], 0
    je .bytes
    mov rax, rdi
    mov rdx, rsi
    ret
.bytes:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    lea rdi, [rsi + rsi + 16]
    call ralloc
    mov r13, rax
    mov rdx, rax
    xor ecx, ecx
.byte:
    cmp rcx, r12
    jae .done
    movzx eax, byte [rbx + rcx]
    inc rcx
    cmp al, 0x80
    jb .plain
    mov esi, eax
    shr esi, 6
    or esi, 0xc0
    mov [rdx], sil
    inc rdx
    and eax, 0x3f
    or eax, 0x80
.plain:
    mov [rdx], al
    inc rdx
    jmp .byte
.done:
    sub rdx, r13
    mov rax, r13
    pop r13
    pop r12
    pop rbx
    ret

; decode_component(ptr, len) -> rax = decoded | 0, rdx    (decodeURIComponent)
decode_component:
    push rbx
    sub rsp, 16
    call latin1
    mov [rsp], rax
    mov [rsp + 8], rdx
    lea rdi, [rdx + 16]
    call ralloc
    mov rbx, rax
    mov rdi, rax
    mov rsi, [rsp]
    mov rdx, [rsp + 8]
    xor ecx, ecx
    call pct_decode
    test rax, rax
    js .bad
    mov rdx, rax
    mov rax, rbx
    jmp .out
.bad:
    xor eax, eax
.out:
    add rsp, 16
    pop rbx
    ret

; lower(ptr, len) -> rax = an ASCII lower-cased copy, rdx = len
lower:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    lea rdi, [rsi + 16]
    call ralloc
    xor ecx, ecx
.next:
    cmp rcx, r12
    jae .done
    movzx edx, byte [rbx + rcx]
    lea esi, [rdx - 'A']
    cmp esi, 25
    ja .store
    or edx, 32
.store:
    mov [rax + rcx], dl
    inc rcx
    jmp .next
.done:
    mov rdx, r12
    add rsp, 8
    pop r12
    pop rbx
    ret

; one_of(r12, r13 = text, rdi = table of (pointer, length), rsi = count)
;   -> eax = 1 | 0
one_of:
    push rbx
    push r14
    sub rsp, 8
    mov rbx, rdi
    mov r14, rsi
.next:
    test r14, r14
    jz .no
    mov rdi, r12
    mov rsi, r13
    mov rdx, [rbx]
    mov rcx, [rbx + 8]
    call mem_eq
    test eax, eax
    jnz .out
    add rbx, 16
    dec r14
    jmp .next
.no:
    xor eax, eax
.out:
    add rsp, 8
    pop r14
    pop rbx
    ret

section .data
align 8
formats:
    dq v_random, v_random_len, v_uuid, v_uuid_len, v_date_format, v_date_format_len
    dq v_name, v_name_len, v_gfycat, v_gfycat_len, v_words, v_words_len
compress_types:
    dq v_jpg, v_jpg_len, v_jpeg, v_jpeg_len, v_png, v_png_len
    dq v_webp, v_webp_len, v_jxl, v_jxl_len
section .text

; percent_ok(ptr, len) -> 0 ok | 1 not a number | 2 out of range
; Accepts what Number() would for ordinary input: digits with a decimal part.
percent_ok:
    xor ecx, ecx
    xor eax, eax
    test rsi, rsi
    jz .nan
.whole:
    cmp rcx, rsi
    jae .done
    movzx edx, byte [rdi + rcx]
    cmp edx, '.'
    je .fraction
    cmp edx, '-'
    je .negative
    sub edx, '0'
    cmp edx, 9
    ja .nan
    imul eax, eax, 10
    add eax, edx
    inc rcx
    cmp eax, 100
    ja .range
    jmp .whole
.negative:
    test rcx, rcx
    jnz .nan
    mov eax, 2
    ret
.fraction:
    xor r8d, r8d                ; non-zero digits seen
.decimals:
    inc rcx
    cmp rcx, rsi
    jae .fraction_done
    movzx edx, byte [rdi + rcx]
    sub edx, '0'
    cmp edx, 9
    ja .nan
    or r8d, edx
    jmp .decimals
.fraction_done:
    cmp eax, 100
    jne .done
    test r8d, r8d
    jnz .range
.done:
    xor eax, eax
    ret
.nan:
    mov eax, 1
    ret
.range:
    mov eax, 2
    ret

; pick_domain(list, len) -> rax = one entry of a comma separated list, trimmed,
; chosen at random; rdx = its length
FUNC pick_domain
    push r12
    push r13
    push r14
    mov r12, rdi
    lea r13, [rdi + rsi]
    mov r14d, 1                 ; entries
    mov rcx, rdi
.count:
    cmp rcx, r13
    jae .counted
    cmp byte [rcx], ','
    jne .count_next
    inc r14
.count_next:
    inc rcx
    jmp .count
.counted:
    mov rdi, r14
    call random_below
    test rax, rax
    js .none
.pick:
    test rax, rax
    jz .picked
.to_comma:
    cmp byte [r12], ','
    lea r12, [r12 + 1]
    jne .to_comma
    dec rax
    jmp .pick
.picked:
    mov rcx, r12
.entry_end:
    cmp rcx, r13
    jae .entry
    cmp byte [rcx], ','
    je .entry
    inc rcx
    jmp .entry_end
.entry:
    mov rdi, r12
    mov rsi, rcx
    sub rsi, r12
    call trim
    jmp .out
.none:
    xor eax, eax
    xor edx, edx
.out:
    pop r14
    pop r13
    pop r12
    ret

; parse_options() -> 1 | 0 with the error replied
parse_options:
    push rbx
    push r12
    push r13
    push r14
    push r15
    lea rdi, [o_deletes]
    mov ecx, (o_domain + 16 - o_deletes) / 8
    xor eax, eax
    rep stosq

    ; --- expiry
    HEADER h_deletes, .default_expiry
    mov rbx, rax
    mov r14, rdx
    mov rdi, rax
    mov rsi, rdx
    call lower
    mov r12, rax
    mov r13, rdx
    IS v_never
    jz .expiry_value
    cmp qword [st_max_expiration], 0
    jne .expiry_too_long
    mov qword [o_deletes], 1
    jmp .format
.expiry_value:
    mov rdi, r12
    mov rsi, r13
    call trim
    mov r12, rax
    mov r13, rdx
    IS v_never
    jnz .expiry_invalid
    cmp r13, v_date_len
    jb .human
    mov rdi, r12
    mov esi, v_date_len
    lea rdx, [v_date]
    mov ecx, v_date_len
    call mem_eq
    test eax, eax
    jz .human
    lea rdi, [r12 + v_date_len]
    lea rsi, [r13 - v_date_len]
    call parse_iso_date
    test rax, rax
    js .expiry_invalid
    cmp rax, [now_ms]
    jl .expiry_invalid
    jmp .expiry_at
.human:
    mov rdi, r12
    mov rsi, r13
    call parse_duration
    test rax, rax
    jle .expiry_invalid
    add rax, [now_ms]
.expiry_at:
    mov qword [o_deletes], 2
    mov [o_deletes_ms], rax
    mov rcx, [st_max_expiration]
    test rcx, rcx
    jz .format
    sub rax, [now_ms]
    cmp rax, rcx
    jle .format
.expiry_too_long:
    mov rdi, [st_max_expiration + 16]
    add rdi, 64
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBL "Expiry exceeds maximum allowed expiration of "
    SBM [st_max_expiration + 8], [st_max_expiration + 16]
    lea rdi, [h_deletes]
    mov esi, h_deletes_len
    mov rdx, [rbx + SB.ptr]
    mov rcx, [rbx + SB.len]
    call bad_option
    jmp .failed
.expiry_invalid:
    BAD h_deletes, "Invalid expiry date"
.default_expiry:
    mov rax, [st_default_expiration]
    test rax, rax
    jz .format
    add rax, [now_ms]
    mov qword [o_deletes], 2
    mov [o_deletes_ms], rax

    ; --- name format
.format:
    mov rax, [st_default_format]
    mov [o_format], rax
    mov rax, [st_default_format + 8]
    mov [o_format + 8], rax
    HEADER h_format, .compression
    mov r12, rax
    mov r13, rdx
    lea rdi, [formats]
    mov esi, 6
    call one_of
    test eax, eax
    jz .bad_format
    mov [o_format], r12
    mov [o_format + 8], r13
    jmp .compression
.bad_format:
    BAD h_format, "Invalid format"

    ; --- image compression: validated, but not performed yet
.compression:
    xor r14d, r14d              ; a type was given
    HEADER h_ctype_opt, .percent
    mov r12, rax
    mov r13, rdx
    lea rdi, [compress_types]
    mov esi, 5
    call one_of
    test eax, eax
    jz .bad_type
    mov r14d, 1
    jmp .percent
.bad_type:
    BAD h_ctype_opt, "Invalid compression type (must be one of: jpg, jpeg, png, webp, jxl)"
.unsupported_type:
    mov rdi, 128
    add rdi, r13
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBL 'Compression type "'
    SBM r12, r13
    SBL '" is not supported on the system.'
    lea rdi, [h_ctype_opt]
    mov esi, h_ctype_opt_len
    mov rdx, [rbx + SB.ptr]
    mov rcx, [rbx + SB.len]
    call bad_option
    jmp .failed
.percent:
    test r14d, r14d
    jnz .unsupported_type
    HEADER h_cpercent, .password
    mov rdi, rax
    mov rsi, rdx
    call percent_ok
    cmp eax, 1
    je .percent_nan
    cmp eax, 2
    je .percent_range
    mov qword [o_compress], 1
    jmp .password
.percent_nan:
    BAD h_cpercent, "Invalid percent (NaN)"
.percent_range:
    BAD h_cpercent, "Invalid percent (must be between 0 and 100)"

    ; --- password, views and flags
.password:
    HEADER h_password, .views
    mov rdi, rax
    mov rsi, rdx
    call latin1
    mov [o_password], rax
    mov [o_password + 8], rdx
.views:
    HEADER h_views, .flags
    mov rdi, rax
    mov rsi, rdx
    call parse_u64
    test rax, rax
    js .bad_views
    cmp rax, MAX_INT32
    ja .bad_views
    mov [o_views], rax
    jmp .flags
.bad_views:
    BAD h_views, "Invalid max views (must be an integer between 0 and 2147483647)"

%macro FLAG 3
    HEADER %1, %3
    mov r12, rax
    mov r13, rdx
    IS v_true
    jz %3
    mov qword [%2], 1
%endmacro
.flags:
    FLAG h_nojson, o_nojson, .flag_original
.flag_original:
    FLAG h_original, o_original, .flag_extless
.flag_extless:
    FLAG h_extless, o_extless, .preview

    ; --- Discord preview
.preview:
    HEADER h_preview, .embed
    mov r12, rax
    mov r13, rdx
    IS v_none
    jnz .preview_ok
    IS v_components
    jz .bad_preview
.preview_ok:
    mov [o_preview], r12
    mov [o_preview + 8], r13
    jmp .embed
.bad_preview:
    BAD h_preview, "Invalid Discord preview mode"
.embed:
    ; component layouts are not implemented yet, so none is valid
    HEADER h_embed, .no_embed
    BAD h_embed, "Invalid Components V2 layout"
.no_embed:
    mov r12, [o_preview]
    mov r13, [o_preview + 8]
    test r12, r12
    jz .folder
    IS v_components
    jz .folder
    BAD h_embed, "A Components V2 layout is required when Components V2 is selected"

    ; --- where to put it and what to call it
.folder:
    HEADER h_folder, .filename
    mov [o_folder], rax
    mov [o_folder + 8], rdx
.filename:
    HEADER h_filename, .extension
    mov rdi, rax
    mov rsi, rdx
    call decode_component
    test rax, rax
    jz .bad_encoding
    mov r12, rax
    mov r13, rdx
    mov rdi, rax
    mov rsi, rdx
    call sanitize_filename
    test eax, eax
    jz .bad_filename
    mov [o_filename], r12
    mov [o_filename + 8], r13
    jmp .extension
.bad_encoding:
    BAD h_filename, "Invalid URL-encoded filename"
.bad_filename:
    BAD h_filename, "Invalid filename"
.extension:
    HEADER h_extension, .domain
    mov rdi, rax
    mov rsi, rdx
    call latin1
    mov r12, rax
    mov r13, rdx
    ; no slashes and no ".."
    xor ecx, ecx
.check_extension:
    cmp rcx, r13
    jae .extension_ok
    movzx eax, byte [r12 + rcx]
    cmp al, '/'
    je .bad_extension
    cmp al, '\'
    je .bad_extension
    cmp al, '.'
    jne .check_next
    lea rax, [rcx + 1]
    cmp rax, r13
    jae .check_next
    cmp byte [r12 + rax], '.'
    je .bad_extension
.check_next:
    inc rcx
    jmp .check_extension
.extension_ok:
    lea rdi, [r13 + 8]
    call ralloc
    mov r14, rax
    mov byte [rax], '.'
    xor ecx, ecx
    cmp byte [r12], '.'
    sete cl                     ; already dotted: copy without doubling
    mov rbx, rcx
    lea rdi, [rax + 1]
    lea rsi, [r12 + rcx]
    mov rdx, r13
    sub rdx, rcx
    call mem_copy
    sub rax, r14
    mov [o_ext], r14
    mov [o_ext + 8], rax
    jmp .domain
.bad_extension:
    BAD h_extension, "Invalid file extension"
.domain:
    ; a comma separated list to choose from
    HEADER h_domain, .range
    mov rdi, rax
    mov rsi, rdx
    call pick_domain
    mov [o_domain], rax
    mov [o_domain + 8], rdx
.range:
    ; chunked uploads have their own route
    HEADER h_range, .ok
    mov edi, 1001
    lea rsi, [m_bad_partial]
    mov edx, m_bad_partial_len
    call api_error_msg
    jmp .failed
.ok:
    mov eax, 1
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

; ------------------------------------------------------------------ files ---

; file_at(index) -> FILE*
%macro FILE_AT 2
    imul %1, %2, FILE_size
    add %1, [files]
%endmacro

; temp_path() -> rax = a new C path in the temporary directory
temp_path:
    push rbx
    push r12
    sub rsp, 8
    mov rdi, [st_temp_dir + 8]
    add rdi, 64
    call ralloc
    mov rbx, rax
    mov rdi, rax
    mov rsi, [st_temp_dir]
    mov rdx, [st_temp_dir + 8]
    call mem_copy
    mov rdi, rax
    lea rsi, [tmp_prefix]
    mov edx, tmp_prefix_len
    call mem_copy
    mov r12, rax
    mov rdi, rax
    mov esi, 32
    call random_chars
    mov byte [r12 + 32], 0
    mov rax, rbx
    add rsp, 8
    pop r12
    pop rbx
    ret

; data_path(name, len) -> rax = C path of a stored file
FUNC data_path
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    mov rdi, [st_datasource_dir + 8]
    lea rdi, [rdi + rsi + 8]
    call ralloc
    mov rbx, rax
    mov rdi, rax
    mov rsi, [st_datasource_dir]
    mov rdx, [st_datasource_dir + 8]
    call mem_copy
    mov byte [rax], '/'
    lea rdi, [rax + 1]
    mov rsi, r12
    mov rdx, r13
    call mem_copy
    mov byte [rax], 0
    mov rax, rbx
    pop r13
    pop r12
    pop rbx
    ret

; remove_temps(): unlink every temporary file that was not moved
remove_temps:
    push rbx
    push r12
    sub rsp, 8
    xor ebx, ebx
.next:
    cmp rbx, [file_count]
    jae .out
    FILE_AT r12, rbx
    mov rsi, [r12 + FILE.tmp]
    test rsi, rsi
    jz .skip
    mov edi, AT_FDCWD
    xor edx, edx
    SYSCALL SYS_unlinkat
    mov qword [r12 + FILE.tmp], 0
.skip:
    inc rbx
    jmp .next
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; too_large(index): 5001 "file[i]: File size is too large. ..."
too_large:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov edi, 160
    call sb_new
    mov r12, rax
    mov rdi, rax
    SBL "file["
    mov rsi, rbx
    call sb_put_u64
    SBL "]: File size is too large. Maximum file size is "
    mov rsi, [st_max_file_size]
    call sb_put_u64
    SBL " bytes"
    mov edi, 5001
    mov rsi, [r12 + SB.ptr]
    mov rdx, [r12 + SB.len]
    call api_error_msg
    add rsp, 8
    pop r12
    pop rbx
    ret

; file_error(code, index, message, message_len): "file[i]: message"
file_error:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    lea rdi, [rcx + 64]
    call sb_new
    mov r15, rax
    mov rdi, rax
    SBL "file["
    mov rsi, r12
    call sb_put_u64
    SBL "]: "
    SBM r13, r14
    mov rdi, rbx
    mov rsi, [r15 + SB.ptr]
    mov rdx, [r15 + SB.len]
    call api_error_msg
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; receive_files() -> 1 | 0 with the error replied
; Each file part goes to a temporary file.
receive_files:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov qword [file_count], 0
    lea rax, [v_txt]
    mov [text_ext], rax
    mov qword [text_ext + 8], v_txt_len
    mov rdi, FILES_CAP * FILE_size
    call ralloc
    mov [files], rax

    lea rdi, [h_type]
    mov esi, h_type_len
    call http_header
    test rax, rax
    jz .no_files
    mov rdi, rax
    mov rsi, rdx
    call mp_open
    cmp rax, -EPROTO
    je .no_files
    test rax, rax
    jnz .invalid
    mov rdi, -1
    mov rsi, 1 << 20                ; the preamble
    call mp_data
    test rax, rax
    js .invalid
    xor r14d, r14d                  ; parts
.part:
    call mp_next
    test rax, rax
    js .invalid
    jz .end
    inc r14
    cmp r14, [st_max_files]
    ja .no_files                    ; as upstream's part limit
    cmp r14, FILES_CAP
    ja .no_files                    ; each part's headers take request memory
    cmp qword [mp_is_file], 0
    jne .file
    cmp qword [upload_form], 0
    je .drop
    call form_field
    test eax, eax
    jz .failed
    cmp eax, 2
    je .part                        ; consumed
.drop:
    mov rdi, -1
    mov rsi, 1 << 20                ; an ordinary field: read and dropped
    call mp_data
    test rax, rax
    js .invalid
    jmp .part
.file:
    ; a form's file input with nothing chosen still sends a part
    cmp qword [upload_form], 0
    je .chosen
    cmp qword [mp_filename + 8], 0
    je .drop
.chosen:
    mov rbx, [file_count]
    cmp rbx, FILES_CAP
    jae .no_files
    FILE_AT r12, rbx
    mov rdi, r12
    mov ecx, FILE_size / 8
    xor eax, eax
    rep stosq
    mov rax, [mp_filename]
    mov [r12 + FILE.filename], rax
    mov rax, [mp_filename + 8]
    mov [r12 + FILE.filename + 8], rax
    ; the type lives in the parser's header copy, which stays
    mov rax, [mp_type]
    mov [r12 + FILE.declared], rax
    mov rax, [mp_type + 8]
    mov [r12 + FILE.declared + 8], rax

    call temp_path
    mov [r12 + FILE.tmp], rax
    mov rsi, rax
    mov edi, AT_FDCWD
    mov edx, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC
    mov r10d, 0o644
    SYSCALL SYS_openat
    test rax, rax
    js .internal
    mov r15, rax
    inc qword [file_count]          ; from here it is cleaned up
    mov rdi, r15
    mov rsi, [st_max_file_size]
    call mp_data
    mov r13, rax
    mov rdi, r15
    SYSCALL SYS_close
    cmp r13, -E2BIG
    je .too_large
    cmp r13, -ENOSPC
    je .internal
    test r13, r13
    js .invalid
    mov [r12 + FILE.size], r13
    jmp .part
.end:
    cmp qword [file_count], 0
    je .no_files
    mov eax, 1
    jmp .out
.too_large:
    mov rdi, rbx
    call too_large
    jmp .failed
.no_files:
    mov edi, 1062
    call api_error
    jmp .failed
.invalid:
    mov edi, 1061
    call api_error
    jmp .failed
.internal:
    call api_internal
.failed:
    xor eax, eax
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; starts(ptr, len) == the field name? -> ZF clear when it is
%macro FIELD_IS 1
    mov rdi, [mp_name]
    mov rsi, [mp_name + 8]
    lea rdx, [%1]
    mov ecx, %1_len
    call mem_eq
    test eax, eax
%endmacro

; read_field(max) -> rax = the field's bytes, rdx = length | rax = 0 on failure
read_field:
    push rbx
    push r12
    sub rsp, 8
    mov r12, rdi
    add rdi, 16
    call ralloc
    mov rbx, rax
    mov [mp_sink], rax
    mov rdi, -2
    mov rsi, r12
    call mp_data
    test rax, rax
    js .bad
    mov rdx, rax
    mov rax, rbx
    jmp .out
.bad:
    xor eax, eax
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; form_field() -> 0 failed (replied) | 1 not one of ours, still unread | 2 read
; Option fields act as the headers of their name; "text" becomes a file.
form_field:
    push rbx
    push r12
    push r13
    push r14
    push r15
    cmp qword [mp_name], 0
    je .other
    FIELD_IS f_text
    jnz .text
    FIELD_IS f_ext
    jnz .extension
    cmp qword [mp_name + 8], p_option_len
    jb .other
    mov rdi, [mp_name]
    mov esi, p_option_len
    lea rdx, [p_option]
    mov ecx, p_option_len
    call mem_eq
    test eax, eax
    jz .other
    mov edi, FIELD_MAX
    call read_field
    test rax, rax
    jz .invalid
    mov rdi, [mp_name]
    mov rsi, [mp_name + 8]
    mov rcx, rdx
    mov rdx, rax
    call http_override
    jmp .read
.extension:
    mov edi, 16
    call read_field
    test rax, rax
    jz .invalid
    ; letters and digits only: it becomes part of a file name
    test rdx, rdx
    jz .read
    xor ecx, ecx
.letter:
    cmp rcx, rdx
    jae .keep_ext
    movzx esi, byte [rax + rcx]
    inc rcx
    mov edi, esi
    or edi, 32
    sub edi, 'a'
    cmp edi, 25
    jbe .letter
    sub esi, '0'
    cmp esi, 9
    jbe .letter
    jmp .invalid
.keep_ext:
    mov [text_ext], rax
    mov [text_ext + 8], rdx
    jmp .read
.text:
    mov edi, TEXT_MAX
    call read_field
    test rax, rax
    jz .invalid
    test rdx, rdx
    jz .read
    ; browsers send CR LF for every line break
    mov rbx, rax
    xor ecx, ecx                    ; from
    xor r12d, r12d                  ; to
.byte:
    cmp rcx, rdx
    jae .stripped
    mov al, [rbx + rcx]
    inc rcx
    cmp al, 13
    jne .store
    cmp rcx, rdx
    jae .store
    cmp byte [rbx + rcx], 10
    je .byte
.store:
    mov [rbx + r12], al
    inc r12
    jmp .byte
.stripped:
    cmp r12, [st_max_file_size]
    ja .too_large
    mov r13, [file_count]
    cmp r13, FILES_CAP
    jae .invalid
    FILE_AT r14, r13
    mov rdi, r14
    mov ecx, FILE_size / 8
    xor eax, eax
    rep stosq
    mov rdi, [text_ext + 8]
    add rdi, text_stem_len + 8
    call ralloc
    mov r15, rax
    mov rdi, rax
    lea rsi, [text_stem]
    mov edx, text_stem_len
    call mem_copy
    mov rdi, rax
    mov rsi, [text_ext]
    mov rdx, [text_ext + 8]
    call mem_copy
    sub rax, r15
    mov [r14 + FILE.filename], r15
    mov [r14 + FILE.filename + 8], rax
    lea rax, [text_plain]
    mov [r14 + FILE.declared], rax
    mov qword [r14 + FILE.declared + 8], text_plain_len
    mov [r14 + FILE.size], r12
    call temp_path
    mov [r14 + FILE.tmp], rax
    mov rsi, rax
    mov edi, AT_FDCWD
    mov edx, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC
    mov r10d, 0o644
    SYSCALL SYS_openat
    test rax, rax
    js .internal
    mov r15, rax
    inc qword [file_count]
    mov rdi, rax
    mov rsi, rbx
    mov rdx, r12
    call write_all
    mov rbx, rax
    mov rdi, r15
    SYSCALL SYS_close
    test rbx, rbx
    js .internal
.read:
    mov eax, 2
    jmp .out
.other:
    mov eax, 1
    jmp .out
.too_large:
    mov rdi, [file_count]
    call too_large
    jmp .failed
.invalid:
    mov edi, 1061
    call api_error
    jmp .failed
.internal:
    call api_internal
.failed:
    xor eax, eax
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; same_extension(r12, r13 = one, rdi, rsi = other): both without the leading
; dot, case ignored -> eax = 1 | 0
same_extension:
    push rbx
    push r14
    sub rsp, 8
    call trim
    mov rbx, rax
    mov r14, rdx
    test r14, r14
    jz .other
    cmp byte [rbx], '.'
    jne .other
    inc rbx
    dec r14
.other:
    mov rdi, r12
    mov rsi, r13
    test rsi, rsi
    jz .compare
    cmp byte [rdi], '.'
    jne .compare
    inc rdi
    dec rsi
.compare:
    mov rdx, rbx
    mov rcx, r14
    call mem_eq_nocase
    add rsp, 8
    pop r14
    pop rbx
    ret

; disabled_type(mime, len) -> eax = 1 when the type is on the disabled list
FUNC disabled_type
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r14, rdi
    mov r15, rsi
    mov rbx, [st_disabled_types]
    mov r12, [st_disabled_types + 8]
.next:
    test r12, r12
    jz .no
    mov rdi, [rbx]
    mov rsi, [rbx + 8]
    call normalize_mime
    test rax, rax
    jz .skip
    mov rdi, rax
    mov rsi, rdx
    mov rdx, r14
    mov rcx, r15
    call mem_eq
    test eax, eax
    jnz .out
.skip:
    add rbx, 16
    dec r12
    jmp .next
.no:
    xor eax, eax
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; inspect_files() -> 1 | 0 with the error replied
; Extension, size, type and original name of every file.
inspect_files:
    push rbx
    push r12
    push r13
    push r14
    push r15
    xor ebx, ebx                    ; index
.file:
    cmp rbx, [file_count]
    jae .ok
    FILE_AT r15, rbx

    ; extension
    mov rax, [o_ext]
    mov rdx, [o_ext + 8]
    test rax, rax
    jnz .have_extension
    mov rdi, [r15 + FILE.filename]
    mov rsi, [r15 + FILE.filename + 8]
    call get_extension
.have_extension:
    mov [r15 + FILE.ext], rax
    mov [r15 + FILE.ext + 8], rdx

    xor r14d, r14d
.disabled:
    cmp r14, [st_disabled_ext + 8]
    jae .enabled
    mov rax, r14
    shl rax, 4
    add rax, [st_disabled_ext]
    mov rdi, [rax]
    mov rsi, [rax + 8]
    mov r12, [r15 + FILE.ext]
    mov r13, [r15 + FILE.ext + 8]
    call same_extension
    test eax, eax
    jnz .extension_disabled
    inc r14
    jmp .disabled
.enabled:

    ; type: from the extension when assuming, else as declared
    mov rdi, [r15 + FILE.declared]
    mov rsi, [r15 + FILE.declared + 8]
    call normalize_mime
    test rax, rax
    jnz .declared
    lea rax, [octet_stream]
    mov edx, octet_stream_len
.declared:
    mov r12, rax
    mov r13, rdx
    cmp qword [st_assume_mimetypes], 0
    je .typed
    mov rdi, [r15 + FILE.ext]
    mov rsi, [r15 + FILE.ext + 8]
    call mime_guess
    test rax, rax
    jz .typed
    mov rdi, rax
    mov rsi, rdx
    call normalize_mime
    test rax, rax
    jz .typed
    mov r12, rax
    mov r13, rdx
    mov qword [r15 + FILE.assumed], 1
.typed:
    mov rdi, r12
    mov rsi, r13
    call disabled_type
    test eax, eax
    jz .allowed
    mov rdi, [st_disabled_default]
    mov rsi, [st_disabled_default + 8]
    test rdi, rdi
    jz .type_disabled
    call normalize_mime
    test rax, rax
    jz .type_disabled
    mov r14, rax
    push rdx
    push rdx
    mov rdi, rax
    mov rsi, rdx
    call disabled_type
    pop rdx
    pop rdx
    test eax, eax
    jnz .type_disabled
    mov r12, r14
    mov r13, rdx
.allowed:
    mov [r15 + FILE.mime], r12
    mov [r15 + FILE.mime + 8], r13

    ; original name, when asked for
    cmp qword [o_original], 0
    je .next
    mov rdi, [r15 + FILE.filename]
    mov rsi, [r15 + FILE.filename + 8]
    call sanitize_filename
    test eax, eax
    jz .bad_original
    mov rax, [r15 + FILE.filename]
    mov [r15 + FILE.orig], rax
    mov rax, [r15 + FILE.filename + 8]
    mov [r15 + FILE.orig + 8], rax
.next:
    cmp qword [o_compress], 0
    je .advance
    mov edi, 1
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    lea rdi, [msg_compress]
    mov esi, msg_compress_len
    call log_msg
    call log_end
.advance:
    inc rbx
    jmp .file
.ok:
    mov eax, 1
    jmp .out
.extension_disabled:
    mov rdi, [r15 + FILE.ext + 8]
    add rdi, 64
    call sb_new
    mov r12, rax
    mov rdi, rax
    SBL "File extension "
    SBM [r15 + FILE.ext], [r15 + FILE.ext + 8]
    SBL " is not allowed"
    mov edi, 1006
    mov rsi, rbx
    mov rdx, [r12 + SB.ptr]
    mov rcx, [r12 + SB.len]
    call file_error
    jmp .failed
.type_disabled:
    lea rdi, [r13 + 64]
    call sb_new
    mov r14, rax
    mov rdi, rax
    SBL "File type "
    SBM r12, r13
    SBL " is not allowed"
    mov edi, 1065
    mov rsi, rbx
    mov rdx, [r14 + SB.ptr]
    mov rcx, [r14 + SB.len]
    call file_error
    jmp .failed
.bad_original:
    mov edi, 1008
    mov rsi, rbx
    STRING rdx, ecx, "Invalid characters in original filename"
    call file_error
.failed:
    xor eax, eax
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ------------------------------------------------------------------ quota ---

; check_quota(lock) -> 1 | 0 with the error replied
; lock = 1 inside the upload transaction, where the user row is held.
check_quota:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi                    ; lock
    DBP 0, [user + USER.id], [user + USER.id_len]
    DBCALL db_exec, sql_quota, 1
    test rax, rax
    jnz .internal
    mov r12, [db_q + PGQ.first]
    test r12, r12
    jz .ok                          ; no quota

    test rbx, rbx
    jz .usage
    DBCALL db_exec, sql_lock_user, 1
    test rax, rax
    jnz .internal
.usage:
    DBCALL db_exec, sql_usage, 1
    test rax, rax
    jnz .internal
    mov r13, [db_q + PGQ.first]
    test r13, r13
    jz .internal

    ; "BY_BYTES" or "BY_FILES"
    mov rax, [r12 + ROW_CELLS]
    cmp byte [rax + 3], 'B'
    jne .by_files
    mov rdi, [r13 + ROW_CELLS + CELL_SIZE]
    mov rsi, [r13 + ROW_CELLS + CELL_SIZE + 8]
    call parse_u64
    test rax, rax
    js .internal
    mov r14, rax                    ; used
    xor ecx, ecx
.sum:
    cmp rcx, [file_count]
    jae .summed
    FILE_AT rax, rcx
    add r14, [rax + FILE.size]
    inc rcx
    jmp .sum
.summed:
    mov rdi, [r12 + ROW_CELLS + CELL_SIZE]
    mov rsi, [r12 + ROW_CELLS + CELL_SIZE + 8]
    xor eax, eax
    test rdi, rdi
    jz .limit_known
    call parse_size
    xor ecx, ecx
    test rax, rax
    cmovs rax, rcx
.limit_known:
    cmp r14, rax
    jbe .ok
    mov rdi, [r12 + ROW_CELLS + CELL_SIZE + 8]
    add rdi, 80
    call sb_new
    mov r14, rax
    mov rdi, rax
    SBL "uploading will exceed your storage quota of "
    SBM [r12 + ROW_CELLS + CELL_SIZE], [r12 + ROW_CELLS + CELL_SIZE + 8]
    jmp .exceeded
.by_files:
    mov rdi, [r13 + ROW_CELLS]
    mov rsi, [r13 + ROW_CELLS + 8]
    call parse_u64
    test rax, rax
    js .internal
    add rax, [file_count]
    mov r14, rax
    mov rdi, [r12 + ROW_CELLS + 2 * CELL_SIZE]
    mov rsi, [r12 + ROW_CELLS + 2 * CELL_SIZE + 8]
    xor eax, eax
    test rdi, rdi
    jz .count_limit
    call parse_u64
.count_limit:
    cmp r14, rax
    jle .ok
    mov edi, 160
    call sb_new
    mov r14, rax
    mov rdi, rax
    SBL "uploading will exceed your file count quota of "
    SBM [r12 + ROW_CELLS + 2 * CELL_SIZE], [r12 + ROW_CELLS + 2 * CELL_SIZE + 8]
    SBL " files"
.exceeded:
    mov edi, 5002
    mov rsi, [r14 + SB.ptr]
    mov rdx, [r14 + SB.len]
    call api_error_msg
    jmp .failed
.ok:
    mov eax, 1
    jmp .out
.internal:
    call api_internal
.failed:
    xor eax, eax
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ----------------------------------------------------------------- naming ---

; name_in_use(name, len) -> 1 | 0 | -errno: a record, a short URL sharing the
; root, or a file on disk already has it
name_in_use:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rsi                    ; stem length
    cmp qword [st_extensionless], 0
    je .stem_known
    call stem_len
    mov r13, rax
.stem_known:
    xor r14d, r14d                  ; files and URLs both at the root?
    cmp qword [st_files_route + 8], 1
    jne .flags
    cmp qword [st_urls_route + 8], 1
    sete r14b
.flags:
    DBP 0, rbx, r13
    DBP 1, rbx, r12
    DBPS 2, "f"
    cmp qword [st_extensionless], 0
    je .flag_urls
    DBPS 2, "t"
.flag_urls:
    DBPS 3, "f"
    test r14d, r14d
    jz .query
    DBPS 3, "t"
.query:
    DBCALL db_exec, sql_in_use, 4
    test rax, rax
    jnz .out
    cmp qword [db_q + PGQ.nrows], 0
    jne .yes
    mov rdi, rbx
    mov rsi, r12
    call data_path
    mov rsi, rax
    mov edi, AT_FDCWD
    sub rsp, 160                    ; struct stat
    mov rdx, rsp
    xor r10d, r10d
    SYSCALL SYS_newfstatat
    add rsp, 160
    test rax, rax
    jz .yes
    xor eax, eax
    jmp .out
.yes:
    mov eax, 1
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; choose_name(index, FILE*) -> 1 | 0 with the error replied
choose_name:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi                    ; index
    mov r12, rsi                    ; FILE
    xor r14d, r14d                  ; attempt
.attempt:
    mov edi, 1024
    call sb_new
    mov r13, rax
    mov rdi, rax
    mov r15, [o_filename]
    test r15, r15
    jz .format
    SBM r15, [o_filename + 8]
    jmp .extension
.format:
    mov rsi, [o_format]
    mov rdx, [o_format + 8]
    mov rcx, [r12 + FILE.filename]
    mov r8, [r12 + FILE.filename + 8]
    mov r9, r14
    push qword [now_ms]
    call format_name
    add rsp, 8
    test eax, eax
    jz .invalid
    mov rdi, r13
.extension:
    SBM [r12 + FILE.ext], [r12 + FILE.ext + 8]
    cmp qword [r13 + SB.overflow], 0
    jne .invalid
    cmp qword [r13 + SB.len], NAME_BYTES
    ja .invalid
    cmp qword [r13 + SB.len], 0
    je .invalid

    mov rdi, [r13 + SB.ptr]
    mov rsi, [r13 + SB.len]
    call name_in_use
    test rax, rax
    js .internal
    jz .free
    cmp qword [o_filename], 0
    jne .taken
    mov rdi, [o_format]
    mov rsi, [o_format + 8]
    lea rdx, [v_name]
    mov ecx, v_name_len
    call mem_eq
    test eax, eax
    jnz .taken
    inc r14
    cmp r14, ATTEMPTS
    jb .attempt
    jmp .taken
.free:
    ; the whole name must still be a plain file name
    mov rdi, [r13 + SB.ptr]
    mov rsi, [r13 + SB.len]
    call sanitize_filename
    test eax, eax
    jz .invalid
    cmp qword [r13 + SB.len], thumbnail_prefix_len
    jb .keep
    mov rdi, [r13 + SB.ptr]
    mov esi, thumbnail_prefix_len
    lea rdx, [thumbnail_prefix]
    mov ecx, thumbnail_prefix_len
    call mem_eq_nocase
    test eax, eax
    jnz .reserved
.keep:
    mov rax, [r13 + SB.ptr]
    mov [r12 + FILE.name], rax
    mov rax, [r13 + SB.len]
    mov [r12 + FILE.name + 8], rax
    mov eax, 1
    jmp .out
.taken:
    mov edi, 1009
    mov rsi, rbx
    lea rdx, [m_in_use]
    mov ecx, m_in_use_len
    call file_error
    jmp .failed
.invalid:
    mov edi, 1009
    mov rsi, rbx
    lea rdx, [m_invalid_name]
    mov ecx, m_invalid_name_len
    call file_error
    jmp .failed
.reserved:
    mov edi, 1009
    mov rsi, rbx
    lea rdx, [m_reserved]
    mov ecx, m_reserved_len
    call file_error
    jmp .failed
.internal:
    call api_internal
.failed:
    xor eax, eax
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; insert_files() -> 1 | 0 with the error replied
; One transaction: names are chosen under a lock on the File table.
insert_files:
    push rbx
    push r12
    push r13
    push r14
    push r15
    DBCALL db_script, sql_begin, 0
    test rax, rax
    jnz .internal
    DBCALL db_script, sql_lock, 0
    test rax, rax
    jnz .abort_internal
    mov edi, 1
    call check_quota
    test eax, eax
    jz .abort

    xor ebx, ebx
.file:
    cmp rbx, [file_count]
    jae .commit
    FILE_AT r12, rbx
    mov rdi, rbx
    mov rsi, r12
    call choose_name
    test eax, eax
    jz .abort

    mov edi, 24
    call ralloc
    mov [r12 + FILE.id], rax
    mov rdi, rax
    call make_cuid
    DBP 0, [r12 + FILE.id], 24
    DBP 1, [user + USER.id], [user + USER.id_len]
    DBP 2, [o_folder], [o_folder + 8]
    DBP 3, [r12 + FILE.name], [r12 + FILE.name + 8]
    DBP 4, [r12 + FILE.mime], [r12 + FILE.mime + 8]
    lea rdi, [number]
    mov rsi, [r12 + FILE.size]
    call fmt_u64
    lea rcx, [number]
    sub rax, rcx
    DBP 5, rcx, rax
    DBP 6, [r12 + FILE.orig], [r12 + FILE.orig + 8]
    xor eax, eax
    mov [db_params + 7 * 16], rax
    mov rax, [pw_len]
    test rax, rax
    jz .no_password
    lea rcx, [pw_hash]
    mov [db_params + 7 * 16], rcx
    mov [db_params + 7 * 16 + 8], rax
.no_password:
    mov qword [db_params + 8 * 16], 0
    cmp qword [o_deletes], 2
    jne .no_expiry
    lea rdi, [number2]
    mov rsi, [o_deletes_ms]
    call fmt_u64
    lea rcx, [number2]
    sub rax, rcx
    DBP 8, rcx, rax
.no_expiry:
    mov qword [db_params + 9 * 16], 0
    cmp qword [o_views], 0
    je .no_views
    mov edi, 32
    call ralloc
    mov r13, rax
    mov rdi, rax
    mov rsi, [o_views]
    call fmt_u64
    sub rax, r13
    DBP 9, r13, rax
.no_views:
    DBP 10, [o_preview], [o_preview + 8]
    DBCALL db_exec, sql_insert, 11
    test rax, rax
    jnz .abort_internal
    mov qword [r12 + FILE.inserted], 1
    inc rbx
    jmp .file
.commit:
    DBCALL db_script, sql_commit, 0
    test rax, rax
    jnz .internal
    mov eax, 1
    jmp .out
.abort_internal:
    call api_internal
.abort:
    DBCALL db_script, sql_rollback, 0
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

; ---------------------------------------------------------------- storage ---

; copy_file(from, to) -> 0 | -errno          (when a hard link is not possible)
copy_file:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r14, rsi                    ; to
    mov rsi, rdi
    mov edi, AT_FDCWD
    mov edx, O_RDONLY | O_CLOEXEC
    SYSCALL SYS_openat
    test rax, rax
    js .out
    mov rbx, rax                    ; source
    mov rsi, r14
    mov edi, AT_FDCWD
    mov edx, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC
    mov r10d, 0o644
    SYSCALL SYS_openat
    mov r12, rax                    ; destination
    test rax, rax
    js .close_source
.more:
    mov rdi, r12
    mov rsi, rbx
    xor edx, edx
    mov r10d, 1 << 30
    SYSCALL SYS_sendfile
    cmp rax, -EINTR
    je .more
    test rax, rax
    jg .more
    mov r13, rax
    mov rdi, r12
    SYSCALL SYS_close
    test r13, r13
    jz .copied
    mov rsi, r14                    ; partial: remove it
    mov edi, AT_FDCWD
    xor edx, edx
    SYSCALL SYS_unlinkat
    mov r12, r13
    jmp .close_source
.copied:
    xor r12d, r12d
.close_source:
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

; store_files() -> 1 | 0 with the error replied
; Records of files that did not reach the disk are removed again.
store_files:
    push rbx
    push r12
    push r13
    push r14
    push r15
    xor ebx, ebx
.file:
    cmp rbx, [file_count]
    jae .ok
    FILE_AT r12, rbx
    mov rdi, [r12 + FILE.name]
    mov rsi, [r12 + FILE.name + 8]
    call data_path
    mov r13, rax
    mov edi, AT_FDCWD
    mov rsi, [r12 + FILE.tmp]
    mov edx, AT_FDCWD
    mov r10, r13
    xor r8d, r8d
    SYSCALL SYS_linkat              ; never replaces an existing file
    test rax, rax
    jz .moved
    cmp rax, -EEXIST
    je .exists
    cmp rax, -EXDEV
    je .copy
    cmp rax, -EPERM
    jne .store_failed
.copy:
    mov rdi, [r12 + FILE.tmp]
    mov rsi, r13
    call copy_file
    cmp rax, -EEXIST
    je .exists
    test rax, rax
    jnz .store_failed
.moved:
    mov edi, AT_FDCWD
    mov rsi, [r12 + FILE.tmp]
    xor edx, edx
    SYSCALL SYS_unlinkat
    mov qword [r12 + FILE.tmp], 0
    mov qword [r12 + FILE.stored], 1

    xor edi, edi
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    lea rdi, [msg_uploaded]
    mov esi, msg_uploaded_len
    call log_msg
    lea rdi, [k_user]
    mov esi, k_user_len
    mov rdx, [user + USER.name]
    mov rcx, [user + USER.name_len]
    call log_kv
    lea rdi, [k_name]
    mov esi, k_name_len
    mov rdx, [r12 + FILE.name]
    mov rcx, [r12 + FILE.name + 8]
    call log_kv
    lea rdi, [k_size]
    mov esi, k_size_len
    mov rdx, [r12 + FILE.size]
    call log_kv_u64
    call log_end
    inc rbx
    jmp .file
.ok:
    mov eax, 1
    jmp .out
.exists:
    mov edi, 1014
    call api_error
    jmp .cleanup
.store_failed:
    mov edi, 2
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    lea rdi, [msg_store]
    mov esi, msg_store_len
    call log_msg
    call log_end
    call api_internal
.cleanup:
    xor ebx, ebx
.remove:
    cmp rbx, [file_count]
    jae .removed
    FILE_AT r12, rbx
    cmp qword [r12 + FILE.stored], 0
    jne .keep
    DBP 0, [r12 + FILE.id], 24
    DBCALL db_exec, sql_delete, 1
    test rax, rax
    jz .keep
    mov edi, 2
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    lea rdi, [msg_orphan]
    mov esi, msg_orphan_len
    call log_msg
    call log_end
.keep:
    inc rbx
    jmp .remove
.removed:
    xor eax, eax
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; --------------------------------------------------------------- response ---

; put_domain(sb): scheme and host of the URLs handed back
FUNC put_domain
    push rbx
    mov rbx, rdi
    cmp qword [st_return_https], 0
    je .plain
    SBL "https://"
    jmp .host
.plain:
    SBL "http://"
.host:
    cmp qword [o_domain], 0
    je .default
    cmp qword [o_domain + 8], 0
    je .default
    cmp qword [o_domain + 8], DOMAIN_MAX
    ja .default
    SBM [o_domain], [o_domain + 8]
    jmp .out
.default:
    cmp qword [st_default_domain + 8], 0
    je .request
    SBM [st_default_domain], [st_default_domain + 8]
    jmp .out
.request:
    lea rdi, [h_host]
    mov esi, h_host_len
    call http_header
    mov rdi, rbx
    test rax, rax
    jz .localhost
    cmp rdx, DOMAIN_MAX
    ja .localhost
    mov rsi, rax
    call sb_put
    jmp .out
.localhost:
    SBL "localhost"
.out:
    mov rdi, rbx
    pop rbx
    ret

; put_path(sb, route, route_len, name, name_len): route "/" name, encoded
FUNC put_path
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rcx
    mov r13, r8
    cmp rdx, 1                      ; "/" adds nothing
    je .name
    call sb_put
.name:
    mov rdi, rbx
    SBL "/"
    mov rsi, r12
    mov rdx, r13
    call pct_encode
    mov rdi, rbx
    pop r13
    pop r12
    pop rbx
    ret

; set_domain(domain, len): X-Zipline-Domain for URL creation
FUNC set_domain
    mov [o_domain], rdi
    mov [o_domain + 8], rsi
    ret

; put_url(sb, FILE*)
put_url:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    call put_domain
    mov r13, [r12 + FILE.name + 8]
    cmp qword [o_extless], 0
    je .full
    cmp qword [st_extensionless], 0
    je .full
    cmp qword [r12 + FILE.ext + 8], 0
    je .full
    mov rdi, [r12 + FILE.name]
    mov rsi, r13
    call stem_len
    mov r13, rax
.full:
    mov rdi, rbx
    mov rsi, [st_files_route]
    mov rdx, [st_files_route + 8]
    mov rcx, [r12 + FILE.name]
    mov r8, r13
    call put_path
    pop r13
    pop r12
    pop rbx
    ret

; respond()
respond:
    push rbx
    push r12
    push r13
    push r14
    push r15
    ; room for every URL at its longest encoding
    mov rdi, [file_count]
    imul rdi, rdi, 6144
    add rdi, 1024
    call sb_new
    mov r15, rax
    mov rdi, rax
    cmp qword [o_nojson], 0
    jne .plain

    SBL `{"files":[`
    xor ebx, ebx
.file:
    cmp rbx, [file_count]
    jae .files_done
    test rbx, rbx
    jz .first
    SBL ","
.first:
    FILE_AT r12, rbx
    SBL `{"id":"`
    SBM [r12 + FILE.id], 24
    SBL `","name":"`
    mov rsi, [r12 + FILE.name]
    mov rdx, [r12 + FILE.name + 8]
    call json_escape
    SBL `","type":"`
    mov rsi, [r12 + FILE.mime]
    mov rdx, [r12 + FILE.mime + 8]
    call json_escape
    SBL `","url":"`
    ; the URL holds a Host header, so it is escaped as a whole
    push rbx
    push rbx
    mov edi, 2048
    call sb_new
    mov r13, rax
    mov rdi, rax
    mov rsi, r12
    call put_url
    mov rdi, r15
    mov rsi, [r13 + SB.ptr]
    mov rdx, [r13 + SB.len]
    call json_escape
    pop rbx
    pop rbx
    SBL `"}`
    inc rbx
    jmp .file
.files_done:
    SBL "]"
    cmp qword [o_deletes], 0
    je .assumed
    cmp qword [o_deletes], 1
    jne .at
    SBL `,"deletesAt":"never"`
    jmp .assumed
.at:
    SBL `,"deletesAt":"`
    mov rax, [o_deletes_ms]
    xor edx, edx
    mov ecx, 1000
    div rcx
    mov r12, rdx
    mov rsi, rax
    call time_fmt_iso
    SBL "."
    mov rsi, r12
    mov edx, 3
    call sb_put_pad
    SBL `Z"`
.assumed:
    cmp qword [st_assume_mimetypes], 0
    je .close
    SBL `,"assumedMimetypes":[`
    xor ebx, ebx
.flag:
    cmp rbx, [file_count]
    jae .flags_done
    test rbx, rbx
    jz .first_flag
    SBL ","
.first_flag:
    FILE_AT r12, rbx
    cmp qword [r12 + FILE.assumed], 0
    je .false
    SBL "true"
    jmp .next_flag
.false:
    SBL "false"
.next_flag:
    inc rbx
    jmp .flag
.flags_done:
    SBL "]"
.close:
    SBL "}"
    mov edi, 200
    mov rsi, [r15 + SB.ptr]
    mov rdx, [r15 + SB.len]
    cmp qword [r15 + SB.overflow], 0
    jne .overflow
    call reply_json
    jmp .out
.overflow:
    call api_internal
    jmp .out
.plain:
    xor ebx, ebx
.url:
    cmp rbx, [file_count]
    jae .urls_done
    test rbx, rbx
    jz .first_url
    mov rdi, r15
    SBL ","
.first_url:
    FILE_AT r12, rbx
    mov rdi, r15
    mov rsi, r12
    call put_url
    inc rbx
    jmp .url
.urls_done:
    mov edi, 200
    lea rsi, [text_plain]
    mov edx, text_plain_len
    mov rcx, [r15 + SB.ptr]
    mov r8, [r15 + SB.len]
    call reply
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ------------------------------------------------------------------ route ---

; upload_run(): every step replies for itself when it fails
upload_run:
    push rbx
    push r12
    push r13
    mov qword [file_count], 0
    mov qword [pw_len], 0

    lea rdi, [h_request]
    mov esi, h_request_len
    call http_header
    test rax, rax
    jz .signed_in
    lea rdi, [h_auth]
    mov esi, h_auth_len
    call http_header
    test rax, rax
    jnz .signed_in
    mov edi, 4012                   ; file requests are not implemented yet
    call api_error
    jmp .out
.signed_in:
    call auth_require
    test eax, eax
    jz .out
    call time_now_ms
    mov [now_ms], rax
    cmp qword [upload_form], 0
    jne .receive                    ; the options arrive with the form
    call parse_options
    test eax, eax
    jz .out

    cmp qword [o_folder], 0
    je .receive
    DBP 0, [o_folder], [o_folder + 8]
    DBCALL db_text, sql_folder, 1
    test rax, rax
    js .internal
    jz .no_folder
    mov rdi, rax
    mov rsi, rdx
    mov rdx, [user + USER.id]
    mov rcx, [user + USER.id_len]
    call mem_eq
    test eax, eax
    jz .not_yours
.receive:
    call receive_files
    test eax, eax
    jz .out
    cmp qword [upload_form], 0
    je .received
    call parse_options
    test eax, eax
    jz .out
.received:
    xor edi, edi
    call check_quota
    test eax, eax
    jz .out
    call inspect_files
    test eax, eax
    jz .out
    cmp qword [o_password], 0
    je .insert
    mov rdi, [o_password]
    mov rsi, [o_password + 8]
    lea rdx, [pw_hash]
    call password_hash
    test rax, rax
    js .internal
    mov [pw_len], rax
.insert:
    call insert_files
    test eax, eax
    jz .out
    call store_files
    test eax, eax
    jz .out
    call respond
    jmp .out
.no_folder:
    mov edi, 4001
    call api_error
    jmp .out
.not_yours:
    mov edi, 3011
    call api_error
    jmp .out
.internal:
    call api_internal
.out:
    pop r13
    pop r12
    pop rbx
    ret

; POST /api/upload
FUNC api_upload
    sub rsp, 8
    call upload_run
    call remove_temps
    add rsp, 8
    ret
